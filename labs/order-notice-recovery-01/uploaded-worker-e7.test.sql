-- E7 disposable fixture. Run after uploaded-worker.test.sql; never production.
\ir uploaded-worker-e7-candidate.sql
SET fixture.optin='yes';
INSERT INTO public.taphoa_orders VALUES('00000000-0000-4000-8000-000000000105','delivered','00000000-0000-4000-8000-000000000003','DG',96,now()-interval '21 minutes');
INSERT INTO public.taphoa_command_log
SELECT '00000000-0000-4000-8000-000000000106','save_order',jsonb_build_object('ok',true,'order',jsonb_build_object('id',id,'customer_id',customer_account_id,'status','done','displayCode','DG96','tenKH','Fixture','tongSL',2,'tongTien',200,'items',jsonb_build_array(jsonb_build_object('qty',2,'unit_price',100,'product_name','Fixture item')))),updated_at FROM public.taphoa_orders WHERE display_no=96;
INSERT INTO public.v21_messages
SELECT '00000000-0000-4000-8000-000000000107'::uuid,'00000000-0000-4000-8000-000000000001'::uuid,'00000000-0000-4000-8000-000000000004'::uuid,'','taphoa:'||command_id||':order-edit',created_at,NULL::timestamptz FROM public.taphoa_command_log WHERE command_id='00000000-0000-4000-8000-000000000106'
UNION ALL
SELECT '00000000-0000-4000-8000-000000000108'::uuid,'00000000-0000-4000-8000-000000000001'::uuid,'00000000-0000-4000-8000-000000000014'::uuid,'','taphoa:'||command_id||':staff-order',created_at,NULL::timestamptz FROM public.taphoa_command_log WHERE command_id='00000000-0000-4000-8000-000000000106';
INSERT INTO v21_private.taphoa_order_notice_image_uploads
SELECT id,'00000000-0000-4000-8000-000000000105',sender_account_id,conversation_id,'00000000-0000-4000-8000-000000000109',sender_account_id||'/'||conversation_id||'/00000000-0000-4000-8000-000000000109',now(),NULL
FROM public.v21_messages WHERE id='00000000-0000-4000-8000-000000000107';
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM v21_private.taphoa_render_notice_candidates(NULL)) THEN RAISE EXCEPTION 'E7 gate on by default';END IF;
 IF has_function_privilege('anon','public.taphoa_uploaded_notice_render_prepare(uuid,uuid,uuid,text,bigint)','execute')
 OR has_function_privilege('authenticated','public.taphoa_uploaded_notice_render_seal(uuid,uuid,uuid)','execute')
 OR has_table_privilege('service_role','v21_private.taphoa_uploaded_notice_render_control','UPDATE')
 THEN RAISE EXCEPTION 'E7 ACL';END IF;
END $$;
UPDATE v21_private.taphoa_uploaded_notice_render_control SET enabled=true,command_scope='00000000-0000-4000-8000-000000000999';
DO $scope$ BEGIN IF EXISTS(SELECT 1 FROM v21_private.taphoa_render_notice_candidates(NULL)) THEN RAISE EXCEPTION 'wrong command scope runnable';END IF;END $scope$;
UPDATE v21_private.taphoa_uploaded_notice_render_control SET command_scope='00000000-0000-4000-8000-000000000106';
DO $$ BEGIN
 IF (SELECT count(*) FROM v21_private.taphoa_render_notice_candidates(NULL))<>1
 OR EXISTS(SELECT 1 FROM v21_private.taphoa_render_notice_candidates('00000000-0000-4000-8000-000000000107'))
 THEN RAISE EXCEPTION 'active ticket not respected';END IF;
END $$;
UPDATE v21_private.taphoa_order_notice_image_uploads SET created_at=now()-interval '21 minutes' WHERE message_id='00000000-0000-4000-8000-000000000107';
DO $$ BEGIN
 IF (SELECT count(*) FROM v21_private.taphoa_render_notice_candidates(NULL))<>2 THEN RAISE EXCEPTION 'missing ticket and missing upload both required';END IF;
 UPDATE public.taphoa_orders SET updated_at=updated_at+interval '1 second' WHERE display_no=96;
 IF EXISTS(SELECT 1 FROM v21_private.taphoa_render_notice_candidates(NULL)) THEN RAISE EXCEPTION 'superseded revision runnable';END IF;
 UPDATE public.taphoa_orders SET updated_at=updated_at-interval '1 second' WHERE display_no=96;
 PERFORM set_config('fixture.optin','no',true);
 IF EXISTS(SELECT 1 FROM v21_private.taphoa_render_notice_candidates('00000000-0000-4000-8000-000000000107'))
 OR NOT EXISTS(SELECT 1 FROM v21_private.taphoa_render_notice_candidates('00000000-0000-4000-8000-000000000108')) THEN RAISE EXCEPTION 'recipient isolation';END IF;
 PERFORM set_config('fixture.optin','yes',true);
END $$;
UPDATE v21_private.taphoa_uploaded_notice_wake SET armed_until=now()-interval '1 minute',last_taken_at=now()-interval '1 minute';
DO $$ BEGIN IF NOT v21_private.taphoa_uploaded_notice_arm(false) THEN RAISE EXCEPTION 'missing object wake not armed';END IF;END $$;
SET ROLE service_role;
DO $$ DECLARE tokens jsonb;token text;r jsonb;mid uuid;aid uuid;
BEGIN
 tokens:=public.taphoa_uploaded_notice_take_wake();
 IF jsonb_array_length(tokens)<>2 THEN RAISE EXCEPTION 'E7 two leases expected %',tokens;END IF;
 FOR token IN SELECT jsonb_array_elements_text(tokens) LOOP
  r:=public.taphoa_uploaded_notice_claim(token::uuid);mid:=(r->>'message_id')::uuid;aid:=(r->>'asset_id')::uuid;
  IF r->>'mode' IS DISTINCT FROM 'render_original' OR r->>'template_id' IS DISTINCT FROM 'print'
   OR r->'order'->>'displayCode' IS DISTINCT FROM 'DG96' OR aid IS NULL THEN RAISE EXCEPTION 'claim mismatch';END IF;
  IF mid='00000000-0000-4000-8000-000000000107' THEN
   IF aid='00000000-0000-4000-8000-000000000109' THEN RAISE EXCEPTION 'old asset not fenced';END IF;
   PERFORM set_config('fixture.e7_customer_token',token,false);
   PERFORM set_config('fixture.e7_customer_asset',aid::text,false);
   PERFORM set_config('fixture.optin','no',true);
   BEGIN PERFORM public.taphoa_uploaded_notice_render_prepare(token::uuid,mid,aid,repeat('a',64),100);RAISE EXCEPTION 'revoked prepared';
   EXCEPTION WHEN raise_exception THEN IF sqlerrm<>'notice_changed' THEN RAISE;END IF;END;
   PERFORM set_config('fixture.optin','yes',true);
  ELSE
   IF mid<>'00000000-0000-4000-8000-000000000108' THEN RAISE EXCEPTION 'wrong target';END IF;
   PERFORM set_config('fixture.e7_staff_token',token,false);
   PERFORM set_config('fixture.e7_staff_asset',aid::text,false);
  END IF;
  IF public.taphoa_uploaded_notice_render_prepare(token::uuid,mid,aid,repeat('a',64),100)->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'prepare proof';END IF;
  IF public.taphoa_uploaded_notice_claim(token::uuid) IS NOT NULL THEN RAISE EXCEPTION 'replayed claim';END IF;
 END LOOP;
 IF jsonb_array_length(public.taphoa_uploaded_notice_take_wake())<>0 THEN RAISE EXCEPTION 'replayed wake';END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 BEGIN UPDATE v21_private.taphoa_order_notice_image_uploads SET created_at=now() WHERE message_id='00000000-0000-4000-8000-000000000107';
 RAISE EXCEPTION 'legacy ticket write accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 IF (SELECT count(*) FROM v21_private.taphoa_uploaded_notice_leases WHERE render_owned AND render_sha256=repeat('a',64))<>2 THEN RAISE EXCEPTION 'missing durable proof';END IF;
END $$;
-- Simulated service-owned storage metadata; actual bytes and renderer tested separately.
INSERT INTO storage.objects(bucket_id,name,metadata,owner_id,version)
SELECT 'v21-media',storage_key,'{"size":100,"mimetype":"image/png"}',NULL,'e7-v1'
FROM v21_private.taphoa_order_notice_image_uploads WHERE message_id IN ('00000000-0000-4000-8000-000000000107','00000000-0000-4000-8000-000000000108');
SET ROLE service_role;
DO $$ DECLARE token uuid:=current_setting('fixture.e7_customer_token')::uuid;mid uuid:='00000000-0000-4000-8000-000000000107';aid uuid:=current_setting('fixture.e7_customer_asset')::uuid;r jsonb;
BEGIN
 r:=public.taphoa_uploaded_notice_render_seal(token,mid,aid);
 IF r->>'object_version' IS DISTINCT FROM 'e7-v1' OR r->>'render_sha256' IS DISTINCT FROM repeat('a',64) THEN RAISE EXCEPTION 'seal proof';END IF;
 IF public.taphoa_uploaded_notice_finish(token,mid,aid,'e7-v1',100,528,450)->>'stage' IS DISTINCT FROM 'attached' THEN RAISE EXCEPTION 'customer attach';END IF;
 IF public.taphoa_uploaded_notice_finish(token,mid,aid,'e7-v1',100,528,450)->>'stage' IS DISTINCT FROM 'attached' THEN RAISE EXCEPTION 'ACK replay';END IF;
END $$;
RESET ROLE;
-- Staff worker lost upload ACK before seal; next lease MUST reuse bytes and asset.
UPDATE v21_private.taphoa_uploaded_notice_leases SET lease_until=now()-interval '1 second' WHERE message_id='00000000-0000-4000-8000-000000000108';
UPDATE v21_private.taphoa_uploaded_notice_wake SET armed_until=now()-interval '1 minute',last_taken_at=now()-interval '1 minute';
DO $$ BEGIN IF NOT v21_private.taphoa_uploaded_notice_arm(false) THEN RAISE EXCEPTION 'lost upload not armed';END IF;END $$;
SET ROLE service_role;
DO $$ DECLARE tokens jsonb;token uuid;r jsonb;mid uuid:='00000000-0000-4000-8000-000000000108';aid uuid:=current_setting('fixture.e7_staff_asset')::uuid;
BEGIN
 tokens:=public.taphoa_uploaded_notice_take_wake();
 IF jsonb_array_length(tokens)<>1 THEN RAISE EXCEPTION 'staff retry only';END IF;
 token:=(tokens->>0)::uuid;
 r:=public.taphoa_uploaded_notice_claim(token);
 IF r->>'message_id' IS DISTINCT FROM mid::text OR r->>'asset_id' IS DISTINCT FROM aid::text OR r->>'object_version' IS DISTINCT FROM 'e7-v1'
 OR r->>'render_sha256' IS DISTINCT FROM repeat('a',64) OR r->>'mode'='render_original' THEN RAISE EXCEPTION 'did not reuse committed storage proof';END IF;
 BEGIN PERFORM public.taphoa_uploaded_notice_finish(current_setting('fixture.e7_staff_token')::uuid,mid,aid,'e7-v1',100,528,450);
 RAISE EXCEPTION 'stale token accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 IF public.taphoa_uploaded_notice_finish(token,mid,aid,'e7-v1',100,528,450)->>'stage' IS DISTINCT FROM 'attached' THEN RAISE EXCEPTION 'staff attach';END IF;
END $$;
RESET ROLE;
DO $$ BEGIN
 IF (SELECT count(*) FROM public.v21_media_assets WHERE message_id IN ('00000000-0000-4000-8000-000000000107','00000000-0000-4000-8000-000000000108'))<>2
 OR (SELECT count(*) FROM public.v21_messages WHERE client_id LIKE 'taphoa:00000000-0000-4000-8000-000000000106:%')<>2
 OR (SELECT count(*) FROM public.taphoa_orders WHERE display_no=96)<>1
 OR (SELECT count(*) FROM public.taphoa_command_log WHERE command_id='00000000-0000-4000-8000-000000000106')<>1
 OR (SELECT count(*) FROM v21_private.taphoa_uploaded_notice_leases WHERE render_owned AND attached_at IS NOT NULL)<>2
 OR v21_private.taphoa_uploaded_notice_arm(false)
 THEN RAISE EXCEPTION 'duplicate/replay/idle wake';END IF;
 RAISE NOTICE 'E7 SQL: default off, exact revision, recipient optout, active ticket, exclusive lease, missing ticket, old asset fence, durable proof, lost upload ACK, independent original CHAT attach and replay PASS';
END $$;

-- A one-shot synthetic probe must not arm or render any real order.
UPDATE v21_private.taphoa_uploaded_notice_render_control SET enabled=false,probe_requested_until=now()+interval '1 minute',probe_claimed_at=NULL,probe_result=NULL;
UPDATE v21_private.taphoa_uploaded_notice_wake SET armed_until=now()-interval '1 minute',last_taken_at=now()-interval '1 minute';
DO $probe$ BEGIN
 IF has_function_privilege('anon','public.taphoa_uploaded_notice_render_probe_take()','execute')
 OR has_function_privilege('authenticated','public.taphoa_uploaded_notice_render_probe_finish(boolean,bigint,integer,integer,integer)','execute')
 OR NOT v21_private.taphoa_uploaded_notice_arm(false) THEN RAISE EXCEPTION 'probe wake/ACL';END IF;
END $probe$;
SET ROLE service_role;
DO $probe$ BEGIN
 IF jsonb_array_length(public.taphoa_uploaded_notice_take_wake())<>0 OR NOT public.taphoa_uploaded_notice_render_probe_take()
 OR public.taphoa_uploaded_notice_render_probe_take() THEN RAISE EXCEPTION 'probe replay or business wake';END IF;
 IF NOT public.taphoa_uploaded_notice_render_probe_finish(true,100,528,450,20)
 OR public.taphoa_uploaded_notice_render_probe_finish(true,100,528,450,20) THEN RAISE EXCEPTION 'probe ACK replay';END IF;
END $probe$;
RESET ROLE;
DO $probe$ BEGIN
 IF (SELECT probe_result->>'ok' FROM v21_private.taphoa_uploaded_notice_render_control WHERE singleton) IS DISTINCT FROM 'true'
 OR v21_private.taphoa_uploaded_notice_arm(false) THEN RAISE EXCEPTION 'probe result or idle wake';END IF;
 RAISE NOTICE 'E7b synthetic preflight service ACL, one-shot wake, ACK and no business work PASS';
END $probe$;
