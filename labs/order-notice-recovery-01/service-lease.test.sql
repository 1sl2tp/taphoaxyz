-- Only after recovery.test.sql and recovery.concurrent.test.sh in disposable DB.
create role service_role;
\ir service-lease-candidate.sql
-- Seed two original messages and register template in the SAME transaction.
begin;
insert into public.taphoa_orders values('00000000-0000-4000-8000-000000000035','delivered','00000000-0000-4000-8000-000000000003','DG',3,now());
insert into public.taphoa_command_log
select '00000000-0000-4000-8000-000000000036','save_order',jsonb_build_object('ok',true,'order',jsonb_build_object('id',id,'customer_id',customer_account_id,'status','done','displayCode','DG3','items',jsonb_build_array(jsonb_build_object('qty',1)))),updated_at from public.taphoa_orders where display_no=3;
insert into public.v21_messages
select '00000000-0000-4000-8000-000000000037'::uuid,'00000000-0000-4000-8000-000000000001'::uuid,'00000000-0000-4000-8000-000000000004'::uuid,'','taphoa:'||command_id||':order',created_at,null::timestamptz from public.taphoa_command_log where command_id='00000000-0000-4000-8000-000000000036'
union all
select '00000000-0000-4000-8000-000000000038'::uuid,'00000000-0000-4000-8000-000000000001'::uuid,'00000000-0000-4000-8000-000000000014'::uuid,'','taphoa:'||command_id||':staff-order',created_at,null::timestamptz from public.taphoa_command_log where command_id='00000000-0000-4000-8000-000000000036';
do $$
begin
 if v21_private.taphoa_notice_service_register('00000000-0000-4000-8000-000000000036','sage')<>2 then raise exception 'two intent rows required';end if;
 if v21_private.taphoa_notice_service_register('00000000-0000-4000-8000-000000000036','sage')<>0 then raise exception 'duplicate register';end if;
 begin
  perform v21_private.taphoa_notice_service_register('00000000-0000-4000-8000-000000000036','print');
  raise exception 'template changed';
 exception when raise_exception then if sqlerrm<>'immutable_template' then raise;end if;end;
end $$;
commit;
do $$
begin
 if has_function_privilege('authenticated','public.taphoa_notice_service_claim(uuid)','execute')
 or has_function_privilege('anon','public.taphoa_notice_service_list(integer)','execute')
 or has_function_privilege('authenticated','public.taphoa_notice_service_attach(uuid,uuid,uuid,bigint,integer,integer)','execute')
 or has_function_privilege('service_role','v21_private.taphoa_notice_service_register(uuid,text)','execute')
 or has_table_privilege('service_role','v21_private.taphoa_notice_service_jobs','UPDATE')
 then raise exception 'unexpected grants';end if;
 begin
  perform v21_private.taphoa_notice_service_register('00000000-0000-4000-8000-000000000006','print');
  raise exception 'historical registered';
 exception when raise_exception then if sqlerrm<>'not_current_command' then raise;end if;end;
end $$;
-- Even a legacy privileged writer must not acquire registered service tickets.
do $$
begin
 begin
 insert into v21_private.taphoa_order_notice_image_uploads(message_id,order_id,sender_account_id,conversation_id,asset_id,storage_key,created_at)
 values('00000000-0000-4000-8000-000000000037','00000000-0000-4000-8000-000000000035','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000004',gen_random_uuid(),'blocked',now());
 raise exception 'browser acquired ticket';
 exception when insufficient_privilege then null;end;
end $$;
-- Actual SET ROLE; no emulated user JWT for service.
set fixture.optin='yes';
set role service_role;
do $$
declare r jsonb;
begin
 if jsonb_array_length(public.taphoa_notice_service_list(5))<>2 then raise exception 'service list';end if;
 r:=public.taphoa_notice_service_claim('00000000-0000-4000-8000-000000000037');
 if r->>'mode'<>'render_original' or r->>'template_id'<>'sage' or r->>'lease_token' is null then raise exception 'service claim %',r;end if;
 if public.taphoa_notice_service_claim('00000000-0000-4000-8000-000000000037')->>'reason'<>'active_or_complete' then raise exception 'duplicate claim';end if;
end $$;
reset role;
-- Service object has no user owner. Wrong-owner object must not attach.
insert into storage.objects(bucket_id,name,metadata,owner_id)
select 'v21-media',storage_key,jsonb_build_object('size',100,'mimetype','image/png'),'00000000-0000-4000-8000-000000000002' from v21_private.taphoa_order_notice_image_uploads where message_id='00000000-0000-4000-8000-000000000037';
-- Pass only exact proof to the service role, not broad table access.
select t.asset_id as a,j.lease_token as lease from v21_private.taphoa_notice_service_jobs j join v21_private.taphoa_order_notice_image_uploads t using(message_id) where j.message_id='00000000-0000-4000-8000-000000000037' \gset
select set_config('fixture.asset',:'a',false),set_config('fixture.lease',:'lease',false);
set role service_role;
do $$
begin
 begin
 perform public.taphoa_notice_service_attach('00000000-0000-4000-8000-000000000037',current_setting('fixture.asset')::uuid,current_setting('fixture.lease')::uuid,100,528,450);
 raise exception 'wrong owner accepted';
 exception when raise_exception then if sqlerrm<>'storage_unverified' then raise;end if;end;
end $$;
reset role;
update storage.objects set owner_id=null where name=(select storage_key from v21_private.taphoa_order_notice_image_uploads where message_id='00000000-0000-4000-8000-000000000037');
update v21_private.taphoa_notice_service_jobs set lease_until=clock_timestamp()-interval '1 second' where message_id='00000000-0000-4000-8000-000000000037';
set role service_role;
do $$
declare r jsonb; mid uuid:='00000000-0000-4000-8000-000000000037';a uuid:=current_setting('fixture.asset')::uuid;old uuid:=current_setting('fixture.lease')::uuid;fresh uuid;
begin
 r:=public.taphoa_notice_service_claim(mid);fresh:=(r->>'lease_token')::uuid;
 if r->>'mode'<>'reuse_upload' or r->>'asset_id'<>a::text or fresh=old then raise exception 'reuse lease %',r;end if;
 begin
 perform public.taphoa_notice_service_attach(mid,a,old,100,528,450);raise exception 'stale accepted';
 exception when insufficient_privilege then null;end;
 perform set_config('fixture.optin','no',true);
 begin
 perform public.taphoa_notice_service_attach(mid,a,fresh,100,528,450);raise exception 'optout accepted';
 exception when raise_exception then if sqlerrm<>'snapshot_or_recipient_changed' then raise;end if;end;
 perform set_config('fixture.optin','yes',true);
 r:=public.taphoa_notice_service_attach(mid,a,fresh,100,528,450);
 if r->>'stage'<>'attached' or r->>'lease_token'<>fresh::text then raise exception 'ACK %',r;end if;
 if public.taphoa_notice_service_attach(mid,a,fresh,100,528,450)->>'ok'<>'true' then raise exception 'ACK retry';end if;
 if jsonb_array_length(public.taphoa_notice_service_list(5))<>1 then raise exception 'recipient isolation';end if;
end $$;
reset role;
do $$
begin
 if (select count(*) from public.v21_media_assets where message_id='00000000-0000-4000-8000-000000000037')<>1
 or (select count(*) from public.v21_messages where client_id like 'taphoa:00000000-0000-4000-8000-000000000036:%')<>2
 or (select count(*) from public.taphoa_orders where display_no=3)<>1
 or (select count(*) from public.taphoa_command_log where command_id='00000000-0000-4000-8000-000000000036')<>1
 then raise exception 'business replay or duplicate media';end if;
 raise notice 'E3b service-only grants, immutable template, browser guard, stale lease, storage proof, opt-out, idempotent ACK, independent recipient PASS';
end $$;

-- No forwarding tables exist in this fixture. CHAT commits independently.
set role service_role;
do $$ declare r jsonb;
begin
 r:=public.taphoa_notice_service_status('00000000-0000-4000-8000-000000000037');
 if r->>'chat_ack'<>'committed' or r->>'target'<>'customer' or r->>'asset_id' is null then raise exception 'customer CHAT ACK %',r;end if;
 r:=public.taphoa_notice_service_status('00000000-0000-4000-8000-000000000038');
 if r->>'target'<>'staff' or r->>'chat_ack'<>'pending_or_review' then raise exception 'independent staff status %',r;end if;
end $$;
reset role;
-- Missing object, revoked recipient and wrong dimensions cannot report success.
begin;
update storage.objects set archived_at=now() where name=(select storage_key from v21_private.taphoa_order_notice_image_uploads where message_id='00000000-0000-4000-8000-000000000037');
set local role service_role;
do $$ begin
 if public.taphoa_notice_service_status('00000000-0000-4000-8000-000000000037')->>'chat_ack'<>'pending_or_review' then raise exception 'missing storage false ACK';end if;
end $$;
rollback;
begin;
update public.v21_media_assets set width_px=0 where message_id='00000000-0000-4000-8000-000000000037';
set local role service_role;
do $$ begin
 if public.taphoa_notice_service_status('00000000-0000-4000-8000-000000000037')->>'chat_ack'<>'pending_or_review' then raise exception 'invalid media false ACK';end if;
end $$;
rollback;
set role service_role;
do $$ begin
 perform set_config('fixture.optin','no',true);
 if public.taphoa_notice_service_status('00000000-0000-4000-8000-000000000037')->>'chat_ack'<>'pending_or_review' then raise exception 'revoked recipient false ACK';end if;
end $$;
reset role;
do $$ begin
 if to_regclass('public.zalo_message_links') is not null then raise exception 'unexpected external forwarding dependency';end if;
 raise notice 'E3d CHAT-only ACK PASS: exact media and Storage, independent recipients, missing object, invalid dimensions, opt-out; no forwarding tables';
end $$;

-- E4: every intent is visible to reconciliation, even if no longer runnable.
set role service_role;
do $$ declare r jsonb;
begin
 r:=public.taphoa_notice_service_reconcile(20);
 if r->'counts'->>'committed'<>'1' or r->'counts'->>'pending'<>'1' then raise exception 'reconcile independent targets %',r;end if;
end $$;
reset role;
begin;
update v21_private.taphoa_notice_service_jobs set attempts=8,lease_token=gen_random_uuid(),lease_until=clock_timestamp()-interval '1 second' where message_id='00000000-0000-4000-8000-000000000038';
set local role service_role;
do $$ declare r jsonb;
begin
 r:=public.taphoa_notice_service_reconcile(20);
 if r->'counts'->>'retry_exhausted'<>'1' or jsonb_array_length(r->'review')<>1 or jsonb_array_length(public.taphoa_notice_service_list(5))<>0 then raise exception 'exhausted job silently lost %',r;end if;
end $$;
rollback;
begin;
update storage.objects set archived_at=now() where name=(select storage_key from v21_private.taphoa_order_notice_image_uploads where message_id='00000000-0000-4000-8000-000000000037');
set local role service_role;
do $$ declare r jsonb;
begin
 r:=public.taphoa_notice_service_reconcile(20);
 if r->'counts'->>'attachment_review'<>'1' or jsonb_array_length(r->'review')<>1 then raise exception 'lost committed object invisible %',r;end if;
end $$;
rollback;
do $$ begin
 if has_function_privilege('authenticated','public.taphoa_notice_service_reconcile(integer)','execute') or has_function_privilege('anon','public.taphoa_notice_service_reconcile(integer)','execute') then raise exception 'reconciliation grants';end if;
 raise notice 'E4 reconciliation PASS: independent ACK, exhausted attempts, vanished object, no browser grants';
end $$;
