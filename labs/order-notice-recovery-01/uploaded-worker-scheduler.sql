-- Production scheduler template. Apply only after exact-head CI, deploy and ACL review.
-- The anon JWT is public gateway authentication, not a lease or privileged key.
-- Inject from existing publishable-key inventory; never service_role.
CREATE FUNCTION v21_private.taphoa_uploaded_notice_tick()
RETURNS bigint LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $$
BEGIN
 IF NOT v21_private.taphoa_uploaded_notice_arm(false) THEN RETURN NULL; END IF;
 RETURN net.http_post(url:='https://vtqhbhrkdxirqeqkgylo.supabase.co/functions/v1/taphoa-uploaded-notice-recovery',
 headers:=jsonb_build_object('Content-Type','application/json','Authorization','Bearer '||'__PUBLIC_ANON_JWT__'),
 body:='{"wake":true}'::jsonb,timeout_milliseconds:=120000);
END $$;
REVOKE ALL ON FUNCTION v21_private.taphoa_uploaded_notice_tick() FROM PUBLIC,anon,authenticated,service_role;
-- Activate with cron.schedule('taphoa-uploaded-notice-recovery-1m','* * * * *','SELECT v21_private.taphoa_uploaded_notice_tick()');
-- Rollback: cron.unschedule('taphoa-uploaded-notice-recovery-1m'); revoke execute of service RPCs and disable Edge host.
