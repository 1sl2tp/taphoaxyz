-- Disposable PG fixture. Must run after revision-ticket.test.sql.
create table v21_private.taphoa_order_edit_quiet_queue(
 order_id uuid,dispatch_date_vn date,status text,client_id text,updated_at timestamptz,
 customer_account_id uuid,send_after timestamptz,staged_asset_id uuid,primary key(order_id,dispatch_date_vn)
);
\ir revision-cutover-candidate.sql
begin;
do $$
declare
 actor uuid:='00000000-0000-4000-8000-000000000001';
 customer uuid:='00000000-0000-4000-8000-000000000003';
 room uuid:='00000000-0000-4000-8000-000000000004';
 oid uuid:=gen_random_uuid(); mid uuid:=gen_random_uuid(); aid uuid:=gen_random_uuid();
 c1 uuid:=gen_random_uuid(); c2 uuid:=gen_random_uuid();
 ts timestamptz:=now()-interval '2 minutes'; day date:='2026-11-30'; p jsonb; p2 jsonb; snap jsonb;
begin
 perform set_config('fixture.optin','yes',true);
 insert into public.taphoa_orders values(oid,'delivered',customer,'DG',101,ts);
 insert into public.v21_messages values(mid,actor,room,'','taphoa:'||c1||':order-edit',ts,null);
 insert into v21_private.taphoa_order_notice_image_uploads(message_id,order_id,sender_account_id,conversation_id,asset_id,storage_key,created_at)
 values(mid,oid,actor,room,aid,'fixture',ts);
 begin
  perform v21_private.taphoa_legacy_notice_manual_guard(mid,aid);
  raise exception 'automatic legacy allowed';
 exception when insufficient_privilege then null;end;
 update public.v21_messages set client_id='manual:order:'||oid where id=mid;
 perform v21_private.taphoa_legacy_notice_manual_guard(mid,aid);
 begin
  perform v21_private.taphoa_legacy_notice_manual_guard(mid,gen_random_uuid());
  raise exception 'foreign asset accepted';
 exception when insufficient_privilege then null;end;
 snap:=jsonb_build_object('id',oid,'customer_id',customer,'status','done','items',jsonb_build_array(jsonb_build_object('qty',1)));
 insert into public.taphoa_command_log values(c1,'save_order',jsonb_build_object('ok',true,'order',snap),ts);
 insert into v21_private.taphoa_order_edit_quiet_queue values(oid,day,'pending','taphoa:'||c1||':order-edit',ts,customer,now()+interval '1 hour',null);
 p:=v21_private.taphoa_quiet_generation_proof(oid,day,c1);
 if p->>'ok' is distinct from 'true' or p->>'deferred' is distinct from 'true' then raise exception 'quiet generation 1';end if;
 ts:=now()-interval '1 minute';snap:=jsonb_set(snap,'{items,0,qty}','2');
 update public.taphoa_orders set updated_at=ts where id=oid;
 insert into public.taphoa_command_log values(c2,'save_order',jsonb_build_object('ok',true,'order',snap),ts);
 update v21_private.taphoa_order_edit_quiet_queue set client_id='taphoa:'||c2||':order-edit',updated_at=ts,staged_asset_id=null where order_id=oid;
 if v21_private.taphoa_quiet_generation_proof(oid,day,c1)->>'reason' is distinct from 'quiet_generation_changed' then raise exception 'stale quiet accepted';end if;
 p2:=v21_private.taphoa_quiet_generation_proof(oid,day,c2);
 if p2->>'ok' is distinct from 'true' or p2->>'revision'=p->>'revision' or p2->'order'->'items'->0->>'qty' is distinct from '2' then raise exception 'generation 2';end if;
 perform set_config('fixture.optin','no',true);
 if v21_private.taphoa_quiet_generation_proof(oid,day,c2)->>'reason' is distinct from 'quiet_snapshot_unverified' then raise exception 'quiet optout';end if;
 if has_function_privilege('authenticated','v21_private.taphoa_quiet_generation_proof(uuid,date,uuid)','execute') then raise exception 'quiet guard exposed';end if;
 raise notice 'E6c legacy guard + quiet coalescing: stale generation rejected, no early send';
end $$;
rollback;
