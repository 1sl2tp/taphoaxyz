-- Run after recovery fixtures, before service lease tests; disposable DB only.
\ir revision-ticket-candidate.sql
begin;
do $$
declare
 actor constant uuid:='00000000-0000-4000-8000-000000000001';
 uid constant uuid:='00000000-0000-4000-8000-000000000002';
 customer constant uuid:='00000000-0000-4000-8000-000000000003';
 room constant uuid:='00000000-0000-4000-8000-000000000004';
 staffroom constant uuid:='00000000-0000-4000-8000-000000000014';
 oid uuid:=gen_random_uuid(); cmds uuid[]:=array[gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid()];
 mids uuid[]:=array[gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid()];
 staffmid uuid:=gen_random_uuid(); pendingcmd uuid:=gen_random_uuid(); ts timestamptz; t jsonb; firstt jsonb; tickets jsonb[]:=array[]::jsonb[];
 i integer; count_orders bigint; count_commands bigint; count_msgs bigint;
begin
 perform set_config('fixture.uid',uid::text,true);
 perform set_config('fixture.actor',actor::text,true);
 perform set_config('fixture.optin','yes',true);
 if has_function_privilege('authenticated','v21_private.taphoa_exact_notice_ticket(uuid,uuid,text)','execute')
 or has_function_privilege('anon','v21_private.taphoa_exact_notice_ticket(uuid,uuid,text)','execute')
 then raise exception 'candidate exposed';end if;
 insert into public.taphoa_orders values(oid,'pending',customer,'DT',99,now()-interval '5 minutes');
 -- A pending snapshot does not issue an automatic image ticket.
 insert into public.taphoa_command_log values(pendingcmd,'save_order',
  jsonb_build_object('ok',true,'order',jsonb_build_object('id',oid,'customer_id',customer,'status','pending','items',jsonb_build_array(jsonb_build_object('qty',1)))),now()-interval '5 minutes');
 if v21_private.taphoa_exact_notice_ticket(oid,pendingcmd,'customer')->>'reason' is distinct from 'snapshot_invalid' then raise exception 'pending ticket issued';end if;
 -- Transition to delivered through save_order; then three distinct edits.
 for i in 1..4 loop
  ts:=now()-make_interval(mins=>5-i);
  update public.taphoa_orders set status='delivered',display_prefix='DG',updated_at=ts where id=oid;
  insert into public.taphoa_command_log values(cmds[i],'save_order',jsonb_build_object('ok',true,'order',
   jsonb_build_object('id',oid,'customer_id',customer,'status','done','displayCode','DG99','items',jsonb_build_array(jsonb_build_object('qty',i)))),ts);
  insert into public.v21_messages values(mids[i],actor,room,'','taphoa:'||cmds[i]||case when i=1 then ':deliver' else ':order-edit' end,ts,null);
  if i=1 then firstt:=v21_private.taphoa_exact_notice_ticket(oid,cmds[i],'customer');end if;
 end loop;
 insert into public.v21_messages values(staffmid,actor,staffroom,'','taphoa:'||cmds[4]||':staff-order',ts,null);
 -- A legacy ticket is not proof of its image's revision. Refuse to adopt or overwrite it.
 insert into v21_private.taphoa_order_notice_image_uploads(message_id,order_id,sender_account_id,conversation_id,asset_id,storage_key,created_at)
 values(mids[2],oid,actor,room,gen_random_uuid(),'legacy-unverified',now());
 if v21_private.taphoa_exact_notice_ticket(oid,cmds[2],'customer')->>'reason' is distinct from 'ticket_conflict_or_expired'
 then raise exception 'unproved legacy ticket accepted';end if;
 if (select storage_key from v21_private.taphoa_order_notice_image_uploads where message_id=mids[2]) is distinct from 'legacy-unverified'
 then raise exception 'legacy ticket overwritten';end if;
 -- Fixture cleanup only; production must reconcile rather than delete.
 delete from v21_private.taphoa_order_notice_image_uploads where message_id=mids[2];
 select count(*) into count_orders from public.taphoa_orders;
 select count(*) into count_commands from public.taphoa_command_log;
 select count(*) into count_msgs from public.v21_messages;
 for i in 1..4 loop
  t:=v21_private.taphoa_exact_notice_ticket(oid,cmds[i],'customer');
  if t->>'ok' is distinct from 'true' or t->>'message_id' is distinct from mids[i]::text
  or (t->'order'->'items'->0->>'qty')::int is distinct from i then raise exception 'revision ticket mismatch %',i;end if;
  tickets:=array_append(tickets,t);
 end loop;
 if firstt->>'asset_id' is distinct from tickets[1]->>'asset_id' then raise exception 'first ticket rotated';end if;
 if (select count(distinct x->>'asset_id') from unnest(tickets) x)<>4 then raise exception 'asset alias';end if;
 begin
  perform v21_private.taphoa_exact_notice_attach(oid,cmds[2],'customer',tickets[1]->>'revision',(tickets[1]->>'asset_id')::uuid,100,528,450);
  raise exception 'cross-revision attach accepted';
 exception when insufficient_privilege then null;end;
 -- A wrong size in Storage must roll back media insertion / ACK.
 t:=tickets[4];
 insert into storage.objects(bucket_id,name,metadata,owner_id) values('v21-media',t->>'storage_key',jsonb_build_object('size',99,'mimetype','image/png'),uid::text);
 begin
  perform v21_private.taphoa_exact_notice_attach(oid,cmds[4],'customer',t->>'revision',(t->>'asset_id')::uuid,100,528,450);
  raise exception 'incorrect storage accepted';
 exception when raise_exception then if sqlerrm not in ('missing_storage','exact_chat_ack_unverified') then raise;end if;end;
 if exists(select 1 from public.v21_media_assets where message_id=mids[4]) then raise exception 'invalid media committed';end if;
 delete from storage.objects where bucket_id='v21-media' and name=t->>'storage_key';
 -- Attach newest first, oldest last; each must land on its exact envelope.
 for i in reverse 4..1 loop
  t:=tickets[i];
  insert into storage.objects(bucket_id,name,metadata,owner_id) values('v21-media',t->>'storage_key',jsonb_build_object('size',100,'mimetype','image/png'),uid::text);
  if v21_private.taphoa_exact_notice_attach(oid,cmds[i],'customer',t->>'revision',(t->>'asset_id')::uuid,100,528,450)->>'message_id' is distinct from mids[i]::text then raise exception 'ACK mismatch';end if;
 end loop;
 t:=tickets[1];
 if v21_private.taphoa_exact_notice_attach(oid,cmds[1],'customer',t->>'revision',(t->>'asset_id')::uuid,100,528,450)->>'ok' is distinct from 'true' then raise exception 'retry';end if;
 perform set_config('fixture.optin','no',true);
 if v21_private.taphoa_exact_notice_snapshot(oid,cmds[4],'customer')->>'reason' is distinct from 'recipient_not_allowed' then raise exception 'optout';end if;
 t:=v21_private.taphoa_exact_notice_ticket(oid,cmds[4],'staff');
 if t->>'message_id' is distinct from staffmid::text then raise exception 'staff scope';end if;
 insert into storage.objects(bucket_id,name,metadata,owner_id) values('v21-media',t->>'storage_key',jsonb_build_object('size',100,'mimetype','image/png'),uid::text);
 if v21_private.taphoa_exact_notice_attach(oid,cmds[4],'staff',t->>'revision',(t->>'asset_id')::uuid,100,528,450)->>'ok' is distinct from 'true' then raise exception 'staff ACK';end if;
 if (select count(*) from public.v21_media_assets where message_id=any(mids||array[staffmid]))<>5
 or (select count(*) from public.taphoa_orders)<>count_orders or (select count(*) from public.taphoa_command_log)<>count_commands
 or (select count(*) from public.v21_messages)<>count_msgs then raise exception 'duplicate or business replay';end if;
 perform set_config('fixture.uid','',true);
 begin perform v21_private.taphoa_exact_notice_ticket(oid,cmds[4],'staff');raise exception 'missing auth accepted';exception when insufficient_privilege then null;end;
 raise notice 'E6b EXACT REVISION: conversion + edits 1/2/3, reverse ACK order, cross revision denied, staff independent, idempotency, no replay';
end $$;
rollback;
