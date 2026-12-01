-- DG518: recovery-only patch. No order/finance writes or new writer.
SET LOCAL lock_timeout='3s';
SET LOCAL statement_timeout='20s';
DO $preflight$ BEGIN
IF md5(pg_get_functiondef('v21_private.taphoa_order_notice_recover_list(integer,boolean,uuid)'::regprocedure))<>'f916b4cec19fa9eba016cbdf62dfcc20'
OR md5(pg_get_functiondef('v21_private.taphoa_order_notice_recover_prepare(uuid)'::regprocedure))<>'31a2f52e929617a486870b6a842383d3'
OR to_regprocedure('v21_storage_private.can_read_taphoa_order_recovery(text)') IS NOT NULL
THEN RAISE EXCEPTION 'dg518_preflight_drift'; END IF; END $preflight$;
CREATE OR REPLACE FUNCTION v21_private.taphoa_order_notice_recover_list(p_limit integer DEFAULT 5, p_include_historical boolean DEFAULT false, p_order_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare ctx jsonb:=public.taphoa_access_context(); actor uuid:=nullif(ctx->>'account_id','')::uuid; result jsonb;
begin
 if auth.uid() is null or actor is null or ctx->>'taphoa_role' is distinct from 'admin'
  or not coalesce((ctx->>'allowed')::boolean,false)
  or not exists(select 1 from public.v21_accounts a where a.id=actor and a.auth_user_id=auth.uid()
   and a.role='admin' and a.locked_at is null and a.deleted_at is null)
 then raise exception 'taphoa_admin_required' using errcode='42501'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('message_id',q.id,'kind',q.kind,'created_at',q.created_at) order by q.created_at,q.id),'[]'::jsonb)
 into result
 from (
  select m.id,m.created_at,split_part(m.client_id,':',3) as kind
  from public.v21_messages m
  join public.taphoa_command_log l on l.command_id::text=split_part(m.client_id,':',2)
   and l.created_at=m.created_at and l.result->>'ok'='true'
   and (case split_part(m.client_id,':',3) when 'staff-order' then l.operation in ('save_order','deliver_order') when 'deliver' then l.operation='deliver_order' else l.operation='save_order' end)
  join public.taphoa_orders o on o.id::text=l.result->'order'->>'id' and o.status='delivered'
   and o.updated_at=l.created_at and o.customer_account_id::text is not distinct from nullif(l.result->'order'->>'customer_id','')
   and o.display_prefix||o.display_no::text=l.result->'order'->>'displayCode'
  left join v21_private.taphoa_order_notice_image_uploads t on t.message_id=m.id
  where m.sender_account_id=actor and m.deleted_at is null and m.body=''
   and m.client_id ~ '^taphoa:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}:(order|order-edit|deliver|staff-order)$'
   and (p_include_historical is not true or p_order_id is not null)
   and (p_order_id is null or o.id=p_order_id)
   and m.created_at between now()-case when p_include_historical is true then interval '30 days' else interval '24 hours' end and now()-interval '30 seconds'
   and t.attached_at is null and (
     (m.created_at<now()-interval '20 minutes' and (t.created_at is null or t.created_at<now()-interval '20 minutes'))
     or (t.created_at<now()-interval '30 seconds' and t.sender_account_id=actor
       and t.order_id=o.id and t.conversation_id=m.conversation_id
       and t.storage_key=actor::text||'/'||m.conversation_id::text||'/'||t.asset_id::text
       and exists(select 1 from storage.objects so where so.bucket_id='v21-media' and so.name=t.storage_key
        and so.owner_id=auth.uid()::text and so.archived_at is null and not so.is_delete_marker
        and split_part(lower(coalesce(so.metadata->>'mimetype','')),';',1)='image/png'
        and coalesce((so.metadata->>'size')::bigint,(so.metadata->>'contentLength')::bigint,0) between 1 and 15728640))
   )
   and not exists(select 1 from public.v21_media_assets a where a.message_id=m.id and a.deleted_at is null)
   and v21_private.taphoa_recovery_order_recipient(actor,m.conversation_id,o.customer_account_id,m.client_id)
  order by m.created_at,m.id limit least(greatest(coalesce(p_limit,5),1),10)
 ) q;
 return result;
end;
$function$;
CREATE OR REPLACE FUNCTION v21_private.taphoa_order_notice_recover_prepare(p_message_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 ctx jsonb:=public.taphoa_access_context();
 actor uuid:=nullif(ctx->>'account_id','')::uuid;
 msg public.v21_messages;
 ord public.taphoa_orders;
 cmd public.taphoa_command_log;
 ticket v21_private.taphoa_order_notice_image_uploads;
 snapshot jsonb;
 asset uuid;
 object_size bigint;
 object_mime text;
 object_owner text;
begin
 if auth.uid() is null or actor is null or ctx->>'taphoa_role' is distinct from 'admin'
  or not coalesce((ctx->>'allowed')::boolean,false)
  or not exists(select 1 from public.v21_accounts a where a.id=actor and a.auth_user_id=auth.uid()
    and a.role='admin' and a.locked_at is null and a.deleted_at is null)
 then raise exception 'taphoa_admin_required' using errcode='42501'; end if;
 select * into msg from public.v21_messages m where m.id=p_message_id
  and m.sender_account_id=actor and m.deleted_at is null and m.body=''
  and m.client_id ~ '^taphoa:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}:(order|deliver|order-edit|staff-order)$'
  and m.created_at>=now()-interval '30 days' for update;
 if not found then return jsonb_build_object('ok',false,'reason','notice_not_eligible'); end if;
 select * into cmd from public.taphoa_command_log l
 where l.command_id=split_part(msg.client_id,':',2)::uuid
   and (case split_part(msg.client_id,':',3) when 'staff-order' then l.operation in ('save_order','deliver_order') when 'deliver' then l.operation='deliver_order' else l.operation='save_order' end)
   and l.created_at=msg.created_at and l.result->>'ok'='true';
 if not found then return jsonb_build_object('ok',false,'reason','snapshot_not_found'); end if;
 snapshot:=cmd.result->'order';
 if coalesce(snapshot->>'id','') !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
   or coalesce(snapshot->>'status','') not in ('done','delivered')
   or jsonb_typeof(snapshot->'items') is distinct from 'array'
 then return jsonb_build_object('ok',false,'reason','snapshot_invalid'); end if;
 if jsonb_array_length(snapshot->'items') not between 1 and 130 then
   return jsonb_build_object('ok',false,'reason','snapshot_invalid');
 end if;
 select * into ord from public.taphoa_orders o where o.id=(snapshot->>'id')::uuid
  and o.status='delivered' and o.customer_account_id::text is not distinct from nullif(snapshot->>'customer_id','')
  and o.display_prefix||o.display_no::text=snapshot->>'displayCode'
  and o.updated_at=cmd.created_at;
 if not found then return jsonb_build_object('ok',false,'reason','order_changed'); end if;
 if not v21_private.taphoa_recovery_order_recipient(actor,msg.conversation_id,ord.customer_account_id,msg.client_id)
 then return jsonb_build_object('ok',false,'reason','recipient_not_allowed'); end if;
 if exists(select 1 from public.v21_media_assets a where a.message_id=msg.id and a.deleted_at is null) then
   return jsonb_build_object('ok',false,'reason','media_exists_review');
 end if;
 select * into ticket from v21_private.taphoa_order_notice_image_uploads t where t.message_id=msg.id for update;
 if found then
   if ticket.order_id is distinct from ord.id or ticket.sender_account_id is distinct from actor
    or ticket.conversation_id is distinct from msg.conversation_id or ticket.attached_at is not null
    or ticket.storage_key is distinct from actor::text||'/'||msg.conversation_id::text||'/'||ticket.asset_id::text
   then return jsonb_build_object('ok',false,'reason','ticket_conflict'); end if;
   select coalesce((o.metadata->>'size')::bigint,(o.metadata->>'contentLength')::bigint,0),
    split_part(lower(coalesce(o.metadata->>'mimetype','')),';',1),o.owner_id
    into object_size,object_mime,object_owner
   from storage.objects o where o.bucket_id='v21-media' and o.name=ticket.storage_key
    and o.archived_at is null and not o.is_delete_marker;
   if found then
     if ticket.created_at>=now()-interval '30 seconds' then
       return jsonb_build_object('ok',false,'reason','active_ticket');
     end if;
     -- Existing bytes are never overwritten. A future authenticated client
     -- must validate PNG signature/IHDR and size before reusing the same upload.
     if object_mime is distinct from 'image/png' or object_owner is distinct from auth.uid()::text
       or object_size not between 1 and 15728640
     then return jsonb_build_object('ok',false,'reason','storage_conflict'); end if;
     update v21_private.taphoa_order_notice_image_uploads set created_at=now() where message_id=msg.id;
     return jsonb_build_object('ok',true,'mode','reuse_upload','order',snapshot,'message_id',msg.id,
       'asset_id',ticket.asset_id,'storage_key',ticket.storage_key,'size_bytes',object_size);
   end if;
   -- Never rotate an in-flight ticket before its original timeout.
   if ticket.created_at>=now()-interval '20 minutes' then
     return jsonb_build_object('ok',false,'reason','active_ticket');
   end if;
 else
   if msg.created_at>=now()-interval '20 minutes' then
     return jsonb_build_object('ok',false,'reason','active_notice');
   end if;
 end if;
 -- Missing/expired object: rotate ticket asset; late old upload cannot attach.
 asset:=gen_random_uuid();
 insert into v21_private.taphoa_order_notice_image_uploads
   (message_id,order_id,sender_account_id,conversation_id,asset_id,storage_key,created_at)
 values(msg.id,ord.id,actor,msg.conversation_id,asset,actor::text||'/'||msg.conversation_id::text||'/'||asset::text,now())
 on conflict(message_id) do update set asset_id=excluded.asset_id,storage_key=excluded.storage_key,created_at=excluded.created_at;
 return jsonb_build_object('ok',true,'mode','render_original','order',snapshot,'message_id',msg.id,
   'asset_id',asset,'storage_key',actor::text||'/'||msg.conversation_id::text||'/'||asset::text);
end;
$function$;
CREATE FUNCTION v21_storage_private.can_read_taphoa_order_recovery(p_key text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO '' AS $dg518$
SELECT auth.uid() IS NOT NULL AND EXISTS (
 SELECT 1 FROM v21_private.taphoa_order_notice_image_uploads t
 JOIN public.v21_messages m ON m.id=t.message_id AND m.sender_account_id=t.sender_account_id AND m.conversation_id=t.conversation_id
 JOIN public.v21_accounts a ON a.id=t.sender_account_id AND a.auth_user_id=auth.uid() AND a.role='admin' AND a.deleted_at IS NULL AND a.locked_at IS NULL
 JOIN public.taphoa_command_log l ON l.command_id::text=split_part(m.client_id,':',2) AND l.created_at=m.created_at AND l.result->>'ok'='true'
 JOIN public.taphoa_orders o ON o.id=t.order_id AND o.id::text=l.result->'order'->>'id' AND o.status='delivered' AND o.updated_at=l.created_at
 WHERE t.storage_key=p_key AND t.storage_key=a.id::text||'/'||m.conversation_id::text||'/'||t.asset_id::text
 AND t.attached_at IS NULL AND t.created_at>=now()-interval '20 minutes'
 AND m.deleted_at IS NULL AND m.body='' AND m.created_at>=now()-interval '30 days'
 AND m.client_id ~ '^taphoa:[0-9a-f-]{36}:(order|deliver|order-edit|staff-order)$'
 AND (CASE split_part(m.client_id,':',3) WHEN 'staff-order' THEN l.operation IN ('save_order','deliver_order') WHEN 'deliver' THEN l.operation='deliver_order' ELSE l.operation='save_order' END)
 AND o.customer_account_id::text IS NOT DISTINCT FROM nullif(l.result->'order'->>'customer_id','')
 AND o.display_prefix||o.display_no::text=l.result->'order'->>'displayCode'
 AND (public.taphoa_access_context()->>'allowed')::boolean IS TRUE
 AND public.taphoa_access_context()->>'taphoa_role'='admin'
 AND public.taphoa_access_context()->>'account_id'=a.id::text
 AND v21_private.taphoa_recovery_order_recipient(a.id,m.conversation_id,o.customer_account_id,m.client_id)
 AND NOT EXISTS(SELECT 1 FROM public.v21_media_assets x WHERE x.message_id=m.id AND x.deleted_at IS NULL)
);
$dg518$;
REVOKE ALL ON FUNCTION v21_storage_private.can_read_taphoa_order_recovery(text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION v21_storage_private.can_read_taphoa_order_recovery(text) TO authenticated;
CREATE POLICY taphoa_order_recovery_pending_read ON storage.objects FOR SELECT TO authenticated
USING(bucket_id='v21-media' AND owner_id=auth.uid()::text AND archived_at IS NULL AND NOT is_delete_marker
AND v21_storage_private.can_read_taphoa_order_recovery(name));

DO $check$ BEGIN
IF has_function_privilege('anon','v21_storage_private.can_read_taphoa_order_recovery(text)','execute')
OR has_function_privilege('service_role','v21_storage_private.can_read_taphoa_order_recovery(text)','execute')
OR v21_storage_private.can_read_taphoa_order_recovery('invalid')
THEN RAISE EXCEPTION 'dg518_acl_failure'; END IF;
END $check$;
