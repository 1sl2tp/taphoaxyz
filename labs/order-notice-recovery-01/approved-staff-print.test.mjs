import test from 'node:test';
import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {createCanonicalPngRenderer} from './server-portrait-renderer.mjs';
import {orderNoticePortraitOptions} from '../../src/core/order-notice-portrait-options.mjs';
import {recoverApprovedStaffPrint} from '../../src/core/approved-staff-print.mjs';
import {createRecoveryWorker} from '../../src/core/delivery-recovery.mjs';
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0');
const targets=[{orderId:id(1),messageId:id(11),orderCode:'DG361'},{orderId:id(2),messageId:id(12),orderCode:'DG466'}];
test('E6f explicit two staff targets: real print PNG, scoped original ACK, no other sends',async()=>{
 const browser=await chromium.launch({headless:true});
 try{
  const render=createCanonicalPngRenderer({browser}),uploaded=new Map(),calls=[];
  let allowed=true,wrong=false;
  const client={storage:{from(name){assert.equal(name,'v21-media');return {async upload(key,blob,opts){assert.equal(opts.upsert,false);assert.equal(blob.type,'image/png');uploaded.set(key,blob);return {error:null}}}}},async rpc(name,args){
   calls.push(name);
   if(name==='taphoa_order_notice_recover_list'){const t=targets.find(t=>t.orderId===args.p_order_id);return {data:[{message_id:t.messageId,kind:allowed?'staff-order':'order-edit'},{message_id:id(99),kind:'staff-order'}]}}
   const t=targets.find(t=>t.messageId===args.p_message_id),asset=t.orderId+'-asset',key='actor/room/'+asset;
   assert.ok(t);
   if(name==='taphoa_order_notice_recover_prepare')return {data:{ok:true,mode:'render_original',message_id:t.messageId,asset_id:asset,storage_key:key,order:{id:t.orderId,status:'done',displayCode:t.orderCode,items:[{qty:1,unit_price:100,product_name:'Hàng mẫu'}]}}};
   assert.equal(name,'taphoa_order_notice_recover_attach');assert.equal(args.p_asset_id,asset);assert.equal(args.p_size_bytes,uploaded.get(key).size);assert.equal(args.p_width_px,528);
   return {data:{ok:true,message_id:wrong?id(99):t.messageId,asset_id:asset,order_id:t.orderId}};
  }};
  const run=(ts=targets)=>recoverApprovedStaffPrint({client,targets:ts,ownerCurrent:()=>true,renderOriginal:(o,templateId)=>{assert.equal(templateId,'print');return render({...orderNoticePortraitOptions(o,o.status),templateId})}});
  await assert.rejects(run([targets[0],targets[0]]),/two_exact_targets_required/);
  await assert.rejects(run([{...targets[0],orderCode:'DG999'},targets[1]]),/approved_order_scope_required/);
  assert.equal(calls.length,0);
  assert.deepEqual((await run()).map(x=>x.state),['attached','attached']);assert.equal(uploaded.size,2);
  allowed=false;assert.deepEqual((await run()).map(x=>x.state),['not_eligible','not_eligible']);assert.equal(uploaded.size,2);
  allowed=true;wrong=true;await assert.rejects(run(),/historical_ack_unverified/);
  wrong=false;
  const worker=createRecoveryWorker({client,ownerCurrent:()=>true,renderOriginal:(o,templateId)=>render({...orderNoticePortraitOptions(o,o.status),templateId})});
  const task=worker.recoverApprovedPrint(targets);
  await assert.rejects(worker.recoverOne(targets[0].messageId),/recovery_busy_or_offline/);
  assert.equal(worker.wake(),task);
  assert.deepEqual((await task).map(x=>x.state),['attached','attached']);
  assert.ok(calls.every(x=>['taphoa_order_notice_recover_list','taphoa_order_notice_recover_prepare','taphoa_order_notice_recover_attach'].includes(x)));
 }finally{await browser.close()}
});
