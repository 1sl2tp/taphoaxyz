-- Run after existing recovery.test.sql in a disposable separate DB.
CREATE ROLE service_role;
ALTER TABLE storage.objects ADD COLUMN version text;
\ir uploaded-worker-candidate.sql
SET fixture.optin='yes';
INSERT INTO public.taphoa_orders VALUES('00000000-0000-4000-8000-000000000095','delivered','00000000-0000-4000-8000-000000000003','DG',95,now()-interval '3 minutes');
INSERT INTO public.taphoa_command_log SELECT '00000000-0000-4000-8000-000000000096','save_order',jsonb_build_object('ok',true,'order',jsonb_build_object('id',id,'customer_id',customer_account_id,'status','delivered','displayCode','DG95')),updated_at FROM public.taphoa_orders WHERE display_no=95;
INSERT INTO public.v21_messages SELECT '00000000-0000-4000-8000-000000000097','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000004','','taphoa:'||command_id||':order',created_at,NULL FROM public.taphoa_command_log WHERE command_id='00000000-0000-4000-8000-000000000096';
INSERT INTO v21_private.taphoa_order_notice_image_uploads SELECT id,'00000000-0000-4000-8000-000000000095',sender_account_id,conversation_id,'00000000-0000-4000-8000-000000000098',sender_account_id||'/'||conversation_id||'/00000000-0000-4000-8000-000000000098',created_at,NULL FROM public.v21_messages WHERE id='00000000-0000-4000-8000-000000000097';
INSERT INTO storage.objects(bucket_id,name,metadata,owner_id,version) SELECT 'v21-media',storage_key,'{"size":100,"mimetype":"image/png"}','00000000-0000-4000-8000-000000000002','v1' FROM v21_private.taphoa_order_notice_image_uploads WHERE message_id='00000000-0000-4000-8000-000000000097';
DO $$ BEGIN
 IF has_function_privilege('authenticated','public.taphoa_uploaded_notice_claim(uuid)','execute') OR has_function_privilege('anon','public.taphoa_uploaded_notice_finish(uuid,uuid,uuid,text,bigint,integer,integer)','execute') THEN RAISE EXCEPTION 'ACL';END IF;
 IF has_function_privilege('authenticated','public.taphoa_uploaded_notice_take_wake()','execute') OR has_function_privilege('anon','public.taphoa_uploaded_notice_take_wake()','execute') OR has_function_privilege('service_role','v21_private.taphoa_uploaded_notice_arm(boolean)','execute') OR has_table_privilege('service_role','v21_private.taphoa_uploaded_notice_wake','UPDATE') THEN RAISE EXCEPTION 'wake ACL';END IF;
 IF NOT v21_private.taphoa_uploaded_notice_arm(false) THEN RAISE EXCEPTION 'arm failed';END IF;
 IF v21_private.taphoa_uploaded_notice_arm(false) THEN RAISE EXCEPTION 'duplicate arm';END IF;
END $$;
SET ROLE service_role;
DO $$ DECLARE tokens jsonb; BEGIN
 tokens:=public.taphoa_uploaded_notice_take_wake();
 IF jsonb_array_length(tokens)<>1 THEN RAISE EXCEPTION 'wake claim';END IF;
 PERFORM set_config('fixture.token',tokens->>0,false);
 IF jsonb_array_length(public.taphoa_uploaded_notice_take_wake())<>0 THEN RAISE EXCEPTION 'wake replay';END IF;
END $$;
DO $$ DECLARE token uuid:=current_setting('fixture.token')::uuid;mid uuid:='00000000-0000-4000-8000-000000000097';aid uuid:='00000000-0000-4000-8000-000000000098';r jsonb;
BEGIN
 r:=public.taphoa_uploaded_notice_claim(token);
 IF r->>'message_id' IS DISTINCT FROM mid::text OR public.taphoa_uploaded_notice_claim(token) IS NOT NULL THEN RAISE EXCEPTION 'one time claim';END IF;
 BEGIN PERFORM public.taphoa_uploaded_notice_finish(token,mid,aid,'wrong',100,528,450);RAISE EXCEPTION 'wrong version accepted';EXCEPTION WHEN insufficient_privilege THEN NULL;END;
 PERFORM set_config('fixture.optin','no',true);
 BEGIN PERFORM public.taphoa_uploaded_notice_finish(token,mid,aid,'v1',100,528,450);RAISE EXCEPTION 'optout accepted';EXCEPTION WHEN raise_exception THEN IF sqlerrm<>'notice_changed' THEN RAISE;END IF;END;
 PERFORM set_config('fixture.optin','yes',true);
 IF public.taphoa_uploaded_notice_finish(token,mid,aid,'v1',100,528,450)->>'stage' IS DISTINCT FROM 'attached' THEN RAISE EXCEPTION 'attach failed';END IF;
 IF public.taphoa_uploaded_notice_finish(token,mid,aid,'v1',100,528,450)->>'stage' IS DISTINCT FROM 'attached' THEN RAISE EXCEPTION 'replay failed';END IF;
END $$;
RESET ROLE;
DO $$ BEGIN IF (SELECT count(*) FROM public.v21_media_assets WHERE message_id='00000000-0000-4000-8000-000000000097')<>1 OR jsonb_array_length(v21_private.taphoa_uploaded_notice_issue())<>0 THEN RAISE EXCEPTION 'duplicate';END IF;
 RAISE NOTICE 'DG518 unattended existing-upload service ACL, claim, version, optout, attach and replay PASS';
END $$;

DO $$ BEGIN IF v21_private.taphoa_uploaded_notice_arm(false) THEN RAISE EXCEPTION 'idle wake';END IF; RAISE NOTICE 'DG518 fixed wake gate: service-only, one-shot, no idle dispatch PASS';END $$;
