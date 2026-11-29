import test from 'node:test';
import assert from 'node:assert/strict';
import {createBusinessService} from '../src/core/business.js';
import {createNoticeCommand,serviceOwnsNotice} from '../src/core/order-notice-command.mjs';
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0');
function fixture(enabled=false,fail=false){
 const calls=[];
 const gateway={async rpc(name,args){calls.push({name,args});if(fail)throw Error('network_unknown');return {ok:true,order:{status:'done'},service_notice_event_id:id(1),service_notice_jobs:1,service_notice_owners:[{message_id:id(2),target:'staff'}]}}};
 const api=createBusinessService({gateway,idFactory:()=>id(1),noticeCommand:createNoticeCommand({gateway,enabled:()=>enabled,selectedTemplate:()=>'navy'})});
 return {api,calls};
}
test('disabled service capability preserves save/deliver/split and finance RPC signatures',async()=>{
 const {api,calls}=fixture();
 await api.saveOrder({status:'delivered',items:[]});await api.deliverOrder(id(3));await api.splitPendingOrder({orderId:id(3),selectedCodes:['P'],expectedItems:[],targetStatus:'delivered'});await api.debtTransaction(id(4),'thu_tien',125);
 assert.deepEqual(calls.map(x=>x.name),['taphoa_save_order','taphoa_deliver_order','taphoa_split_pending_order','taphoa_debt_transaction']);
 assert.ok(calls.every(c=>c.args.p_command_id===id(1)));
 assert.equal(calls[3].args.p_amount,125);
});
test('enabled path routes each order mutation once with original command and explicit template; finance unchanged',async()=>{
 const {api,calls}=fixture(true);const r=await api.saveOrder({status:'delivered',items:[]});await api.deliverOrder(id(3));await api.splitPendingOrder({orderId:id(3),selectedCodes:['P'],expectedItems:[],targetStatus:'delivered'});await api.debtTransaction(id(4),'thu_tien',125);
 assert.deepEqual(calls.map(x=>x.name),['taphoa_notice_order_command','taphoa_notice_order_command','taphoa_notice_order_command','taphoa_debt_transaction']);
 assert.deepEqual(calls.slice(0,3).map(x=>x.args.p_operation),['save_order','deliver_order','split_pending_order']);
 assert.ok(calls.slice(0,3).every(c=>c.args.p_command===id(1)&&c.args.p_template==='navy'));
 assert.equal(r.staff_notice_command_id,id(1));assert.equal(serviceOwnsNotice(r,'staff',id(1)),true);assert.equal(serviceOwnsNotice(r,'customer',id(1)),false);
});
test('ambiguous command ACK never falls back to a second business mutation',async()=>{
 const {api,calls}=fixture(true,true);await assert.rejects(api.saveOrder({status:'delivered'}),/network_unknown/);assert.equal(calls.length,1);assert.equal(calls[0].name,'taphoa_notice_order_command');
});
test('mismatched ownership evidence cannot suppress existing recipients',()=>{
 const r={ok:true,service_notice_event_id:id(1),service_notice_jobs:1,service_notice_owners:[{message_id:id(2),target:'customer'}]};
 assert.equal(serviceOwnsNotice(r,'customer',id(1)),true);assert.equal(serviceOwnsNotice(r,'staff',id(1)),false);assert.equal(serviceOwnsNotice(r,'customer',id(3)),false);assert.equal(serviceOwnsNotice({...r,service_notice_jobs:2},'customer',id(1)),false);
 assert.equal(serviceOwnsNotice({...r,service_notice_owners:[{message_id:'bad',target:'customer'}]},'customer',id(1)),false);
});
