-- Disposable business stubs only: exact signatures, one ledger sentinel per delivered order.
create table public.fixture_ledger(order_id uuid primary key,amount bigint);
create sequence public.fixture_order_seq start 100;
create function public.fixture_business(p_order jsonb,p_command uuid,p_operation text,p_suffix text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare oid uuid:=gen_random_uuid(); no bigint:=nextval('public.fixture_order_seq'); actor uuid:='00000000-0000-4000-8000-000000000001'; customer uuid:='00000000-0000-4000-8000-000000000003'; s text:=coalesce(p_order->>'status','delivered'); r jsonb;
begin
 insert into public.taphoa_orders values(oid,s,customer,case when s='pending' then 'DT' else 'DG' end,no,now());
 r:=jsonb_build_object('ok',true,'order',jsonb_build_object('id',oid,'customer_id',customer,'status',case when s='pending' then 'pending' else 'done' end,'displayCode',(case when s='pending' then 'DT' else 'DG' end)||no,'items',jsonb_build_array(jsonb_build_object('qty',1))));
 if s='delivered' then
  insert into public.fixture_ledger values(oid,125);
  if coalesce(p_order->>'optout','false')<>'true' then
   insert into public.v21_messages values(gen_random_uuid(),actor,'00000000-0000-4000-8000-000000000004','','taphoa:'||p_command||':'||p_suffix,now(),null);
  end if;
  insert into public.v21_messages values(gen_random_uuid(),case when p_order->>'bad_actor'='true' then customer else actor end,'00000000-0000-4000-8000-000000000014','','taphoa:'||p_command||':staff-order',now(),null);
 end if;
 insert into public.taphoa_command_log values(p_command,p_operation,r,now());
 return r;
end $$;
create function public.taphoa_save_order(jsonb,uuid) returns jsonb language sql as $$select public.fixture_business($1,$2,'save_order',case when $1->>'convert'='true' then 'deliver' else 'order' end)$$;
create function public.taphoa_deliver_order(uuid,uuid) returns jsonb language sql as $$select public.fixture_business('{"status":"delivered"}',$2,'deliver_order','deliver')$$;
create function public.taphoa_split_pending_order(uuid,text[],jsonb,text,uuid) returns jsonb language plpgsql as $$
declare cid uuid:=gen_random_uuid();r jsonb;
begin
 r:=public.fixture_business(jsonb_build_object('status',$4),cid,'save_order','order')||jsonb_build_object('child_command_id',cid);
 insert into public.taphoa_command_log values($5,'split_pending_order',r,now());return r;
end $$;
\ir atomic-command-candidate.sql
set fixture.uid='00000000-0000-4000-8000-000000000002';
set fixture.actor='00000000-0000-4000-8000-000000000001';
set fixture.optin='yes';
set role authenticated;
do $$
declare c uuid:=gen_random_uuid(); r jsonb; args jsonb:='{"order":{"status":"delivered","convert":"true"}}';
begin
 r:=public.taphoa_notice_order_command('save_order',c,'navy',args);
 if r->>'service_notice_jobs'<>'2' or jsonb_array_length(r->'service_notice_owners')<>2 or not (r->'service_notice_owners' @> '[{"target":"customer"},{"target":"staff"}]'::jsonb) then raise exception 'register two %',r;end if;
 if public.taphoa_notice_order_command('save_order',c,'navy',args)<>r then raise exception 'replay ACK';end if;
 begin
 perform public.taphoa_notice_order_command('save_order',c,'print',args);raise exception 'template changed';
 exception when insufficient_privilege then null;end;
 r:=public.taphoa_notice_order_command('save_order',gen_random_uuid(),'print','{"order":{"status":"pending"}}');
 if r->>'service_notice_jobs'<>'0' then raise exception 'pending generated notices';end if;
 r:=public.taphoa_notice_order_command('save_order',gen_random_uuid(),'sage','{"order":{"status":"delivered","optout":"true"}}');
 if r->>'service_notice_jobs'<>'1' or r->'service_notice_owners'->0->>'target'<>'staff' then raise exception 'optout staff independence';end if;
 r:=public.taphoa_notice_order_command('deliver_order',gen_random_uuid(),'minimal',jsonb_build_object('order_id',gen_random_uuid()));
 if r->>'service_notice_jobs'<>'2' then raise exception 'delivery jobs';end if;
 r:=public.taphoa_notice_order_command('split_pending_order',gen_random_uuid(),'print',jsonb_build_object('order_id',gen_random_uuid(),'selected_codes',jsonb_build_array('x'),'expected_items','[]'::jsonb,'target_status','delivered'));
 if r->>'service_notice_jobs'<>'2' or r->>'service_notice_event_id'<>r->>'child_command_id' then raise exception 'split jobs';end if;
 -- Force post-business registration failure: transaction sub-block rolls back ledger, order, command and messages.
 begin
 perform public.taphoa_notice_order_command('save_order',gen_random_uuid(),'navy','{"order":{"status":"delivered","bad_actor":"true"}}');
 raise exception 'bad actor accepted';
 exception when raise_exception then if sqlerrm<>'notice_actor_mismatch' then raise;end if;end;
end $$;
reset role;
do $$
begin
 if (select count(*) from public.fixture_ledger)<>4
 or (select count(*) from public.taphoa_orders where display_no>=100)<>5
 or (select count(*) from v21_private.taphoa_notice_command_receipts)<>5
 or (select count(*) from v21_private.taphoa_notice_service_jobs j join public.taphoa_command_log l on l.command_id=j.command_id where (l.result->'order'->>'displayCode')~'DG1[0-9][0-9]')<>7
 then raise exception 'atomic count mismatch';end if;
 if exists(select 1 from v21_private.taphoa_notice_service_jobs j join public.v21_messages m on m.id=j.message_id where m.client_id like '%:deliver' and v21_private.taphoa_notice_service_snapshot(j.message_id) is null) then raise exception 'conversion snapshot not eligible';end if;
 if has_function_privilege('anon','public.taphoa_notice_order_command(text,uuid,text,jsonb)','execute') or has_function_privilege('service_role','public.taphoa_notice_order_command(text,uuid,text,jsonb)','execute') then raise exception 'business wrapper privilege';end if;
 raise notice 'E3c atomic command fixture PASS: create, pending, convert, deliver, split, optout, replay, rollback; 4 ledger rows, 7 intents';
end $$;
