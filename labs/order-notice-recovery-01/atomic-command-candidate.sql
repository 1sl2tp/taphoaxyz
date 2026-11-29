-- E3c isolated candidate: atomic registration wrapper, never deployed here.
-- Existing financial RPCs remain unchanged and are invoked once per new command.
begin;
create table v21_private.taphoa_notice_command_receipts(
 command_id uuid primary key,
 actor_id uuid not null,
 request_hash bytea not null,
 operation text not null,
 template_id text not null check(template_id in ('print','minimal','navy','sage')),
 result jsonb not null
);
alter table v21_private.taphoa_notice_command_receipts enable row level security;
revoke all on v21_private.taphoa_notice_command_receipts from public,anon,authenticated,service_role;
create function v21_private.taphoa_notice_order_command(p_operation text,p_command uuid,p_template text,p_args jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ctx jsonb:=public.taphoa_access_context(); actor uuid:=nullif(ctx->>'account_id','')::uuid;
 prior v21_private.taphoa_notice_command_receipts; fingerprint bytea; v_result jsonb; event_id uuid; n integer:=0; owned jsonb:='[]'::jsonb;
begin
 if auth.uid() is null or actor is null or ctx->>'taphoa_role' is distinct from 'admin'
 or not coalesce((ctx->>'allowed')::boolean,false)
 or not exists(select 1 from public.v21_accounts a where a.id=actor and a.auth_user_id=auth.uid() and a.role='admin' and a.locked_at is null and a.deleted_at is null)
 then raise exception 'taphoa_admin_required' using errcode='42501'; end if;
 if p_command is null or p_template is null or p_template not in ('print','minimal','navy','sage')
 or p_operation is null or p_operation not in ('save_order','deliver_order','split_pending_order')
 or jsonb_typeof(p_args) is distinct from 'object'
 then raise exception 'invalid_notice_command' using errcode='22023';end if;
 fingerprint:=sha256(convert_to(jsonb_build_array(p_operation,p_template,p_args)::text,'UTF8'));
 -- Same lock as existing business owner, reentrant within the transaction.
 perform pg_advisory_xact_lock(hashtextextended(p_command::text,0));
 select * into prior from v21_private.taphoa_notice_command_receipts where command_id=p_command;
 if found then
  if prior.actor_id<>actor or prior.request_hash<>fingerprint then raise exception 'command_identity_conflict' using errcode='42501';end if;
  return prior.result;
 end if;
 -- Never adopt an old legacy command, even if it belongs to this admin.
 if exists(select 1 from public.taphoa_command_log where command_id=p_command) then raise exception 'legacy_command_conflict';end if;
 case p_operation
 when 'save_order' then
  v_result:=public.taphoa_save_order(p_args->'order',p_command);
 when 'deliver_order' then
  v_result:=public.taphoa_deliver_order((p_args->>'order_id')::uuid,p_command);
 when 'split_pending_order' then
  v_result:=public.taphoa_split_pending_order((p_args->>'order_id')::uuid,
   array(select jsonb_array_elements_text(p_args->'selected_codes')),p_args->'expected_items',p_args->>'target_status',p_command);
 end case;
 if v_result->>'ok' is distinct from 'true' then raise exception 'business_commit_missing';end if;
 if not exists(select 1 from public.taphoa_command_log l where l.command_id=p_command and l.operation=p_operation and l.created_at=transaction_timestamp() and l.result=v_result)
 then raise exception 'command_commit_missing';end if;
 if v_result->'order'->>'status' in ('done','delivered') then
  event_id:=case when p_operation='split_pending_order' then (v_result->>'child_command_id')::uuid else p_command end;
  if event_id is null then raise exception 'notice_event_missing';end if;
  if exists(select 1 from public.v21_messages m where m.client_id in
   ('taphoa:'||event_id||':order','taphoa:'||event_id||':deliver','taphoa:'||event_id||':order-edit','taphoa:'||event_id||':staff-order')
   and m.sender_account_id<>actor) then raise exception 'notice_actor_mismatch';end if;
  n:=v21_private.taphoa_notice_service_register(event_id,p_template);
  select coalesce(jsonb_agg(jsonb_build_object('message_id',j.message_id,'target',case when m.client_id like '%:staff-order' then 'staff' else 'customer' end) order by m.client_id),'[]'::jsonb)
  into owned from v21_private.taphoa_notice_service_jobs j join public.v21_messages m on m.id=j.message_id where j.command_id=event_id;
  if jsonb_array_length(owned)<>n then raise exception 'notice_registration_mismatch';end if;
 end if;
 -- Business ACK and notice ACK remain distinct; zero jobs can be legitimate opt-out.
 v_result:=v_result||jsonb_build_object('service_notice_jobs',n,'service_notice_registered',n>0,'service_notice_event_id',event_id,'service_notice_owners',owned);
 insert into v21_private.taphoa_notice_command_receipts values(p_command,actor,fingerprint,p_operation,p_template,v_result);
 return v_result;
end $$;
revoke all on function v21_private.taphoa_notice_order_command(text,uuid,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function v21_private.taphoa_notice_order_command(text,uuid,text,jsonb) to authenticated;
create function public.taphoa_notice_order_command(p_operation text,p_command uuid,p_template text,p_args jsonb)
returns jsonb language sql security invoker set search_path='' as $$select v21_private.taphoa_notice_order_command(p_operation,p_command,p_template,p_args)$$;
revoke all on function public.taphoa_notice_order_command(text,uuid,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.taphoa_notice_order_command(text,uuid,text,jsonb) to authenticated;
commit;
