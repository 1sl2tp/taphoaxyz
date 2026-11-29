-- E6d private quiet stage candidate. Disposable fixture only.
-- A new queue generation gets a new asset; old upload may remain orphaned,
-- but cannot mark new generation ready. No message is inserted here.
begin;
create table v21_private.taphoa_quiet_revision_stage(
 order_id uuid not null, dispatch_date_vn date not null, command_id uuid not null,
 revision text not null, asset_id uuid not null unique, storage_key text not null unique,
 sender_account_id uuid not null, conversation_id uuid not null,
 ready_at timestamptz, size_bytes bigint, width_px integer, height_px integer,
 primary key(order_id,dispatch_date_vn)
);
alter table v21_private.taphoa_quiet_revision_stage enable row level security;
revoke all on v21_private.taphoa_quiet_revision_stage from public,anon,authenticated;
create function v21_private.taphoa_quiet_revision_ticket(p_order uuid,p_day date,p_command uuid)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare p jsonb; q v21_private.taphoa_order_edit_quiet_queue; s v21_private.taphoa_quiet_revision_stage;
 ctx jsonb:=public.taphoa_access_context(); actor uuid:=nullif(ctx->>'account_id','')::uuid; room uuid; asset uuid;
begin
 if auth.uid() is null or actor is null or ctx->>'taphoa_role' is distinct from 'admin'
 or not coalesce((ctx->>'allowed')::boolean,false)
 or not exists(select 1 from public.v21_accounts a where a.id=actor and a.auth_user_id=auth.uid() and a.role='admin' and a.deleted_at is null and a.locked_at is null)
 then raise exception 'taphoa_admin_required' using errcode='42501';end if;
 p:=v21_private.taphoa_quiet_generation_proof(p_order,p_day,p_command);
 if p->>'ok' is distinct from 'true' then return p;end if;
 select * into q from v21_private.taphoa_order_edit_quiet_queue where order_id=p_order and dispatch_date_vn=p_day;
 if q.sender_account_id is distinct from actor then raise exception 'quiet_sender_mismatch' using errcode='42501';end if;
 select c.id into room from public.v21_conversations c where
 ((c.member_a=actor and c.member_b=q.customer_account_id) or (c.member_b=actor and c.member_a=q.customer_account_id))
 order by c.id limit 1;
 if room is null or not v21_private.taphoa_recovery_order_recipient(actor,room,q.customer_account_id,q.client_id)
 then return jsonb_build_object('ok',false,'reason','quiet_recipient_unverified');end if;
 select * into s from v21_private.taphoa_quiet_revision_stage where order_id=p_order and dispatch_date_vn=p_day for update;
 if found and s.command_id=p_command and s.revision=p->>'revision' then
  if s.sender_account_id<>actor or s.conversation_id<>room then raise exception 'quiet_stage_identity_mismatch';end if;
 else
  asset:=gen_random_uuid();
  insert into v21_private.taphoa_quiet_revision_stage(order_id,dispatch_date_vn,command_id,revision,asset_id,storage_key,sender_account_id,conversation_id)
  values(p_order,p_day,p_command,p->>'revision',asset,actor::text||'/'||room::text||'/'||asset::text,actor,room)
  on conflict(order_id,dispatch_date_vn) do update set command_id=excluded.command_id,revision=excluded.revision,
  asset_id=excluded.asset_id,storage_key=excluded.storage_key,sender_account_id=excluded.sender_account_id,
  conversation_id=excluded.conversation_id,ready_at=null,size_bytes=null,width_px=null,height_px=null
  returning * into s;
 end if;
 return p||jsonb_build_object('asset_id',s.asset_id,'storage_key',s.storage_key,'conversation_id',s.conversation_id,'recipient','customer');
end $$;
revoke all on function v21_private.taphoa_quiet_revision_ticket(uuid,date,uuid) from public,anon,authenticated;

create function v21_private.taphoa_quiet_revision_ready(p_order uuid,p_day date,p_command uuid,p_revision text,p_asset uuid,p_size bigint,p_width integer,p_height integer)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare p jsonb; s v21_private.taphoa_quiet_revision_stage;
begin
 p:=v21_private.taphoa_quiet_revision_ticket(p_order,p_day,p_command);
 if p->>'ok' is distinct from 'true' or p->>'revision' is distinct from p_revision or p->>'asset_id' is distinct from p_asset::text
 then raise exception 'quiet_generation_unverified' using errcode='42501';end if;
 select * into s from v21_private.taphoa_quiet_revision_stage where order_id=p_order and dispatch_date_vn=p_day for update;
 if p_size is null or p_size not between 24 and 15728640 or p_width is null or p_width not between 1 and 20000
 or p_height is null or p_height not between 1 and 20000 or not exists(select 1 from storage.objects o
 where o.bucket_id='v21-media' and o.name=s.storage_key and o.owner_id=auth.uid()::text and o.archived_at is null and not o.is_delete_marker
 and split_part(lower(coalesce(o.metadata->>'mimetype','')),';',1)='image/png'
 and coalesce((o.metadata->>'size')::bigint,(o.metadata->>'contentLength')::bigint,0)=p_size)
 then raise exception 'quiet_storage_unverified';end if;
 if s.ready_at is not null and (s.size_bytes<>p_size or s.width_px<>p_width or s.height_px<>p_height)
 then raise exception 'quiet_ready_conflict';end if;
 update v21_private.taphoa_quiet_revision_stage set ready_at=coalesce(ready_at,now()),size_bytes=p_size,width_px=p_width,height_px=p_height
 where order_id=p_order and dispatch_date_vn=p_day;
 return jsonb_build_object('ok',true,'deferred',true,'order_id',p_order,'command_id',p_command,'revision',p_revision,'asset_id',p_asset);
end $$;
revoke all on function v21_private.taphoa_quiet_revision_ready(uuid,date,uuid,text,uuid,bigint,integer,integer) from public,anon,authenticated;
commit;
