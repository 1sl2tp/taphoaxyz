-- E6c cutover candidate ONLY. Install in disposable fixture, not production.
-- Call this guard inside the legacy owner, before returning a ticket or attaching
-- an asset; a rejection rolls back the legacy transaction. Do not expose a
-- second public writer. Exact and quiet paths use their own verified identities.
begin;
create function v21_private.taphoa_legacy_notice_manual_guard(p_message uuid,p_asset uuid)
returns void language plpgsql security invoker set search_path='' as $$
declare m public.v21_messages;t v21_private.taphoa_order_notice_image_uploads;
begin
 select * into m from public.v21_messages where id=p_message and deleted_at is null for update;
 if not found or m.client_id not like 'manual:order:%' then raise exception 'exact_or_quiet_owner_required' using errcode='42501';end if;
 select * into t from v21_private.taphoa_order_notice_image_uploads where message_id=p_message and asset_id=p_asset for update;
 if not found or t.conversation_id<>m.conversation_id or t.sender_account_id<>m.sender_account_id
 or exists(select 1 from v21_private.taphoa_exact_notice_proofs where message_id=p_message)
 then raise exception 'legacy_ticket_unverified' using errcode='42501';end if;
end $$;
revoke all on function v21_private.taphoa_legacy_notice_manual_guard(uuid,uuid) from public,anon,authenticated;

-- Quiet queue is a coalescing generation, not an immediate message. Bind to
-- the exact command stored in the current row, never select latest order log.
-- Read/lock only. A caller must recheck this proof at stage and dispatch in
-- the same transaction; no production queue or dispatch modifications here.
create function v21_private.taphoa_quiet_generation_proof(p_order uuid,p_day date,p_command uuid)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare q v21_private.taphoa_order_edit_quiet_queue; c public.taphoa_command_log; o public.taphoa_orders; snap jsonb; rev text;
begin
 if p_order is null or p_day is null or p_command is null then raise exception 'quiet_input_invalid';end if;
 -- Business order mutation acquires the order before updating its queue.
 -- All new stage/dispatch owners follow order -> queue -> stage -> message.
 select * into o from public.taphoa_orders where id=p_order for share;
 if not found then return jsonb_build_object('ok',false,'reason','quiet_snapshot_unverified');end if;
 select * into q from v21_private.taphoa_order_edit_quiet_queue
 where order_id=p_order and dispatch_date_vn=p_day and status='pending' for update;
 if not found or q.client_id is distinct from 'taphoa:'||p_command||':order-edit'
 then return jsonb_build_object('ok',false,'reason','quiet_generation_changed');end if;
 select * into c from public.taphoa_command_log
 where command_id=p_command and operation='save_order' and result->>'ok'='true' and created_at=q.updated_at;
 if not found then return jsonb_build_object('ok',false,'reason','quiet_snapshot_missing');end if;
 snap:=c.result->'order';
 if o.status<>'delivered' or o.updated_at is distinct from c.created_at
 or o.customer_account_id is distinct from q.customer_account_id
 or snap->>'id' is distinct from p_order::text or snap->>'customer_id' is distinct from q.customer_account_id::text
 or coalesce(snap->>'status','') not in ('done','delivered')
 or not (case when jsonb_typeof(snap->'items')='array' then jsonb_array_length(snap->'items') between 1 and 130 else false end)
 or not v21_private.chat_outbound_allowed(q.customer_account_id,q.client_id)
 then return jsonb_build_object('ok',false,'reason','quiet_snapshot_unverified');end if;
 rev:=encode(sha256(convert_to(jsonb_build_array(c.command_id,c.operation,snap)::text,'UTF8')),'hex');
 return jsonb_build_object('ok',true,'deferred',true,'order_id',p_order,'command_id',p_command,'revision',rev,
 'dispatch_date_vn',p_day,'send_after',q.send_after,'order',snap,'asset_id',q.staged_asset_id);
end $$;
revoke all on function v21_private.taphoa_quiet_generation_proof(uuid,date,uuid) from public,anon,authenticated;
commit;
