-- DG518 unattended completion of ALREADY uploaded browser PNG only.
-- Not applied. No order RPC, message creation, finance writes, template guess,
-- upload or user impersonation. Foreground uses the SAME original ticket.
CREATE TABLE v21_private.taphoa_uploaded_notice_leases(
 message_id uuid PRIMARY KEY, asset_id uuid NOT NULL, object_version text NOT NULL,
 lease_token uuid NOT NULL UNIQUE, lease_until timestamptz NOT NULL,
 attempts integer NOT NULL CHECK(attempts BETWEEN 1 AND 8),
 consumed boolean NOT NULL DEFAULT false, attached_at timestamptz
);
ALTER TABLE v21_private.taphoa_uploaded_notice_leases ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON v21_private.taphoa_uploaded_notice_leases FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION v21_private.taphoa_uploaded_notice_candidates(p_message uuid DEFAULT NULL)
RETURNS TABLE(message_id uuid,asset_id uuid,storage_key text,object_version text,size_bytes bigint)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $$
 SELECT t.message_id,t.asset_id,t.storage_key,o.version,
 coalesce((o.metadata->>'size')::bigint,(o.metadata->>'contentLength')::bigint,0)
 FROM v21_private.taphoa_order_notice_image_uploads t
 JOIN public.v21_messages m ON m.id=t.message_id AND m.sender_account_id=t.sender_account_id AND m.conversation_id=t.conversation_id
 JOIN public.v21_accounts a ON a.id=t.sender_account_id AND a.role='admin' AND a.deleted_at IS NULL AND a.locked_at IS NULL
 JOIN public.taphoa_command_log l ON l.command_id::text=split_part(m.client_id,':',2) AND l.created_at=m.created_at AND l.result->>'ok'='true'
 JOIN public.taphoa_orders ord ON ord.id=t.order_id AND ord.id::text=l.result->'order'->>'id' AND ord.status='delivered' AND ord.updated_at=l.created_at
 JOIN storage.objects o ON o.bucket_id='v21-media' AND o.name=t.storage_key AND o.owner_id=a.auth_user_id::text AND o.archived_at IS NULL AND NOT o.is_delete_marker
 WHERE (p_message IS NULL OR t.message_id=p_message)
 AND m.created_at BETWEEN now()-interval '24 hours' AND now()-interval '60 seconds'
 AND t.created_at<now()-interval '60 seconds'
 AND m.deleted_at IS NULL AND m.body='' AND t.attached_at IS NULL
 AND m.client_id ~ '^taphoa:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}:(order|deliver|order-edit|staff-order)$'
 AND CASE split_part(m.client_id,':',3) WHEN 'staff-order' THEN l.operation IN ('save_order','deliver_order') WHEN 'deliver' THEN l.operation IN ('save_order','deliver_order') ELSE l.operation='save_order' END
 AND ord.customer_account_id::text IS NOT DISTINCT FROM nullif(l.result->'order'->>'customer_id','')
 AND ord.display_prefix||ord.display_no::text=l.result->'order'->>'displayCode'
 AND t.storage_key=t.sender_account_id::text||'/'||t.conversation_id::text||'/'||t.asset_id::text
 AND o.version IS NOT NULL AND o.version<>'' AND o.version<>'pending'
 AND split_part(lower(coalesce(o.metadata->>'mimetype','')),';',1)='image/png'
 AND coalesce((o.metadata->>'size')::bigint,(o.metadata->>'contentLength')::bigint,0) BETWEEN 24 AND 15728640
 AND v21_private.taphoa_recovery_order_recipient(t.sender_account_id,m.conversation_id,ord.customer_account_id,m.client_id)
 AND NOT EXISTS(SELECT 1 FROM public.v21_media_assets x WHERE x.message_id=m.id AND x.deleted_at IS NULL)
$$;
REVOKE ALL ON FUNCTION v21_private.taphoa_uploaded_notice_candidates(uuid) FROM PUBLIC,anon,authenticated,service_role;

-- Only cron/DB owner issues one-time, short-lived dispatch capabilities.
-- No HTTP call if no work. Attempts bounded across restarts.
CREATE FUNCTION v21_private.taphoa_uploaded_notice_issue()
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE r record; token uuid; out_tokens jsonb:='[]'; 
BEGIN
 IF NOT pg_try_advisory_xact_lock(5181201) THEN RETURN out_tokens; END IF;
 FOR r IN SELECT c.* FROM v21_private.taphoa_uploaded_notice_candidates(NULL) c
 LEFT JOIN v21_private.taphoa_uploaded_notice_leases j USING(message_id)
 WHERE j.message_id IS NULL OR (j.attached_at IS NULL AND j.lease_until<=clock_timestamp() AND j.attempts<8)
 ORDER BY c.message_id LIMIT 5 LOOP
  token:=gen_random_uuid();
  INSERT INTO v21_private.taphoa_uploaded_notice_leases AS j(message_id,asset_id,object_version,lease_token,lease_until,attempts)
  VALUES(r.message_id,r.asset_id,r.object_version,token,clock_timestamp()+interval '5 minutes',1)
  ON CONFLICT(message_id) DO UPDATE SET asset_id=excluded.asset_id,object_version=excluded.object_version,
   lease_token=excluded.lease_token,lease_until=excluded.lease_until,attempts=j.attempts+1,consumed=false
   WHERE j.attached_at IS NULL AND j.lease_until<=clock_timestamp() AND j.attempts<8;
  IF FOUND THEN out_tokens:=out_tokens||jsonb_build_array(token); END IF;
 END LOOP;
 RETURN out_tokens;
END $$;
REVOKE ALL ON FUNCTION v21_private.taphoa_uploaded_notice_issue() FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.taphoa_uploaded_notice_claim(p_token uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE j v21_private.taphoa_uploaded_notice_leases; c record;
BEGIN
 IF current_setting('role',true) IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'service_only' USING ERRCODE='42501'; END IF;
 SELECT * INTO j FROM v21_private.taphoa_uploaded_notice_leases WHERE lease_token=p_token FOR UPDATE;
 IF NOT FOUND OR j.consumed OR j.attached_at IS NOT NULL OR j.lease_until<=clock_timestamp() THEN RETURN NULL; END IF;
 SELECT * INTO c FROM v21_private.taphoa_uploaded_notice_candidates(j.message_id) WHERE asset_id=j.asset_id AND object_version=j.object_version;
 IF NOT FOUND THEN RETURN NULL; END IF;
 UPDATE v21_private.taphoa_uploaded_notice_leases SET consumed=true WHERE message_id=j.message_id;
 RETURN to_jsonb(c);
END $$;
CREATE FUNCTION public.taphoa_uploaded_notice_finish(p_token uuid,p_message uuid,p_asset uuid,p_version text,p_bytes bigint,p_width integer,p_height integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE j v21_private.taphoa_uploaded_notice_leases; t v21_private.taphoa_order_notice_image_uploads; c record;
BEGIN
 IF current_setting('role',true) IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'service_only' USING ERRCODE='42501'; END IF;
 IF p_bytes IS NULL OR p_bytes NOT BETWEEN 24 AND 15728640 OR p_width IS NULL OR p_width NOT BETWEEN 1 AND 20000 OR p_height IS NULL OR p_height NOT BETWEEN 1 AND 20000 THEN RAISE EXCEPTION 'invalid_png_metadata'; END IF;
 -- Same message/ticket locks and canonical asset ID as existing recovery API.
 PERFORM 1 FROM public.v21_messages WHERE id=p_message FOR UPDATE;
 SELECT * INTO STRICT t FROM v21_private.taphoa_order_notice_image_uploads WHERE message_id=p_message AND asset_id=p_asset FOR UPDATE;
 SELECT * INTO j FROM v21_private.taphoa_uploaded_notice_leases WHERE message_id=p_message FOR UPDATE;
 IF NOT FOUND OR j.lease_token IS DISTINCT FROM p_token OR j.asset_id IS DISTINCT FROM p_asset OR j.object_version IS DISTINCT FROM p_version OR NOT j.consumed OR j.lease_until<=clock_timestamp() THEN RAISE EXCEPTION 'stale_lease' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.taphoa_orders WHERE id=t.order_id FOR SHARE;
 PERFORM 1 FROM storage.objects WHERE bucket_id='v21-media' AND name=t.storage_key AND version=p_version AND archived_at IS NULL AND NOT is_delete_marker FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'storage_changed'; END IF;
 -- If the foreground finished first, do not insert anything again.
 IF t.attached_at IS NULL THEN
  SELECT * INTO c FROM v21_private.taphoa_uploaded_notice_candidates(p_message) WHERE asset_id=p_asset AND object_version=p_version AND size_bytes=p_bytes;
  IF NOT FOUND THEN RAISE EXCEPTION 'notice_changed'; END IF;
  INSERT INTO public.v21_media_assets(id,message_id,conversation_id,owner_account_id,kind,mime_type,storage_key,size_bytes,width_px,height_px)
   VALUES(t.asset_id,t.message_id,t.conversation_id,t.sender_account_id,'image','image/png',t.storage_key,p_bytes,p_width,p_height)
   ON CONFLICT(id) DO NOTHING;
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.v21_media_assets a WHERE a.id=p_asset AND a.message_id=p_message AND a.conversation_id=t.conversation_id AND a.owner_account_id=t.sender_account_id AND a.deleted_at IS NULL AND a.kind='image' AND a.mime_type='image/png' AND a.storage_key=t.storage_key AND a.size_bytes=p_bytes AND a.width_px=p_width AND a.height_px=p_height)
 OR EXISTS(SELECT 1 FROM public.v21_media_assets a WHERE a.message_id=p_message AND a.deleted_at IS NULL AND a.id<>p_asset) THEN RAISE EXCEPTION 'chat_ack_unverified'; END IF;
 UPDATE v21_private.taphoa_order_notice_image_uploads SET attached_at=coalesce(attached_at,clock_timestamp()) WHERE message_id=p_message;
 UPDATE v21_private.taphoa_uploaded_notice_leases SET attached_at=coalesce(attached_at,clock_timestamp()) WHERE message_id=p_message;
 RETURN jsonb_build_object('ok',true,'message_id',p_message,'asset_id',p_asset,'stage','attached');
END $$;
REVOKE ALL ON FUNCTION public.taphoa_uploaded_notice_claim(uuid),public.taphoa_uploaded_notice_finish(uuid,uuid,uuid,text,bigint,integer,integer) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.taphoa_uploaded_notice_claim(uuid),public.taphoa_uploaded_notice_finish(uuid,uuid,uuid,text,bigint,integer,integer) TO service_role;

CREATE TABLE v21_private.taphoa_uploaded_notice_wake(
 singleton boolean PRIMARY KEY CHECK(singleton),
 armed_until timestamptz NOT NULL,
 last_taken_at timestamptz
);
ALTER TABLE v21_private.taphoa_uploaded_notice_wake ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON v21_private.taphoa_uploaded_notice_wake FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION v21_private.taphoa_uploaded_notice_arm(p_idle_probe boolean DEFAULT false)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
BEGIN
 IF NOT pg_try_advisory_xact_lock(5181202) THEN RETURN false; END IF;
 IF NOT p_idle_probe AND NOT EXISTS(
  SELECT 1 FROM v21_private.taphoa_uploaded_notice_candidates(NULL) c
  LEFT JOIN v21_private.taphoa_uploaded_notice_leases j USING(message_id)
  WHERE j.message_id IS NULL OR (j.attached_at IS NULL AND j.lease_until<=clock_timestamp() AND j.attempts<8)
 ) THEN RETURN false; END IF;
 INSERT INTO v21_private.taphoa_uploaded_notice_wake AS w(singleton,armed_until)
 VALUES(true,clock_timestamp()+interval '50 seconds')
 ON CONFLICT(singleton) DO UPDATE SET armed_until=excluded.armed_until
 WHERE w.armed_until<=clock_timestamp()
 AND (w.last_taken_at IS NULL OR w.last_taken_at<=clock_timestamp()-interval '50 seconds');
 RETURN FOUND;
END $$;
REVOKE ALL ON FUNCTION v21_private.taphoa_uploaded_notice_arm(boolean) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.taphoa_uploaded_notice_take_wake()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF current_setting('role',true) IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'service_only' USING ERRCODE='42501'; END IF;
 UPDATE v21_private.taphoa_uploaded_notice_wake SET armed_until=clock_timestamp(),last_taken_at=clock_timestamp()
 WHERE singleton AND armed_until>clock_timestamp();
 IF NOT FOUND THEN RETURN '[]'::jsonb; END IF;
 RETURN v21_private.taphoa_uploaded_notice_issue();
END $$;
REVOKE ALL ON FUNCTION public.taphoa_uploaded_notice_take_wake() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.taphoa_uploaded_notice_take_wake() TO service_role;
