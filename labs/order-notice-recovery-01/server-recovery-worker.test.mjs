import test from 'node:test';
import assert from 'node:assert/strict';
import {createServerRecoveryWorker} from './server-recovery-worker.mjs';
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0');
function fixture(){
 const rows=[1,2].map(n=>({message_id:id(n),asset_id:id(n+10),target:n===1?'customer':'staff',lease:null,blob:null,attached:false,uploads:0,attaches:0}));
 let clock=0,seq=100,template='print',fault=null,stopped=false;
 const order={status:'done',displayCode:'DG-FIXTURE',tenKH:'Khách mẫu',created_at:'2026-11-29T00:00:00Z',items:[{qty:2,unit_price:125,product_name:'Hàng mẫu'}]};
 const bytes=new Uint8Array(24);bytes.set([137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]);let v=new DataView(bytes.buffer);v.setUint32(16,528);v.setUint32(20,450);
 const png=new Blob([bytes],{type:'image/png'});
 function guard(proof){const r=rows.find(r=>r.message_id===proof.message_id);if(!r||r.asset_id!==proof.asset_id||r.lease?.token!==proof.lease_token||r.lease.until<=clock)throw Error('stale_lease');return r}
 const service={
  async list({limit}){return rows.filter(r=>!r.attached&&(!r.lease||r.lease.until<=clock)).slice(0,limit).map(r=>({message_id:r.message_id}))},
  async claim({message_id}){const r=rows.find(r=>r.message_id===message_id);if(!r||r.attached||r.lease?.until>clock)return {ok:false,reason:'active_or_complete'};
   r.lease={token:id(++seq),until:clock+20};
   return {ok:true,message_id:r.message_id,asset_id:r.asset_id,lease_token:r.lease.token,storage_key:'fixture/'+r.asset_id,mode:r.blob?'reuse_upload':'render_original',size_bytes:png.size,template_id:template,order:structuredClone(order)}},
  async status({message_id}){const r=rows.find(r=>r.message_id===message_id);return {message_id,asset_id:fault==='wrong_chat_ack'?id(999):r.asset_id,chat_ack:r.attached&&r.blob?'committed':'pending_or_review'}},
  async download(p){return guard(p).blob},
  async upload(p,blob){const r=guard(p);assert.equal(r.blob,null);r.blob=blob;r.uploads++;if(fault==='stop_after_upload'&&r.target==='customer')stopped=true},
  async attach(p){const r=guard(p);assert.equal(r.blob.size,p.size_bytes);assert.equal(p.width_px,528);assert.equal(p.height_px,450);r.attaches++;r.attached=true;
   if(fault==='lost_ack'&&r.target==='customer')throw Error('ack_lost');
   return {ok:true,message_id:r.message_id,asset_id:r.asset_id,lease_token:p.lease_token,stage:'attached'}}
 };
 let renders=0;
 const make=()=>createServerRecoveryWorker({service,active:()=>!stopped,renderPng:async(options,scale)=>{renders++;assert.equal(options.templateId,'print');assert.equal(options.totalPriceText,'250');assert.equal(options.totalQty,2);assert.equal(scale,1.2);return png}});
 return {rows,service,make,renders:()=>renders,expire:()=>{clock+=21},setFault:v=>{fault=v},setTemplate:v=>{template=v},restart:()=>{stopped=false;fault=null}};
}
test('server adapter attaches both independent intents without browser or session',async()=>{
 const h=fixture();assert.deepEqual((await h.make().wake(0)).map(r=>r.state),['attached','attached']);assert.ok(h.rows.every(r=>r.uploads===1&&r.attaches===1));assert.equal(h.renders(),2);
});
test('concurrent server workers share durable claim; at most one attach per message',async()=>{
 const h=fixture();await Promise.all([h.make().wake(0),h.make().wake(0)]);assert.ok(h.rows.every(r=>r.attached&&r.uploads===1&&r.attaches===1));
});
test('process stop after upload; expired lease fenced, restart reuses bytes',async()=>{
 const h=fixture();h.setFault('stop_after_upload');await h.make().wake(0);const r=h.rows[0],old={message_id:r.message_id,asset_id:r.asset_id,lease_token:r.lease.token};
 assert.equal(r.attached,false);assert.equal(r.uploads,1);h.expire();h.restart();await assert.rejects(h.service.download(old),/stale_lease/);
 await h.make().wake(0);assert.ok(h.rows.every(r=>r.attached&&r.uploads===1&&r.attaches===1));assert.equal(h.renders(),2);
});
test('lost attach ACK is not success or a second attach after restart',async()=>{
 const h=fixture();h.setFault('lost_ack');assert.deepEqual((await h.make().wake(0)).map(r=>r.state),['interrupted_or_review','attached']);h.expire();h.restart();assert.deepEqual(await h.make().wake(0),[]);assert.ok(h.rows.every(r=>r.attaches===1));
});
test('missing explicit template fails closed before render or upload',async()=>{
 const h=fixture();h.setTemplate(null);assert.deepEqual((await h.make().wake(0)).map(r=>r.state),['template_or_snapshot_review','template_or_snapshot_review']);assert.equal(h.renders(),0);assert.ok(h.rows.every(r=>!r.blob));
});
test('no injected service transport is rejected; no fallback to admin session',()=>assert.throws(()=>createServerRecoveryWorker({renderPng:async()=>null}),/service_transport_required/));

test('wrong CHAT asset ACK never reports success or duplicates attachments',async()=>{
 const h=fixture();h.setFault('wrong_chat_ack');assert.deepEqual((await h.make().wake(0)).map(r=>r.state),['interrupted_or_review','interrupted_or_review']);h.expire();h.restart();assert.deepEqual(await h.make().wake(0),[]);assert.ok(h.rows.every(r=>r.attaches===1));
});
