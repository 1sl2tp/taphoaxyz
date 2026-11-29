-- E6b disposable candidate only. No public RPC or production migration.
-- Automatic immediate notices only; quiet generation/manual path separate.
begin;
create table v21_private.taphoa_exact_notice_proofs(
 message_id uuid primary key references public.v21_messages(id),
 command_id uuid not null references public.taphoa_command_log(command_id),
 revision text not null, asset_id uuid not null unique
);
alter table v21_private.taphoa_exact_notice_proofs enable row level security;
revoke all on v21_private.taphoa_exact_notice_proofs from public,anon,authenticated;

-- Derive every identity from the committed command and original envelope.
create function v21_private.taphoa_exact_notice_snapshot(p_order uuid,p_command uuid,p_recipient text)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare ctx jsonb:=public.taphoa_access_context(); actor uuid:=nullif(ctx->>'account_id','')::uuid;
 c public.taphoa_command_log; m public.v21_messages; o public.taphoa_orders; snap jsonb; ids uuid[]; rev text;
begin
 if auth.uid() is null or actor is null or ctx->>'taphoa_role' is distinct from 'admin'
  or not coalesce((ctx->>'allowed')::boolean,false)
  or not exists(select 1 from public.v21_accounts a where a.id=actor and a.auth_user_id=auth.uid()
    and a.role='admin' and a.locked_at is null and a.deleted_at is null)
 then raise exception 'taphoa_admin_required' using errcode='42501';end if;
 if p_order is null or p_command is null or p_recipient is null or p_recipient not in ('customer','staff')
 then raise exception 'exact_notice_input_invalid' using errcode='22023';end if;
 select * into c from public.taphoa_command_log l where l.command_id=p_command and l.operation in ('save_order','deliver_order')
  and l.result->>'ok'='true' and l.created_at between now()-interval '20 minutes' and now();
 if not found then return jsonb_build_object('ok',false,'reason','command_missing_or_expired');end if;
 snap:=c.result->'order';
 if snap->>'id' is distinct from p_order::text or coalesce(snap->>'status','') not in ('done','delivered')
  or not (case when jsonb_typeof(snap->'items')='array' then jsonb_array_length(snap->'items') between 1 and 130 else false end)
 then return jsonb_build_object('ok',false,'reason','snapshot_invalid');end if;
 -- Older committed revisions may finish their own original messages, but never
 -- after reversal or recipient change. Historical recovery is NOT this API.
 select * into o from public.taphoa_orders where id=p_order for share;
 if not found or o.status is distinct from 'delivered' or
  o.customer_account_id::text is distinct from nullif(snap->>'customer_id','')
  or o.display_prefix||o.display_no::text is distinct from snap->>'displayCode'
 then return jsonb_build_object('ok',false,'reason','order_no_longer_allowed');end if;
 select array_agg(x.id) into ids from public.v21_messages x
 where x.sender_account_id=actor and x.deleted_at is null and x.body='' and x.created_at=c.created_at
  and (case when p_recipient='staff' then x.client_id='taphoa:'||p_command||':staff-order'
   when c.operation='deliver_order' then x.client_id='taphoa:'||p_command||':deliver'
   else x.client_id in ('taphoa:'||p_command||':order','taphoa:'||p_command||':order-edit','taphoa:'||p_command||':deliver') end);
 if coalesce(cardinality(ids),0)<>1 then return jsonb_build_object('ok',false,'reason','exact_message_missing_or_ambiguous');end if;
 select * into m from public.v21_messages where id=ids[1] and deleted_at is null and body='' for update;
 if not found or not v21_private.taphoa_recovery_order_recipient(actor,m.conversation_id,o.customer_account_id,m.client_id)
 then return jsonb_build_object('ok',false,'reason','recipient_not_allowed');end if;
 rev:=encode(sha256(convert_to(jsonb_build_array(c.command_id,c.operation,snap)::text,'UTF8')),'hex');
 return jsonb_build_object('ok',true,'order_id',p_order,'command_id',p_command,'revision',rev,
  'recipient',p_recipient,'message_id',m.id,'conversation_id',m.conversation_id,'sender',actor,'order',snap);
end $$;
revoke all on function v21_private.taphoa_exact_notice_snapshot(uuid,uuid,text) from public,anon,authenticated;

create function v21_private.taphoa_exact_notice_ticket(p_order uuid,p_command uuid,p_recipient text)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare s jsonb; t v21_private.taphoa_order_notice_image_uploads; p v21_private.taphoa_exact_notice_proofs;
 mid uuid; actor uuid; room uuid; asset uuid;
begin
 s:=v21_private.taphoa_exact_notice_snapshot(p_order,p_command,p_recipient);
 if s->>'ok' is distinct from 'true' then return s;end if;
 mid:=(s->>'message_id')::uuid;actor:=(s->>'sender')::uuid;room:=(s->>'conversation_id')::uuid;
 if exists(select 1 from public.v21_media_assets where message_id=mid and deleted_at is null)
 then return jsonb_build_object('ok',false,'reason','media_already_present');end if;
 select * into t from v21_private.taphoa_order_notice_image_uploads where message_id=mid for update;
 if found then
  select * into p from v21_private.taphoa_exact_notice_proofs where message_id=mid;
  if not found or p.command_id<>p_command or p.revision<>s->>'revision' or p.asset_id<>t.asset_id
   or t.order_id<>p_order or t.sender_account_id<>actor or t.conversation_id<>room
   or t.storage_key<>actor::text||'/'||room::text||'/'||t.asset_id::text or t.attached_at is not null
   or t.created_at<now()-interval '20 minutes'
  then return jsonb_build_object('ok',false,'reason','ticket_conflict_or_expired');end if;
 else
  asset:=gen_random_uuid();
  insert into v21_private.taphoa_order_notice_image_uploads(message_id,order_id,sender_account_id,conversation_id,asset_id,storage_key,created_at)
  values(mid,p_order,actor,room,asset,actor::text||'/'||room::text||'/'||asset::text,now())
  on conflict(message_id) do nothing returning * into t;
  if not found then return jsonb_build_object('ok',false,'reason','ticket_conflict_or_expired');end if;
  insert into v21_private.taphoa_exact_notice_proofs values(mid,p_command,s->>'revision',asset);
 end if;
 return (s-'sender')||jsonb_build_object('asset_id',t.asset_id,'storage_key',t.storage_key);
end $$;
revoke all on function v21_private.taphoa_exact_notice_ticket(uuid,uuid,text) from public,anon,authenticated;

create function v21_private.taphoa_exact_notice_attach(p_order uuid,p_command uuid,p_recipient text,p_revision text,p_asset uuid,p_size bigint,p_width integer,p_height integer)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare s jsonb; t v21_private.taphoa_order_notice_image_uploads; mid uuid; ack jsonb;
begin
 s:=v21_private.taphoa_exact_notice_snapshot(p_order,p_command,p_recipient);
 if s->>'ok' is distinct from 'true' or s->>'revision' is distinct from p_revision
 then raise exception 'revision_unverified' using errcode='42501';end if;
 mid:=(s->>'message_id')::uuid;
 select u.* into t from v21_private.taphoa_order_notice_image_uploads u
 join v21_private.taphoa_exact_notice_proofs p on p.message_id=u.message_id and p.asset_id=u.asset_id
 where u.message_id=mid and u.asset_id=p_asset and p.command_id=p_command and p.revision=p_revision
 and u.order_id=p_order and u.sender_account_id::text=s->>'sender' and u.conversation_id::text=s->>'conversation_id'
 and u.storage_key=u.sender_account_id::text||'/'||u.conversation_id::text||'/'||p_asset::text for update of u;
 if not found or p_size is null or p_size not between 24 and 15728640 or p_width is null or p_width not between 1 and 20000
 or p_height is null or p_height not between 1 and 20000 then raise exception 'exact_ticket_unverified' using errcode='42501';end if;
 if exists(select 1 from public.v21_media_assets where message_id=mid and deleted_at is null and id<>p_asset)
 then raise exception 'other_media_present';end if;
 if p_recipient='staff' then ack:=public.taphoa_staff_order_image_attach(p_order,p_command,p_asset,p_size,p_width,p_height);
 else ack:=public.taphoa_order_notice_image_attach(p_order,p_asset,p_size,p_width,p_height);end if;
 if ack->>'ok' is distinct from 'true' or ack->>'message_id' is distinct from mid::text
 or (ack ? 'asset_id' and ack->>'asset_id' is distinct from p_asset::text)
 or not exists(select 1 from public.v21_media_assets a join storage.objects o on o.bucket_id='v21-media' and o.name=a.storage_key
  where a.id=p_asset and a.message_id=mid and a.conversation_id=t.conversation_id and a.owner_account_id=t.sender_account_id
  and a.deleted_at is null and a.kind='image' and a.mime_type='image/png' and a.storage_key=t.storage_key
  and a.size_bytes=p_size and a.width_px=p_width and a.height_px=p_height and o.owner_id=auth.uid()::text
  and o.archived_at is null and not o.is_delete_marker
  and split_part(lower(coalesce(o.metadata->>'mimetype','')),';',1)='image/png'
  and coalesce((o.metadata->>'size')::bigint,(o.metadata->>'contentLength')::bigint,0)=p_size)
 then raise exception 'exact_chat_ack_unverified';end if;
 return jsonb_build_object('ok',true,'message_id',mid,'asset_id',p_asset,'command_id',p_command,'revision',p_revision);
end $$;
revoke all on function v21_private.taphoa_exact_notice_attach(uuid,uuid,text,text,uuid,bigint,integer,integer) from public,anon,authenticated;
commit;
