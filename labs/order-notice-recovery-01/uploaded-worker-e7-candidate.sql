-- E7 isolated candidate. Apply only after uploaded-worker-candidate.sql.
-- Extends the SAME lease, wake and finish owner. No new order/message/media writer.
-- Admission is disabled by default until canonical renderer/Storage/recipient proof.
BEGIN;
ALTER TABLE v21_private.taphoa_uploaded_notice_leases
 ADD COLUMN render_owned boolean NOT NULL DEFAULT false,
 ADD COLUMN render_sha256 text,
 ADD COLUMN render_bytes bigint,
 ADD CONSTRAINT taphoa_e7_render_proof CHECK (
   (render_sha256 IS NULL AND render_bytes IS NULL) OR
   (render_owned AND render_sha256 ~ '^[0-9a-f]{64}$' AND render_bytes BETWEEN 24 AND 15728640 AND render_sha256 IS NOT NULL AND render_bytes IS NOT NULL)
 );
CREATE TABLE v21_private.taphoa_uploaded_notice_render_control(
 singleton boolean PRIMARY KEY CHECK(singleton), enabled boolean NOT NULL DEFAULT false,
 command_scope uuid,
 probe_requested_until timestamptz,
 probe_claimed_at timestamptz,
 probe_result jsonb
);
INSERT INTO v21_private.taphoa_uploaded_notice_render_control(singleton,enabled) VALUES(true,false);
ALTER TABLE v21_private.taphoa_uploaded_notice_render_control ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON v21_private.taphoa_uploaded_notice_render_control FROM PUBLIC,anon,authenticated,service_role;

-- Automatic recovery is bounded to current, recent revisions. No historical replay.
-- Existing foreground tickets retain their entire original 20 minute window.
-- No Storage object (even an archived/conflicting object) may be overwritten.
CREATE FUNCTION v21_private.taphoa_render_notice_candidates(p_message uuid DEFAULT NULL)
RETURNS TABLE(message_id uuid,order_id uuid,sender_account_id uuid,conversation_id uuid,ticket_asset uuid,created_at timestamptz,snapshot jsonb)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $$
 SELECT m.id,o.id,m.sender_account_id,m.conversation_id,t.asset_id,m.created_at,l.result->'order'
 FROM public.v21_messages m
 JOIN public.v21_accounts a ON a.id=m.sender_account_id AND a.role='admin' AND a.auth_user_id IS NOT NULL AND a.deleted_at IS NULL AND a.locked_at IS NULL
 JOIN public.taphoa_command_log l ON l.command_id::text=split_part(m.client_id,':',2) AND l.created_at=m.created_at AND l.result->>'ok'='true'
 JOIN public.taphoa_orders o ON o.id::text=l.result->'order'->>'id' AND o.status='delivered' AND o.updated_at=l.created_at
 LEFT JOIN v21_private.taphoa_order_notice_image_uploads t ON t.message_id=m.id
 LEFT JOIN v21_private.taphoa_uploaded_notice_leases j ON j.message_id=m.id
 WHERE (p_message IS NULL OR m.id=p_message)
 AND (coalesce(j.render_owned,false) OR EXISTS(SELECT 1 FROM v21_private.taphoa_uploaded_notice_render_control WHERE singleton AND enabled AND (command_scope IS NULL OR command_scope=l.command_id)))
 AND m.created_at BETWEEN now()-interval '24 hours' AND now()-interval '20 minutes'
 AND m.deleted_at IS NULL AND m.body=''
 AND m.client_id ~ '^taphoa:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}:(order|deliver|order-edit|staff-order)$'
 AND CASE split_part(m.client_id,':',3) WHEN 'staff-order' THEN l.operation IN ('save_order','deliver_order') WHEN 'deliver' THEN l.operation IN ('save_order','deliver_order') ELSE l.operation='save_order' END
 AND o.customer_account_id::text IS NOT DISTINCT FROM nullif(l.result->'order'->>'customer_id','')
 AND o.display_prefix||o.display_no::text=l.result->'order'->>'displayCode'
 AND l.result->'order'->>'status' IN ('done','delivered')
 AND CASE WHEN jsonb_typeof(l.result->'order'->'items')='array' THEN jsonb_array_length(l.result->'order'->'items') BETWEEN 1 AND 130 ELSE false END
 AND (t.message_id IS NULL OR (t.attached_at IS NULL AND t.order_id=o.id AND t.sender_account_id=m.sender_account_id AND t.conversation_id=m.conversation_id
   AND t.storage_key=m.sender_account_id::text||'/'||m.conversation_id::text||'/'||t.asset_id::text
   AND (t.created_at<now()-interval '20 minutes' OR (j.render_owned AND j.asset_id=t.asset_id))
   AND NOT EXISTS(SELECT 1 FROM storage.objects s WHERE s.bucket_id='v21-media' AND s.name=t.storage_key)))
 AND v21_private.taphoa_recovery_order_recipient(m.sender_account_id,m.conversation_id,o.customer_account_id,m.client_id)
 AND NOT EXISTS(SELECT 1 FROM public.v21_media_assets x WHERE x.message_id=m.id AND x.deleted_at IS NULL)
$$;
REVOKE ALL ON FUNCTION v21_private.taphoa_render_notice_candidates(uuid) FROM PUBLIC,anon,authenticated,service_role;

-- After exclusive transfer, existing foreground owners cannot rotate the ticket
-- or attach a competing asset. Only the already deployed service role/finish path.
CREATE FUNCTION v21_private.taphoa_e7_render_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF current_setting('role',true) IS DISTINCT FROM 'service_role' AND EXISTS(
  SELECT 1 FROM v21_private.taphoa_uploaded_notice_leases j WHERE j.message_id=NEW.message_id AND j.render_owned
 ) THEN RAISE EXCEPTION 'server_owned_notice' USING ERRCODE='42501'; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION v21_private.taphoa_e7_render_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER taphoa_e7_ticket_guard BEFORE INSERT OR UPDATE ON v21_private.taphoa_order_notice_image_uploads
 FOR EACH ROW EXECUTE FUNCTION v21_private.taphoa_e7_render_guard();
CREATE TRIGGER taphoa_e7_media_guard BEFORE INSERT ON public.v21_media_assets
 FOR EACH ROW EXECUTE FUNCTION v21_private.taphoa_e7_render_guard();

-- Existing browser-owned PNGs retain the original ownership test. Server-owned
-- objects require the exact fenced ticket and previously committed render proof.
CREATE OR REPLACE FUNCTION v21_private.taphoa_uploaded_notice_candidates(p_message uuid DEFAULT NULL)
RETURNS TABLE(message_id uuid,asset_id uuid,storage_key text,object_version text,size_bytes bigint)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $$
 SELECT t.message_id,t.asset_id,t.storage_key,o.version,
 coalesce((o.metadata->>'size')::bigint,(o.metadata->>'contentLength')::bigint,0)
 FROM v21_private.taphoa_order_notice_image_uploads t
 JOIN public.v21_messages m ON m.id=t.message_id AND m.sender_account_id=t.sender_account_id AND m.conversation_id=t.conversation_id
 JOIN public.v21_accounts a ON a.id=t.sender_account_id AND a.role='admin' AND a.deleted_at IS NULL AND a.locked_at IS NULL
 JOIN public.taphoa_command_log l ON l.command_id::text=split_part(m.client_id,':',2) AND l.created_at=m.created_at AND l.result->>'ok'='true'
 JOIN public.taphoa_orders ord ON ord.id=t.order_id AND ord.id::text=l.result->'order'->>'id' AND ord.status='delivered' AND ord.updated_at=l.created_at
 LEFT JOIN v21_private.taphoa_uploaded_notice_leases j ON j.message_id=t.message_id
 JOIN storage.objects o ON o.bucket_id='v21-media' AND o.name=t.storage_key AND ((NOT coalesce(j.render_owned,false) AND o.owner_id=a.auth_user_id::text) OR (j.render_owned AND j.asset_id=t.asset_id AND o.owner_id IS NULL AND j.render_sha256 IS NOT NULL AND j.render_bytes=coalesce((o.metadata->>'size')::bigint,(o.metadata->>'contentLength')::bigint,0))) AND o.archived_at IS NULL AND NOT o.is_delete_marker
 WHERE (p_message IS NULL OR t.message_id=p_message)
 AND m.created_at BETWEEN now()-interval '24 hours' AND now()-interval '60 seconds'
 AND (t.created_at<now()-interval '60 seconds' OR (j.render_owned AND j.asset_id=t.asset_id))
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

CREATE OR REPLACE FUNCTION v21_private.taphoa_uploaded_notice_issue()
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
DECLARE r record; v_candidate record; t v21_private.taphoa_order_notice_image_uploads; token uuid; asset uuid; key text; out_tokens jsonb:='[]';
BEGIN
 IF NOT pg_try_advisory_xact_lock(5181201) THEN RETURN out_tokens; END IF;
 -- Keep existing uploaded recovery first. Preserve the durable render proof on retry.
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
 FOR r IN SELECT q.message_id FROM v21_private.taphoa_render_notice_candidates(NULL) q
 LEFT JOIN v21_private.taphoa_uploaded_notice_leases j USING(message_id)
 WHERE j.message_id IS NULL OR (j.attached_at IS NULL AND j.lease_until<=clock_timestamp() AND j.attempts<8)
 ORDER BY q.created_at,q.message_id LIMIT (5-jsonb_array_length(out_tokens)) LOOP
  BEGIN
   -- Same lock order as finish. Never steal a live foreground ticket or wait on it.
   PERFORM 1 FROM public.v21_messages WHERE id=r.message_id FOR UPDATE NOWAIT;
   IF NOT FOUND THEN CONTINUE; END IF;
   SELECT * INTO t FROM v21_private.taphoa_order_notice_image_uploads WHERE message_id=r.message_id FOR UPDATE NOWAIT;
   SELECT * INTO v_candidate FROM v21_private.taphoa_render_notice_candidates(r.message_id);
   IF NOT FOUND THEN CONTINUE; END IF;
   PERFORM 1 FROM public.taphoa_orders WHERE id=v_candidate.order_id FOR SHARE NOWAIT;
   SELECT * INTO v_candidate FROM v21_private.taphoa_render_notice_candidates(r.message_id);
   IF NOT FOUND THEN CONTINUE; END IF;
   token:=gen_random_uuid();asset:=gen_random_uuid();
   key:=v_candidate.sender_account_id::text||'/'||v_candidate.conversation_id::text||'/'||asset::text;
   INSERT INTO v21_private.taphoa_uploaded_notice_leases AS j(message_id,asset_id,object_version,lease_token,lease_until,attempts,render_owned)
    VALUES(v_candidate.message_id,asset,'render-pending',token,clock_timestamp()+interval '5 minutes',1,true)
    ON CONFLICT(message_id) DO UPDATE SET asset_id=excluded.asset_id,object_version=excluded.object_version,
     lease_token=excluded.lease_token,lease_until=excluded.lease_until,attempts=j.attempts+1,consumed=false,
     render_owned=true,render_sha256=NULL,render_bytes=NULL
    WHERE j.attached_at IS NULL AND j.lease_until<=clock_timestamp() AND j.attempts<8;
   IF NOT FOUND THEN CONTINUE; END IF;
   IF v_candidate.ticket_asset IS NULL THEN
    INSERT INTO v21_private.taphoa_order_notice_image_uploads(message_id,order_id,sender_account_id,conversation_id,asset_id,storage_key,created_at)
    VALUES(v_candidate.message_id,v_candidate.order_id,v_candidate.sender_account_id,v_candidate.conversation_id,asset,key,clock_timestamp()) ON CONFLICT(message_id) DO NOTHING;
   ELSE
    UPDATE v21_private.taphoa_order_notice_image_uploads SET asset_id=asset,storage_key=key,created_at=clock_timestamp()
     WHERE message_id=v_candidate.message_id AND asset_id=v_candidate.ticket_asset AND attached_at IS NULL;
   END IF;
   IF NOT FOUND THEN RAISE EXCEPTION 'ticket_race' USING ERRCODE='40001'; END IF;
   out_tokens:=out_tokens||jsonb_build_array(token);
  EXCEPTION WHEN lock_not_available OR serialization_failure THEN
   -- Roll back this transfer only; other recipients continue.
   NULL;
  END;
 END LOOP;
 RETURN out_tokens;
END $$;

CREATE OR REPLACE FUNCTION public.taphoa_uploaded_notice_claim(p_token uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE j v21_private.taphoa_uploaded_notice_leases; c record; t v21_private.taphoa_order_notice_image_uploads;
BEGIN
 IF current_setting('role',true) IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'service_only' USING ERRCODE='42501'; END IF;
 SELECT * INTO j FROM v21_private.taphoa_uploaded_notice_leases WHERE lease_token=p_token FOR UPDATE;
 IF NOT FOUND OR j.consumed OR j.attached_at IS NOT NULL OR j.lease_until<=clock_timestamp() THEN RETURN NULL; END IF;
 IF j.render_owned AND j.object_version='render-pending' THEN
  SELECT * INTO c FROM v21_private.taphoa_render_notice_candidates(j.message_id) WHERE ticket_asset=j.asset_id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  SELECT * INTO t FROM v21_private.taphoa_order_notice_image_uploads WHERE message_id=j.message_id AND asset_id=j.asset_id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  UPDATE v21_private.taphoa_uploaded_notice_leases SET consumed=true WHERE message_id=j.message_id;
  -- The explicit recovery policy uses the canonical documented print fallback.
  -- Original browser-local theme is not stored in older command snapshots.
  RETURN jsonb_build_object('mode','render_original','message_id',j.message_id,'asset_id',j.asset_id,'storage_key',t.storage_key,
   'template_id','print','order',c.snapshot);
 END IF;
 SELECT * INTO c FROM v21_private.taphoa_uploaded_notice_candidates(j.message_id) WHERE asset_id=j.asset_id AND object_version=j.object_version;
 IF NOT FOUND THEN RETURN NULL; END IF;
 UPDATE v21_private.taphoa_uploaded_notice_leases SET consumed=true WHERE message_id=j.message_id;
 RETURN to_jsonb(c)||CASE WHEN j.render_owned THEN jsonb_build_object('render_sha256',j.render_sha256) ELSE '{}'::jsonb END;
END $$;

-- Record the generated bytes' digest before the Storage write. A lost upload ACK
-- can be reconciled on the next lease from the same proof, not a blind overwrite.
CREATE FUNCTION public.taphoa_uploaded_notice_render_prepare(p_token uuid,p_message uuid,p_asset uuid,p_sha256 text,p_bytes bigint)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE j v21_private.taphoa_uploaded_notice_leases; t v21_private.taphoa_order_notice_image_uploads;
BEGIN
 IF current_setting('role',true) IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'service_only' USING ERRCODE='42501'; END IF;
 IF p_sha256 IS NULL OR p_sha256 !~ '^[0-9a-f]{64}$' OR p_bytes IS NULL OR p_bytes NOT BETWEEN 24 AND 15728640 THEN RAISE EXCEPTION 'render_proof_invalid'; END IF;
 PERFORM 1 FROM public.v21_messages WHERE id=p_message FOR UPDATE;
 SELECT * INTO STRICT t FROM v21_private.taphoa_order_notice_image_uploads WHERE message_id=p_message AND asset_id=p_asset FOR UPDATE;
 SELECT * INTO j FROM v21_private.taphoa_uploaded_notice_leases WHERE message_id=p_message FOR UPDATE;
 IF NOT FOUND OR NOT j.render_owned OR j.object_version<>'render-pending' OR NOT j.consumed OR j.attached_at IS NOT NULL
   OR j.lease_token IS DISTINCT FROM p_token OR j.asset_id IS DISTINCT FROM p_asset OR j.lease_until<=clock_timestamp() THEN RAISE EXCEPTION 'stale_lease' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.taphoa_orders WHERE id=t.order_id FOR SHARE;
 IF NOT EXISTS(SELECT 1 FROM v21_private.taphoa_render_notice_candidates(p_message) WHERE ticket_asset=p_asset) THEN RAISE EXCEPTION 'notice_changed'; END IF;
 IF j.render_sha256 IS NOT NULL AND (j.render_sha256 IS DISTINCT FROM p_sha256 OR j.render_bytes IS DISTINCT FROM p_bytes) THEN RAISE EXCEPTION 'render_proof_conflict'; END IF;
 UPDATE v21_private.taphoa_uploaded_notice_leases SET render_sha256=p_sha256,render_bytes=p_bytes WHERE message_id=p_message;
 RETURN jsonb_build_object('ok',true,'message_id',p_message,'asset_id',p_asset,'storage_key',t.storage_key);
END $$;
CREATE FUNCTION public.taphoa_uploaded_notice_render_seal(p_token uuid,p_message uuid,p_asset uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE j v21_private.taphoa_uploaded_notice_leases; t v21_private.taphoa_order_notice_image_uploads; c record;
BEGIN
 IF current_setting('role',true) IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'service_only' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.v21_messages WHERE id=p_message FOR UPDATE;
 SELECT * INTO STRICT t FROM v21_private.taphoa_order_notice_image_uploads WHERE message_id=p_message AND asset_id=p_asset FOR UPDATE;
 SELECT * INTO j FROM v21_private.taphoa_uploaded_notice_leases WHERE message_id=p_message FOR UPDATE;
 IF NOT FOUND OR NOT j.render_owned OR NOT j.consumed OR j.attached_at IS NOT NULL OR j.render_sha256 IS NULL
  OR j.lease_token IS DISTINCT FROM p_token OR j.asset_id IS DISTINCT FROM p_asset OR j.lease_until<=clock_timestamp() THEN RAISE EXCEPTION 'stale_lease' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.taphoa_orders WHERE id=t.order_id FOR SHARE;
 SELECT * INTO c FROM v21_private.taphoa_uploaded_notice_candidates(p_message) WHERE asset_id=p_asset AND size_bytes=j.render_bytes;
 IF NOT FOUND OR (j.object_version<>'render-pending' AND j.object_version<>c.object_version) THEN RAISE EXCEPTION 'storage_or_revision_changed'; END IF;
 UPDATE v21_private.taphoa_uploaded_notice_leases SET object_version=c.object_version WHERE message_id=p_message;
 RETURN to_jsonb(c)||jsonb_build_object('render_sha256',j.render_sha256);
END $$;
REVOKE ALL ON FUNCTION public.taphoa_uploaded_notice_render_prepare(uuid,uuid,uuid,text,bigint),public.taphoa_uploaded_notice_render_seal(uuid,uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.taphoa_uploaded_notice_render_prepare(uuid,uuid,uuid,text,bigint),public.taphoa_uploaded_notice_render_seal(uuid,uuid,uuid) TO service_role;


-- One-shot synthetic renderer preflight. No business snapshot, Storage write,
-- message or attachment. Only the DB operator can arm it, and only the service
-- role can consume/record it. No arbitrary input from the public wake endpoint.
CREATE FUNCTION public.taphoa_uploaded_notice_render_probe_take()
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $probe$
BEGIN
 IF current_setting('role',true) IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'service_only' USING ERRCODE='42501';END IF;
 UPDATE v21_private.taphoa_uploaded_notice_render_control SET probe_claimed_at=clock_timestamp(),probe_requested_until=NULL,probe_result=NULL
 WHERE singleton AND probe_requested_until>clock_timestamp();
 RETURN FOUND;
END $probe$;
CREATE FUNCTION public.taphoa_uploaded_notice_render_probe_finish(p_ok boolean,p_bytes bigint,p_width integer,p_height integer,p_elapsed_ms integer)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $probe$
BEGIN
 IF current_setting('role',true) IS DISTINCT FROM 'service_role' THEN RAISE EXCEPTION 'service_only' USING ERRCODE='42501';END IF;
 IF p_ok IS NULL OR p_elapsed_ms IS NULL OR p_elapsed_ms NOT BETWEEN 0 AND 120000
 OR (p_ok AND (p_bytes IS NULL OR p_bytes NOT BETWEEN 24 AND 15728640 OR p_width IS DISTINCT FROM 528 OR p_height IS NULL OR p_height NOT BETWEEN 1 AND 19500)) THEN RAISE EXCEPTION 'probe_invalid';END IF;
 UPDATE v21_private.taphoa_uploaded_notice_render_control SET probe_result=jsonb_build_object('ok',p_ok,'bytes',p_bytes,'width',p_width,'height',p_height,'elapsed_ms',p_elapsed_ms,'finished_at',clock_timestamp())
 WHERE singleton AND probe_claimed_at>clock_timestamp()-interval '3 minutes' AND probe_result IS NULL;
 RETURN FOUND;
END $probe$;
REVOKE ALL ON FUNCTION public.taphoa_uploaded_notice_render_probe_take(),public.taphoa_uploaded_notice_render_probe_finish(boolean,bigint,integer,integer,integer) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.taphoa_uploaded_notice_render_probe_take(),public.taphoa_uploaded_notice_render_probe_finish(boolean,bigint,integer,integer,integer) TO service_role;

-- Keep the existing fixed wake and original finish unchanged. No extra scheduler.
CREATE OR REPLACE FUNCTION v21_private.taphoa_uploaded_notice_arm(p_idle_probe boolean DEFAULT false)
RETURNS boolean LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
BEGIN
 IF NOT pg_try_advisory_xact_lock(5181202) THEN RETURN false; END IF;
 IF NOT p_idle_probe AND NOT EXISTS(
  SELECT 1 FROM v21_private.taphoa_uploaded_notice_candidates(NULL) c
  LEFT JOIN v21_private.taphoa_uploaded_notice_leases j USING(message_id)
  WHERE j.message_id IS NULL OR (j.attached_at IS NULL AND j.lease_until<=clock_timestamp() AND j.attempts<8)
 ) AND NOT EXISTS(
  SELECT 1 FROM v21_private.taphoa_render_notice_candidates(NULL) c LEFT JOIN v21_private.taphoa_uploaded_notice_leases j USING(message_id)
  WHERE j.message_id IS NULL OR (j.attached_at IS NULL AND j.lease_until<=clock_timestamp() AND j.attempts<8)
 ) AND NOT EXISTS(SELECT 1 FROM v21_private.taphoa_uploaded_notice_render_control WHERE singleton AND probe_requested_until>clock_timestamp()) THEN RETURN false; END IF;
 INSERT INTO v21_private.taphoa_uploaded_notice_wake AS w(singleton,armed_until)
 VALUES(true,clock_timestamp()+interval '50 seconds')
 ON CONFLICT(singleton) DO UPDATE SET armed_until=excluded.armed_until
 WHERE w.armed_until<=clock_timestamp()
 AND (w.last_taken_at IS NULL OR w.last_taken_at<=clock_timestamp()-interval '50 seconds');
 RETURN FOUND;
END $$;
COMMIT;
