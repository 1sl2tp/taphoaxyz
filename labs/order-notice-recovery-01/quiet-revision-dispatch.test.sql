-- E6e disposable fixture: original dispatch envelope is supplied by a stub;
-- no production notify RPC, scheduler, ledger or actual recipient session.
\ir quiet-revision-dispatch-candidate.sql
begin;
do $$
declare actor uuid:='00000000-0000-4000-8000-000000000001';uid uuid:='00000000-0000-4000-8000-000000000002';
 customer uuid:='00000000-0000-4000-8000-000000000003';room uuid:='00000000-0000-4000-8000-000000000004';
 oid uuid:=gen_random_uuid();c1 uuid:=gen_random_uuid();c2 uuid:=gen_random_uuid();mid uuid:=gen_random_uuid();othermid uuid:=gen_random_uuid();
 ts timestamptz:=now()-interval '5 minutes';day date:='2026-11-30';p jsonb;p2 jsonb;ack jsonb;snap jsonb;
begin
 perform set_config('fixture.uid',uid::text,true);
 perform set_config('fixture.actor',actor::text,true);
 perform set_config('fixture.optin','yes',true);
 insert into public.taphoa_orders values(oid,'delivered',customer,'DG',103,ts);
 snap:=jsonb_build_object('id',oid,'customer_id',customer,'status','done','items',jsonb_build_array(jsonb_build_object('qty',1)));
 insert into public.taphoa_command_log values(c1,'save_order',jsonb_build_object('ok',true,'order',snap),ts);
 insert into v21_private.taphoa_order_edit_quiet_queue(order_id,dispatch_date_vn,status,client_id,updated_at,customer_account_id,send_after,sender_account_id)
 values(oid,day,'pending','taphoa:'||c1||':order-edit',ts,customer,now()+interval '1 hour',actor);
 p:=v21_private.taphoa_quiet_revision_ticket(oid,day,c1);
 insert into storage.objects(bucket_id,name,metadata,owner_id) values('v21-media',p->>'storage_key',jsonb_build_object('size',100,'mimetype','image/png'),uid::text);
 perform v21_private.taphoa_quiet_revision_ready(oid,day,c1,p->>'revision',(p->>'asset_id')::uuid,100,528,450);
 begin perform v21_private.taphoa_quiet_dispatch_attach(oid,day,c1,mid);raise exception 'early accepted';
 exception when raise_exception then if sqlerrm<>'quiet_dispatch_not_due' then raise;end if;end;
 ts:=now()-interval '2 minutes';snap:=jsonb_set(snap,'{items,0,qty}','2');
 update public.taphoa_orders set updated_at=ts where id=oid;
 insert into public.taphoa_command_log values(c2,'save_order',jsonb_build_object('ok',true,'order',snap),ts);
 update v21_private.taphoa_order_edit_quiet_queue set client_id='taphoa:'||c2||':order-edit',updated_at=ts,send_after=now()-interval '1 minute' where order_id=oid;
 begin perform v21_private.taphoa_quiet_dispatch_attach(oid,day,c1,mid);raise exception 'stale accepted';
 exception when insufficient_privilege then null;end;
 begin perform v21_private.taphoa_quiet_dispatch_attach(oid,day,c2,mid);raise exception 'wrong stage accepted';
 exception when raise_exception then if sqlerrm<>'quiet_dispatch_stage_unverified' then raise;end if;end;
 p2:=v21_private.taphoa_quiet_revision_ticket(oid,day,c2);
 insert into storage.objects(bucket_id,name,metadata,owner_id) values('v21-media',p2->>'storage_key',jsonb_build_object('size',100,'mimetype','image/png'),uid::text);
 perform v21_private.taphoa_quiet_revision_ready(oid,day,c2,p2->>'revision',(p2->>'asset_id')::uuid,100,528,450);
 insert into public.v21_messages values(mid,actor,room,'fixture','taphoa:'||c2||':order-edit',now(),null),(othermid,actor,room,'fixture','taphoa:'||c1||':order-edit',now(),null);
 begin perform v21_private.taphoa_quiet_dispatch_attach(oid,day,c2,othermid);raise exception 'wrong message accepted';
 exception when insufficient_privilege then null;end;
 update storage.objects set metadata=jsonb_build_object('size',99,'mimetype','image/png') where name=p2->>'storage_key';
 begin perform v21_private.taphoa_quiet_dispatch_attach(oid,day,c2,mid);raise exception 'wrong object accepted';
 exception when raise_exception then if sqlerrm<>'quiet_dispatch_storage_unverified' then raise;end if;end;
 update storage.objects set metadata=jsonb_build_object('size',100,'mimetype','image/png') where name=p2->>'storage_key';
 ack:=v21_private.taphoa_quiet_dispatch_attach(oid,day,c2,mid);
 if ack->>'message_id' is distinct from mid::text or ack->>'asset_id' is distinct from p2->>'asset_id' then raise exception 'wrong ACK';end if;
 perform v21_private.taphoa_quiet_dispatch_attach(oid,day,c2,mid);
 if (select count(*) from public.v21_media_assets where message_id=mid)<>1 or exists(select 1 from public.v21_media_assets where message_id=othermid or id=(p->>'asset_id')::uuid)
 then raise exception 'duplicate or old asset';end if;
 if has_function_privilege('authenticated','v21_private.taphoa_quiet_dispatch_attach(uuid,date,uuid,uuid)','execute') then raise exception 'public writer';end if;
 raise notice 'E6e dispatch: due gate, stale stage rejected, exact message, Storage recheck, idempotent ACK';
end $$;
rollback;
