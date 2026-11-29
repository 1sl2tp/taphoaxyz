-- E6e dispatcher integration candidate; no public RPC, no production migration.
-- Called by the existing dispatch transaction after its own notify call.
-- Existing scheduler/body/finance owners stay unchanged. On rejection the
-- dispatch transaction must roll back or explicitly use its text fallback.
begin;
create function v21_private.taphoa_quiet_dispatch_attach(p_order uuid,p_day date,p_command uuid,p_message uuid)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare p jsonb; q v21_private.taphoa_order_edit_quiet_queue; s v21_private.taphoa_quiet_revision_stage;
 m public.v21_messages; sender_auth text;
begin
 p:=v21_private.taphoa_quiet_generation_proof(p_order,p_day,p_command);
 if p->>'ok' is distinct from 'true' then raise exception 'quiet_dispatch_generation_unverified' using errcode='42501';end if;
 select * into q from v21_private.taphoa_order_edit_quiet_queue where order_id=p_order and dispatch_date_vn=p_day;
 if q.send_after>now() or q.updated_at>now()-interval '90 seconds' then raise exception 'quiet_dispatch_not_due';end if;
 select * into s from v21_private.taphoa_quiet_revision_stage where order_id=p_order and dispatch_date_vn=p_day for update;
 if not found or s.command_id<>p_command or s.revision is distinct from p->>'revision'
 or s.ready_at is null or s.sender_account_id is distinct from q.sender_account_id
 then raise exception 'quiet_dispatch_stage_unverified';end if;
 select * into m from public.v21_messages where id=p_message and deleted_at is null for update;
 if not found or m.sender_account_id is distinct from q.sender_account_id or m.client_id is distinct from q.client_id
 or m.conversation_id is distinct from s.conversation_id
 or not v21_private.taphoa_recovery_order_recipient(m.sender_account_id,m.conversation_id,q.customer_account_id,m.client_id)
 then raise exception 'quiet_dispatch_message_unverified' using errcode='42501';end if;
 select a.auth_user_id::text into sender_auth from public.v21_accounts a where a.id=q.sender_account_id and a.role='admin' and a.deleted_at is null and a.locked_at is null;
 if sender_auth is null or s.storage_key<>s.sender_account_id::text||'/'||s.conversation_id::text||'/'||s.asset_id::text
 or s.size_bytes is null or s.size_bytes not between 24 and 15728640
 or s.width_px is null or s.width_px not between 1 and 20000 or s.height_px is null or s.height_px not between 1 and 20000
 or not exists(select 1 from storage.objects o where o.bucket_id='v21-media' and o.name=s.storage_key
 and o.owner_id=sender_auth and o.archived_at is null and not o.is_delete_marker
 and split_part(lower(coalesce(o.metadata->>'mimetype','')),';',1)='image/png'
 and coalesce((o.metadata->>'size')::bigint,(o.metadata->>'contentLength')::bigint,0)=s.size_bytes)
 then raise exception 'quiet_dispatch_storage_unverified';end if;
 if exists(select 1 from public.v21_media_assets where message_id=m.id and deleted_at is null and id<>s.asset_id)
 then raise exception 'quiet_dispatch_other_media';end if;
 insert into public.v21_media_assets(id,conversation_id,message_id,owner_account_id,kind,mime_type,size_bytes,storage_key,width_px,height_px)
 values(s.asset_id,m.conversation_id,m.id,s.sender_account_id,'image','image/png',s.size_bytes,s.storage_key,s.width_px,s.height_px)
 on conflict(id) do nothing;
 if not exists(select 1 from public.v21_media_assets a where a.id=s.asset_id and a.message_id=m.id and a.conversation_id=m.conversation_id
 and a.owner_account_id=s.sender_account_id and a.deleted_at is null and a.kind='image' and a.mime_type='image/png'
 and a.size_bytes=s.size_bytes and a.storage_key=s.storage_key and a.width_px=s.width_px and a.height_px=s.height_px)
 then raise exception 'quiet_dispatch_ack_unverified';end if;
 return jsonb_build_object('ok',true,'message_id',m.id,'asset_id',s.asset_id,'command_id',p_command,'revision',s.revision);
end $$;
revoke all on function v21_private.taphoa_quiet_dispatch_attach(uuid,date,uuid,uuid) from public,anon,authenticated;
commit;
