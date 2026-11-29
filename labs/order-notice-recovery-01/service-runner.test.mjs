import test from 'node:test';
import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {createServicePass} from './service-runner.mjs';
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0');
test('unattended pass: real PNG, two recipients, restart after upload, CHAT reconciliation',async()=>{
 const browser=await chromium.launch({headless:true});
 const rows=[1,2].map(n=>({message_id:id(n),asset_id:id(n+10),blob:null,attached:false,lease:null,uploads:0,attaches:0}));
 let seq=100, controller=new AbortController(),stop=true;
 const find=p=>rows.find(r=>r.message_id===p.p_message);
 const guard=p=>{const r=find(p);assert.ok(r);assert.equal(p.p_asset,r.asset_id);assert.equal(p.p_lease,r.lease);return r};
 const client={async rpc(name,p){
  const action=name.replace('taphoa_notice_service_','');let data;
  switch(action){
   case 'list':data=rows.filter(r=>!r.attached&&!r.lease).map(r=>({message_id:r.message_id}));break;
   case 'claim':{const r=find(p);r.lease=id(++seq);data={ok:true,message_id:r.message_id,asset_id:r.asset_id,lease_token:r.lease,storage_key:'fixture/'+r.asset_id,mode:r.blob?'reuse_upload':'render_original',size_bytes:r.blob?.size,template_id:'sage',order:{status:'done',displayCode:'DG-FIXTURE',tenKH:'Khách mẫu',created_at:'2026-11-29T00:00:00Z',items:[{qty:2,unit_price:125,product_name:'Hàng mẫu'}]}};break}
   case 'storage':{const r=guard(p);data={message_id:r.message_id,asset_id:r.asset_id,lease_token:r.lease,storage_key:'fixture/'+r.asset_id};break}
   case 'attach':{const r=guard(p);assert.equal(p.p_bytes,r.blob.size);assert.equal(p.p_width,528);assert.ok(p.p_height>0);r.attached=true;r.attaches++;data={ok:true,stage:'attached',message_id:r.message_id,asset_id:r.asset_id,lease_token:r.lease};break}
   case 'status':{const r=find(p);data={message_id:r.message_id,asset_id:r.asset_id,chat_ack:r.attached?'committed':'pending_or_review'};break}
   case 'reconcile':data={counts:{committed:rows.filter(r=>r.attached).length,pending:rows.filter(r=>!r.attached).length},review:[]};break;
   default:throw Error('unexpected RPC '+name)
  }return {data};
 },storage:{from(bucket){assert.equal(bucket,'v21-media');const row=path=>rows.find(r=>path==='fixture/'+r.asset_id);return {
  async upload(path,blob,options){const r=row(path);assert.equal(options.upsert,false);assert.equal(r.blob,null);r.blob=blob;r.uploads++;if(stop){stop=false;controller.abort()}return {}},
  async download(path){return {data:row(path).blob}}
 }}}};
 try{
  let pass=createServicePass({client,browser,signal:controller.signal});
  await pass();assert.equal(rows[0].uploads,1);assert.equal(rows[0].attached,false);assert.equal(rows[1].uploads,0);
  // Simulate durable lease expiry and a new server process; no PWA or user session.
  rows[0].lease=null;controller=new AbortController();pass=createServicePass({client,browser,signal:controller.signal});
  const result=await pass();assert.deepEqual(result.processed.map(r=>r.state),['attached','attached']);assert.equal(result.health.counts.committed,2);
  assert.ok(rows.every(r=>r.uploads===1&&r.attaches===1&&r.blob.size>1000));
  console.log('E4 actual PNG and service transport fixture: 2/2 CHAT intents after restart, 0 duplicate uploads/attaches');
 }finally{await browser.close()}
});
