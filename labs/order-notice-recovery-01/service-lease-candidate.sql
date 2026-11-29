-- E3b candidate ONLY. Apply to disposable fixture; not a production migration.
-- One service-owned intent per original message. Register inside the original
-- command transaction, before any browser can request a ticket. No business replay.
begin;
create table v21_private.taphoa_notice_service_jobs(
 message_id uuid primary key references public.v21_messages(id),
 command_id uuid not null references public.taphoa_command_log(command_id),
 template_id text not null check(template_id in ('print','minimal','navy','sage')),
 lease_token uuid, lease_until timestamptz,
 attempts integer not null default 0 check(attempts between 0 and 8),
 attached_at timestamptz,
 created_at timestamptz not null default now(),
 check((lease_token is null)=(lease_until is null))
);
alter table v21_private.taphoa_notice_service_jobs enable row level security;
revoke all on v21_private.taphoa_notice_service_jobs from public,anon,authenticated,service_role;

-- Only the existing command owner may call this INTERNAL function in the same
-- command transaction. Not exposed to browser or service role.
create function v21_private.taphoa_notice_service_register(p_command uuid,p_template text)
returns integer language plpgsql security invoker set search_path='' as $$
declare c public.taphoa_command_log; n integer;
begin
 if p_template is null or p_template not in ('print','minimal','navy','sage') then raise exception 'template_invalid'; end if;
 select * into c from public.taphoa_command_log where command_id=p_command and created_at=transaction_timestamp()
  and operation in ('save_order','deliver_order') and result->>'ok'='true';
 if not found then raise exception 'not_current_command'; end if;
 insert into v21_private.taphoa_notice_service_jobs(message_id,command_id,template_id)
 select m.id,c.command_id,p_template from public.v21_messages m
 where m.client_id in ('taphoa:'||p_command||':order','taphoa:'||p_command||':deliver','taphoa:'||p_command||':order-edit','taphoa:'||p_command||':staff-order')
 and m.created_at=c.created_at and m.body='' and m.deleted_at is null
 and exists(select 1 from public.v21_accounts a where a.id=m.sender_account_id and a.role='admin' and a.deleted_at is null and a.locked_at is null)
 and not exists(select 1 from v21_private.taphoa_order_notice_image_uploads t where t.message_id=m.id)
 and not exists(select 1 from public.v21_media_assets a where a.message_id=m.id and a.deleted_at is null)
 on conflict(message_id) do nothing;
 get diagnostics n=row_count;
 if exists(select 1 from v21_private.taphoa_notice_service_jobs j where j.command_id=p_command and j.template_id<>p_template)
 then raise exception 'immutable_template'; end if;
 return n;
end $$;
revoke all on function v21_private.taphoa_notice_service_register(uuid,text) from public,anon,authenticated,service_role;

-- Database role, not caller-provided JWT claim or an impersonated admin.
create function v21_private.taphoa_notice_service_require()
returns void language plpgsql security invoker set search_path='' as $$
begin
 if current_setting('role',true) is distinct from 'service_role' then raise exception 'service_only' using errcode='42501'; end if;
end $$;
revoke all on function v21_private.taphoa_notice_service_require() from public,anon,authenticated,service_role;

-- Existing legacy writers must never acquire or attach a service-owned ticket.
-- Only registered new intents are fenced; old/manual/finance rows unchanged.
create function v21_private.taphoa_notice_service_guard()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if current_setting('role',true) is distinct from 'service_role' and (
  exists(select 1 from v21_private.taphoa_notice_service_jobs j where j.message_id=new.message_id)
 ) then raise exception 'service_owned_notice' using errcode='42501'; end if;
 return new;
end $$;
revoke all on function v21_private.taphoa_notice_service_guard() from public,anon,authenticated,service_role;
create trigger taphoa_service_ticket_guard before insert or update on v21_private.taphoa_order_notice_image_uploads
 for each row execute function v21_private.taphoa_notice_service_guard();
create trigger taphoa_service_media_guard before insert on public.v21_media_assets
 for each row execute function v21_private.taphoa_notice_service_guard();

-- Reuse the exact snapshot/recipient contract from #129, without user JWT.
create function v21_private.taphoa_notice_service_snapshot(p_message uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
 select l.result->'order'
 from v21_private.taphoa_notice_service_jobs j
 join public.v21_messages m on m.id=j.message_id
 join public.taphoa_command_log l on l.command_id=j.command_id and l.created_at=m.created_at
 join public.taphoa_orders o on o.id::text=l.result->'order'->>'id'
 join public.v21_accounts a on a.id=m.sender_account_id
 where j.message_id=p_message and m.deleted_at is null and m.body=''
 and a.role='admin' and a.locked_at is null and a.deleted_at is null and a.auth_user_id is not null
 and l.result->>'ok'='true' and l.operation in ('save_order','deliver_order')
 and m.client_id in ('taphoa:'||j.command_id||':order','taphoa:'||j.command_id||':deliver','taphoa:'||j.command_id||':order-edit','taphoa:'||j.command_id||':staff-order')
 and (case split_part(m.client_id,':',3) when 'deliver' then l.operation in ('deliver_order','save_order') when 'staff-order' then true else l.operation='save_order' end)
 and o.status='delivered' and o.updated_at=l.created_at
 and o.customer_account_id::text is not distinct from nullif(l.result->'order'->>'customer_id','')
 and o.display_prefix||o.display_no::text=l.result->'order'->>'displayCode'
 and l.result->'order'->>'status' in ('done','delivered')
 and case when jsonb_typeof(l.result->'order'->'items')='array' then jsonb_array_length(l.result->'order'->'items') between 1 and 130 else false end
 and v21_private.taphoa_recovery_order_recipient(m.sender_account_id,m.conversation_id,o.customer_account_id,m.client_id)
$$;
revoke all on function v21_private.taphoa_notice_service_snapshot(uuid) from public,anon,authenticated,service_role;

create function v21_private.taphoa_notice_service_list(p_limit integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 perform v21_private.taphoa_notice_service_require();
 select coalesce(jsonb_agg(jsonb_build_object('message_id',q.message_id)),'[]'::jsonb) into result from (
 select j.message_id from v21_private.taphoa_notice_service_jobs j
 where j.attached_at is null and j.attempts<8 and (j.lease_until is null or j.lease_until<=clock_timestamp())
 and v21_private.taphoa_notice_service_snapshot(j.message_id) is not null
 order by j.created_at,j.message_id limit least(greatest(coalesce(p_limit,5),1),5)
 ) q;
 return result;
end $$;
create function v21_private.taphoa_notice_service_claim(p_message uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j v21_private.taphoa_notice_service_jobs; m public.v21_messages;
 t v21_private.taphoa_order_notice_image_uploads; snap jsonb; asset uuid; key text;
 token uuid; bytes bigint; mime text; owner text; mode text:='render_original';
begin
 perform v21_private.taphoa_notice_service_require();
 select * into m from public.v21_messages where id=p_message for update;
 select * into j from v21_private.taphoa_notice_service_jobs where message_id=p_message for update;
 if not found or j.attached_at is not null or j.attempts>=8 or j.lease_until>clock_timestamp()
 then return jsonb_build_object('ok',false,'reason','active_or_complete'); end if;
 snap:=v21_private.taphoa_notice_service_snapshot(p_message);
 if snap is null or exists(select 1 from public.v21_media_assets a where a.message_id=p_message and a.deleted_at is null)
 then return jsonb_build_object('ok',false,'reason','snapshot_or_media_review'); end if;
 select * into t from v21_private.taphoa_order_notice_image_uploads where message_id=p_message for update;
 if found then
  if t.attached_at is not null or t.sender_account_id<>m.sender_account_id or t.conversation_id<>m.conversation_id
   or t.order_id::text<>snap->>'id' or t.storage_key<>m.sender_account_id::text||'/'||m.conversation_id::text||'/'||t.asset_id::text
  then return jsonb_build_object('ok',false,'reason','ticket_conflict'); end if;
  select coalesce((o.metadata->>'size')::bigint,(o.metadata->>'contentLength')::bigint,0),
   split_part(lower(coalesce(o.metadata->>'mimetype','')),';',1),o.owner_id into bytes,mime,owner
   from storage.objects o where o.bucket_id='v21-media' and o.name=t.storage_key and o.archived_at is null and not o.is_delete_marker;
  if found then
   if owner is not null or mime is distinct from 'image/png' or bytes not between 24 and 15728640
   then return jsonb_build_object('ok',false,'reason','storage_review'); end if;
   asset:=t.asset_id;key:=t.storage_key;mode:='reuse_upload';
  end if;
 end if;
 if asset is null then asset:=gen_random_uuid();key:=m.sender_account_id::text||'/'||m.conversation_id::text||'/'||asset::text;end if;
 token:=gen_random_uuid();
 insert into v21_private.taphoa_order_notice_image_uploads(message_id,order_id,sender_account_id,conversation_id,asset_id,storage_key,created_at)
 values(m.id,(snap->>'id')::uuid,m.sender_account_id,m.conversation_id,asset,key,now())
 on conflict(message_id) do update set asset_id=excluded.asset_id,storage_key=excluded.storage_key,created_at=excluded.created_at;
 update v21_private.taphoa_notice_service_jobs set lease_token=token,lease_until=clock_timestamp()+interval '5 minutes',attempts=attempts+1 where message_id=p_message;
 return jsonb_build_object('ok',true,'message_id',p_message,'asset_id',asset,'storage_key',key,'lease_token',token,
  'mode',mode,'size_bytes',bytes,'template_id',j.template_id,'order',snap);
end $$;
create function v21_private.taphoa_notice_service_attach(p_message uuid,p_asset uuid,p_lease uuid,p_bytes bigint,p_width integer,p_height integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j v21_private.taphoa_notice_service_jobs; t v21_private.taphoa_order_notice_image_uploads; snap jsonb;
begin
 perform v21_private.taphoa_notice_service_require();
 perform 1 from public.v21_messages where id=p_message for update;
 select * into j from v21_private.taphoa_notice_service_jobs where message_id=p_message for update;
 if not found or p_lease is null or j.lease_token is distinct from p_lease or j.lease_until<=clock_timestamp()
 then raise exception 'stale_lease' using errcode='42501'; end if;
 select * into t from v21_private.taphoa_order_notice_image_uploads where message_id=p_message and asset_id=p_asset for update;
 if not found then raise exception 'asset_mismatch'; end if;
 if p_bytes is null or p_width is null or p_height is null or p_bytes not between 24 and 15728640 or p_width not between 1 and 20000 or p_height not between 1 and 20000
 then raise exception 'metadata_invalid'; end if;
 -- Lock revision against concurrent edit before checking recipient again.
 perform 1 from public.taphoa_orders where id=t.order_id for share;
 snap:=v21_private.taphoa_notice_service_snapshot(p_message);
 if snap is null or t.order_id::text<>snap->>'id' then raise exception 'snapshot_or_recipient_changed'; end if;
 if not exists(select 1 from storage.objects o where o.bucket_id='v21-media' and o.name=t.storage_key and o.owner_id is null
  and o.archived_at is null and not o.is_delete_marker and split_part(lower(coalesce(o.metadata->>'mimetype','')),';',1)='image/png'
  and coalesce((o.metadata->>'size')::bigint,(o.metadata->>'contentLength')::bigint,0)=p_bytes)
 then raise exception 'storage_unverified'; end if;
 if exists(select 1 from public.v21_media_assets a where a.message_id=p_message and a.deleted_at is null and a.id<>p_asset)
 then raise exception 'media_conflict'; end if;
 if j.attached_at is null then
  insert into public.v21_media_assets(id,conversation_id,message_id,owner_account_id,kind,mime_type,storage_key,size_bytes,width_px,height_px)
  values(t.asset_id,t.conversation_id,t.message_id,t.sender_account_id,'image','image/png',t.storage_key,p_bytes,p_width,p_height)
  on conflict(id) do nothing;
 end if;
 if not exists(select 1 from public.v21_media_assets a where a.id=p_asset and a.message_id=p_message and a.conversation_id=t.conversation_id and a.owner_account_id=t.sender_account_id
  and a.kind='image' and a.mime_type='image/png' and a.deleted_at is null and a.storage_key=t.storage_key and a.size_bytes=p_bytes and a.width_px=p_width and a.height_px=p_height)
 then raise exception 'attach_ack_unverified'; end if;
 update v21_private.taphoa_order_notice_image_uploads set attached_at=coalesce(attached_at,now()) where message_id=p_message;
 update v21_private.taphoa_notice_service_jobs set attached_at=coalesce(attached_at,now()) where message_id=p_message;
 return jsonb_build_object('ok',true,'stage','attached','message_id',p_message,'asset_id',p_asset,'lease_token',p_lease);
end $$;
-- Service-only wrappers; no direct table grant or authenticated execute.
revoke all on function v21_private.taphoa_notice_service_list(integer),v21_private.taphoa_notice_service_claim(uuid),v21_private.taphoa_notice_service_attach(uuid,uuid,uuid,bigint,integer,integer) from public,anon,authenticated,service_role;
grant usage on schema v21_private to service_role;
grant execute on function v21_private.taphoa_notice_service_list(integer),v21_private.taphoa_notice_service_claim(uuid),v21_private.taphoa_notice_service_attach(uuid,uuid,uuid,bigint,integer,integer) to service_role;
create function public.taphoa_notice_service_list(p_limit integer default 5) returns jsonb language sql security invoker set search_path='' as $$select v21_private.taphoa_notice_service_list(p_limit)$$;
create function public.taphoa_notice_service_claim(p_message uuid) returns jsonb language sql security invoker set search_path='' as $$select v21_private.taphoa_notice_service_claim(p_message)$$;
create function public.taphoa_notice_service_attach(p_message uuid,p_asset uuid,p_lease uuid,p_bytes bigint,p_width integer,p_height integer) returns jsonb language sql security invoker set search_path='' as $$select v21_private.taphoa_notice_service_attach(p_message,p_asset,p_lease,p_bytes,p_width,p_height)$$;
revoke all on function public.taphoa_notice_service_list(integer),public.taphoa_notice_service_claim(uuid),public.taphoa_notice_service_attach(uuid,uuid,uuid,bigint,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.taphoa_notice_service_list(integer),public.taphoa_notice_service_claim(uuid),public.taphoa_notice_service_attach(uuid,uuid,uuid,bigint,integer,integer) to service_role;

-- Preflight storage access: resolve key only from the active exact lease.
create function v21_private.taphoa_notice_service_storage(p_message uuid,p_asset uuid,p_lease uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 perform v21_private.taphoa_notice_service_require();
 select jsonb_build_object('storage_key',t.storage_key,'message_id',t.message_id,'asset_id',t.asset_id,'lease_token',j.lease_token)
 into result from v21_private.taphoa_notice_service_jobs j
 join v21_private.taphoa_order_notice_image_uploads t on t.message_id=j.message_id
 where j.message_id=p_message and t.asset_id=p_asset and j.lease_token=p_lease and j.lease_until>clock_timestamp()
 and j.attached_at is null and t.attached_at is null and v21_private.taphoa_notice_service_snapshot(j.message_id) is not null;
 if result is null then raise exception 'stale_or_revoked_lease' using errcode='42501';end if;
 return result;
end $$;
revoke all on function v21_private.taphoa_notice_service_storage(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function v21_private.taphoa_notice_service_storage(uuid,uuid,uuid) to service_role;
create function public.taphoa_notice_service_storage(p_message uuid,p_asset uuid,p_lease uuid)
returns jsonb language sql security invoker set search_path='' as $$select v21_private.taphoa_notice_service_storage(p_message,p_asset,p_lease)$$;
revoke all on function public.taphoa_notice_service_storage(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.taphoa_notice_service_storage(uuid,uuid,uuid) to service_role;

-- CHAT is the completion boundary. Never consult external forwarding systems.
create function v21_private.taphoa_notice_service_status(p_message uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 perform v21_private.taphoa_notice_service_require();
 select jsonb_build_object('message_id',j.message_id,'conversation_id',m.conversation_id,
 'target',case when m.client_id like '%:staff-order' then 'staff' else 'customer' end,
 'attachment',case when proof.asset_id is not null then 'attached' else 'pending_or_review' end,
 'asset_id',proof.asset_id,
 'chat_ack',case when proof.asset_id is not null then 'committed' else 'pending_or_review' end)
 into result from v21_private.taphoa_notice_service_jobs j
 join public.v21_messages m on m.id=j.message_id
 join public.taphoa_command_log l on l.command_id=j.command_id
 join public.v21_conversations c on c.id=m.conversation_id and m.sender_account_id in(c.member_a,c.member_b)
 left join lateral (
  select a.id asset_id from v21_private.taphoa_order_notice_image_uploads t
  join public.v21_media_assets a on a.id=t.asset_id and a.message_id=t.message_id
  join storage.objects o on o.bucket_id='v21-media' and o.name=t.storage_key
  where t.message_id=j.message_id and t.attached_at is not null and j.attached_at is not null
  and t.conversation_id=m.conversation_id and t.sender_account_id=m.sender_account_id
  and a.conversation_id=m.conversation_id and a.owner_account_id=m.sender_account_id
  and a.deleted_at is null and a.kind='image' and a.mime_type='image/png' and a.storage_key=t.storage_key
  and a.width_px between 1 and 20000 and a.height_px between 1 and 20000 and a.size_bytes between 24 and 15728640
  and o.archived_at is null and not o.is_delete_marker and o.owner_id is null
  and split_part(lower(coalesce(o.metadata->>'mimetype','')),';',1)='image/png'
  and coalesce((o.metadata->>'size')::bigint,(o.metadata->>'contentLength')::bigint,0)=a.size_bytes
  and v21_private.taphoa_recovery_order_recipient(m.sender_account_id,m.conversation_id,
      (l.result->'order'->>'customer_id')::uuid,m.client_id)
  and not exists(select 1 from public.v21_media_assets other where other.message_id=m.id and other.deleted_at is null and other.id<>a.id)
  limit 1
 ) proof on true
 where j.message_id=p_message and m.deleted_at is null;
 return coalesce(result,jsonb_build_object('message_id',p_message,'attachment','not_registered','chat_ack','not_registered'));
end $$;
revoke all on function v21_private.taphoa_notice_service_status(uuid) from public,anon,authenticated,service_role;
grant execute on function v21_private.taphoa_notice_service_status(uuid) to service_role;
create function public.taphoa_notice_service_status(p_message uuid) returns jsonb language sql security invoker set search_path='' as $$select v21_private.taphoa_notice_service_status(p_message)$$;
revoke all on function public.taphoa_notice_service_status(uuid) from public,anon,authenticated,service_role;
grant execute on function public.taphoa_notice_service_status(uuid) to service_role;
-- Reconciliation is a separate service-only read, including exhausted and
-- changed jobs that the runnable queue intentionally excludes.
create function v21_private.taphoa_notice_service_reconcile(p_limit integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
 perform v21_private.taphoa_notice_service_require();
 with evidence as (
 select j.message_id,j.created_at,j.attempts,j.lease_until,
  v21_private.taphoa_notice_service_status(j.message_id) ack,
  j.attached_at,
  v21_private.taphoa_notice_service_snapshot(j.message_id) is not null eligible
 from v21_private.taphoa_notice_service_jobs j
 ), states as (
 select message_id,created_at,attempts,lease_until,
 case when ack->>'chat_ack'='committed' then 'committed'
 when attached_at is not null then 'attachment_review'
 when not eligible then 'snapshot_or_recipient_review'
 when attempts>=8 and coalesce(lease_until,'-infinity'::timestamptz)<=clock_timestamp() then 'retry_exhausted'
 when lease_until>clock_timestamp() then 'leased'
 else 'pending' end state
 from evidence
 ), counts as (
 select state,count(*) n from states group by state
 )
 select jsonb_build_object('counts',coalesce((select jsonb_object_agg(state,n) from counts),'{}'::jsonb),
 'review',coalesce((select jsonb_agg(to_jsonb(q)) from (
 select message_id,state,attempts,created_at from states
 where state in ('attachment_review','snapshot_or_recipient_review','retry_exhausted')
 or (state in ('pending','leased') and created_at<clock_timestamp()-interval '5 minutes')
 order by created_at,message_id limit least(greatest(coalesce(p_limit,20),1),50)
 ) q),'[]'::jsonb)) into result;
 return result;
end $$;
revoke all on function v21_private.taphoa_notice_service_reconcile(integer) from public,anon,authenticated,service_role;
grant execute on function v21_private.taphoa_notice_service_reconcile(integer) to service_role;
create function public.taphoa_notice_service_reconcile(p_limit integer default 20)
returns jsonb language sql security invoker set search_path='' as $$select v21_private.taphoa_notice_service_reconcile(p_limit)$$;
revoke all on function public.taphoa_notice_service_reconcile(integer) from public,anon,authenticated,service_role;
grant execute on function public.taphoa_notice_service_reconcile(integer) to service_role;
commit;
