-- Run after revision-cutover.test.sql, disposable fixture only.
alter table v21_private.taphoa_order_edit_quiet_queue add column sender_account_id uuid;
\ir quiet-revision-stage-candidate.sql
begin;
do $$
declare
 actor uuid:='00000000-0000-4000-8000-000000000001';
 uid uuid:='00000000-0000-4000-8000-000000000002';
 customer uuid:='00000000-0000-4000-8000-000000000003';
 oid uuid:=gen_random_uuid();c1 uuid:=gen_random_uuid();c2 uuid:=gen_random_uuid();
 ts timestamptz:=now()-interval '2 minutes';day date:='2026-11-30';
 p jsonb;p2 jsonb;ack jsonb;snap jsonb;before_msgs bigint;before_media bigint;
begin
 perform set_config('fixture.uid',uid::text,true);
 perform set_config('fixture.actor',actor::text,true);
 perform set_config('fixture.optin','yes',true);
 select count(*) into before_msgs from public.v21_messages;
 select count(*) into before_media from public.v21_media_assets;
 insert into public.taphoa_orders values(oid,'delivered',customer,'DG',102,ts);
 snap:=jsonb_build_object('id',oid,'customer_id',customer,'status','done','items',jsonb_build_array(jsonb_build_object('qty',1)));
 insert into public.taphoa_command_log values(c1,'save_order',jsonb_build_object('ok',true,'order',snap),ts);
 insert into v21_private.taphoa_order_edit_quiet_queue(order_id,dispatch_date_vn,status,client_id,updated_at,customer_account_id,send_after,sender_account_id)
 values(oid,day,'pending','taphoa:'||c1||':order-edit',ts,customer,now()+interval '1 hour',actor);
 p:=v21_private.taphoa_quiet_revision_ticket(oid,day,c1);
 if p->>'ok' is distinct from 'true' or p->>'asset_id' is null then raise exception 'quiet ticket 1 %',p;end if;
 ts:=now()-interval '1 minute';snap:=jsonb_set(snap,'{items,0,qty}','2');
 update public.taphoa_orders set updated_at=ts where id=oid;
 insert into public.taphoa_command_log values(c2,'save_order',jsonb_build_object('ok',true,'order',snap),ts);
 update v21_private.taphoa_order_edit_quiet_queue set client_id='taphoa:'||c2||':order-edit',updated_at=ts where order_id=oid;
 p2:=v21_private.taphoa_quiet_revision_ticket(oid,day,c2);
 if p2->>'ok' is distinct from 'true' or p2->>'asset_id' is null or p2->>'asset_id'=p->>'asset_id' then raise exception 'asset must rotate';end if;
 insert into storage.objects(bucket_id,name,metadata,owner_id) values('v21-media',p->>'storage_key',jsonb_build_object('size',100,'mimetype','image/png'),uid::text);
 begin perform v21_private.taphoa_quiet_revision_ready(oid,day,c1,p->>'revision',(p->>'asset_id')::uuid,100,528,450);
 raise exception 'stale ACK accepted';exception when insufficient_privilege then null;end;
 begin perform v21_private.taphoa_quiet_revision_ready(oid,day,c2,p2->>'revision',(p->>'asset_id')::uuid,100,528,450);
 raise exception 'foreign asset accepted';exception when insufficient_privilege then null;end;
 if exists(select 1 from v21_private.taphoa_quiet_revision_stage where order_id=oid and ready_at is not null) then raise exception 'stale ready';end if;
 insert into storage.objects(bucket_id,name,metadata,owner_id) values('v21-media',p2->>'storage_key',jsonb_build_object('size',100,'mimetype','image/png'),uid::text);
 ack:=v21_private.taphoa_quiet_revision_ready(oid,day,c2,p2->>'revision',(p2->>'asset_id')::uuid,100,528,450);
 if ack->>'ok' is distinct from 'true' or ack->>'deferred' is distinct from 'true' or ack ? 'message_id' then raise exception 'not staged ACK';end if;
 ack:=v21_private.taphoa_quiet_revision_ready(oid,day,c2,p2->>'revision',(p2->>'asset_id')::uuid,100,528,450);
 if ack->>'ok' is distinct from 'true' then raise exception 'retry';end if;
 if (select count(*) from public.v21_messages)<>before_msgs or (select count(*) from public.v21_media_assets)<>before_media then raise exception 'early send';end if;
 perform set_config('fixture.optin','no',true);
 begin perform v21_private.taphoa_quiet_revision_ready(oid,day,c2,p2->>'revision',(p2->>'asset_id')::uuid,100,528,450);
 raise exception 'optout accepted';exception when insufficient_privilege then null;end;
 raise notice 'E6d quiet stage: rotate asset, reject old/foreign ACK, idempotent stage, optout, zero early Chat rows';
end $$;
rollback;
