import test from 'node:test';
import assert from 'node:assert/strict';
import {createRecoveryWorker} from '../../src/core/delivery-recovery.mjs';
function harness(){
 const bytes=new Uint8Array(24);bytes.set([137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]);const v=new DataView(bytes.buffer);v.setUint32(16,528);v.setUint32(20,450);
 const blob=new Blob([bytes],{type:'image/png'});
 let live=true,uploaded=false,attached=false,cut=true,uploads=0,attaches=0,renders=0;
 const client={async rpc(n,a){
 if(n.endsWith('_list'))return {data:attached?[]:[{message_id:'m'}]};
 if(n.endsWith('_prepare'))return {data:{ok:true,message_id:'m',asset_id:'a',storage_key:'s/a',mode:uploaded?'reuse_upload':'render_original',size_bytes:24,order:{id:'o'}}};
 if(n.endsWith('_attach')){attaches++;assert.equal(a.p_message_id,'m');assert.equal(a.p_asset_id,'a');attached=true;return {data:{ok:true,message_id:'m',asset_id:'a'}}}
 throw Error('business replay');
 },storage:{from(){return {async upload(){uploads++;uploaded=true;if(cut)live=false;return {}},async download(){return {data:blob}}}}}};
 const make=()=>createRecoveryWorker({client,ownerCurrent:()=>live,renderOriginal:async()=>{renders++;return blob}});
 return {make,resume(){cut=false;live=true},counts:()=>({uploads,attaches,renders}),get attached(){return attached}};
}
test('after upload interruption, reload uses existing bytes without replay',async()=>{
 const h=harness(),w=h.make();assert.equal((await w.wake(0))[0].state,'interrupted_or_review');assert.deepEqual(h.counts(),{uploads:1,attaches:0,renders:1});
 h.resume();assert.equal((await h.make().wake(0))[0].state,'attached');assert.deepEqual(h.counts(),{uploads:1,attaches:1,renders:1});
 assert.deepEqual(await h.make().wake(0),[]);assert.equal(h.attached,true);
});
test('same worker shares flight and bounds wake frequency',async()=>{const h=harness();h.resume();const w=h.make();const a=w.wake(0),b=w.wake(0);assert.equal(a,b);await a;assert.deepEqual(await w.wake(1),[]);assert.deepEqual(h.counts(),{uploads:1,attaches:1,renders:1})});

test('manual recovery is restricted to one selected order and returns independent outcomes',async()=>{
 const id='00000000-0000-4000-8000-000000000001';let args;
 const client={async rpc(n,a){assert.equal(n,'taphoa_order_notice_recover_list');args=a;return {data:[]}}};
 const w=createRecoveryWorker({client,ownerCurrent:()=>true,renderOriginal:async()=>{throw Error('unexpected render')}});
 await assert.rejects(w.recoverOrder('DG466'),/invalid_order/);
 assert.deepEqual(await w.recoverOrder(id),[]);
 assert.deepEqual(args,{p_limit:10,p_include_historical:true,p_order_id:id});
});

 
// E2: independent recipient intents, interrupted browser, upload and ACK faults.
// Synthetic data only; the fake backend models committed durable message rows.
function resilienceHarness(){
 const bytes=new Uint8Array(24);bytes.set([137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]);
 const view=new DataView(bytes.buffer);view.setUint32(16,528);view.setUint32(20,450);
 const png=new Blob([bytes],{type:'image/png'});
 const rows=['customer','staff'].map(message_id=>({message_id,asset_id:'asset-'+message_id,uploaded:false,attached:false,uploads:0,attaches:0,renders:0}));
 let online=true,visible=true,owner=true,fault=null,lists=0;
 const byId=id=>rows.find(r=>r.message_id===id);
 const client={
  async rpc(name,args){
   if(name==='taphoa_order_notice_recover_list'){lists++;return {data:rows.filter(r=>!r.attached).map(r=>({message_id:r.message_id}))}}
   const r=byId(args.p_message_id);assert.ok(r);
   if(name==='taphoa_order_notice_recover_prepare')return {data:{ok:true,message_id:r.message_id,asset_id:r.asset_id,storage_key:'s/'+r.asset_id,mode:r.uploaded?'reuse_upload':'render_original',size_bytes:png.size,order:{id:r.message_id}}};
   if(name==='taphoa_order_notice_recover_attach'){
    assert.equal(args.p_asset_id,r.asset_id);assert.ok(r.uploaded);r.attaches++;
    if(fault==='attach_error'&&r.message_id==='customer')return {error:Error('attach failed before commit')};
    r.attached=true;
    if(fault==='lost_attach_ack'&&r.message_id==='customer')return {error:Error('response lost after commit')};
    return {data:{ok:true,message_id:fault==='wrong_ack'&&r.message_id==='customer'?'other':r.message_id,asset_id:r.asset_id}};
   }
   throw Error('unexpected business RPC: '+name);
  },
  storage:{from(bucket){assert.equal(bucket,'v21-media');return {
   async upload(key,blob,options){
    const r=rows.find(r=>key==='s/'+r.asset_id);assert.ok(r);assert.equal(options.upsert,false);assert.equal(blob,png);
    r.uploads++;
    if(fault==='upload_error'&&r.message_id==='customer')return {error:Error('network before commit')};
    assert.equal(r.uploaded,false);r.uploaded=true;
    if(fault==='lost_upload_ack'&&r.message_id==='customer')return {error:Error('response lost after upload')};
    if(fault==='close_after_upload'&&r.message_id==='customer')visible=false;
    return {};
   },
   async download(key){const r=rows.find(r=>key==='s/'+r.asset_id);assert.ok(r?.uploaded);return {data:png}}
  }}}
 };
 return {rows,make:()=>createRecoveryWorker({client,ownerCurrent:()=>owner,online:()=>online,visible:()=>visible,renderOriginal:async order=>{byId(order.id).renders++;return png}}),
  setFault:f=>{fault=f},setOnline:v=>{online=v},setVisible:v=>{visible=v},setOwner:v=>{owner=v},lists:()=>lists};
}
test('E2 offline or hidden PWA cannot claim work; open/resume recovers both recipients',async()=>{
 const h=resilienceHarness();const w=h.make();h.setOnline(false);assert.deepEqual(await w.wake(0),[]);
 h.setOnline(true);h.setVisible(false);assert.deepEqual(await w.wake(1),[]);assert.equal(h.lists(),0);
 h.setVisible(true);assert.deepEqual((await w.wake(2)).map(r=>r.state),['attached','attached']);
 assert.ok(h.rows.every(r=>r.uploads===1&&r.attaches===1));
});
test('E2 failed upload isolates customer from staff; only failed recipient retried',async()=>{
 const h=resilienceHarness();h.setFault('upload_error');assert.deepEqual((await h.make().wake(0)).map(r=>r.state),['interrupted_or_review','attached']);
 assert.equal(h.rows[0].attached,false);assert.equal(h.rows[1].attached,true);h.setFault(null);
 assert.deepEqual((await h.make().wake(0)).map(r=>r.message_id),['customer']);
 assert.deepEqual(h.rows.map(r=>[r.uploads,r.attaches]),[[2,1],[1,1]]);
});
test('E2 lost upload response reuses bytes rather than overwriting or rebuilding',async()=>{
 const h=resilienceHarness();h.setFault('lost_upload_ack');await h.make().wake(0);
 assert.equal(h.rows[0].uploaded,true);assert.equal(h.rows[0].attached,false);h.setFault(null);await h.make().wake(0);
 assert.deepEqual(h.rows.map(r=>[r.renders,r.uploads,r.attaches]),[[1,1,1],[1,1,1]]);
});
test('E2 failed attach resumes same asset; no second upload or staff replay',async()=>{
 const h=resilienceHarness();h.setFault('attach_error');await h.make().wake(0);h.setFault(null);await h.make().wake(0);
 assert.deepEqual(h.rows.map(r=>[r.renders,r.uploads,r.attaches]),[[1,1,2],[1,1,1]]);
});
test('E2 lost attach ACK and wrong ACK are not reported as success; durable list excludes committed rows',async()=>{
 for(const fault of ['lost_attach_ack','wrong_ack']){
  const h=resilienceHarness();h.setFault(fault);
  assert.deepEqual((await h.make().wake(0)).map(r=>r.state),['interrupted_or_review','attached']);
  h.setFault(null);assert.deepEqual(await h.make().wake(0),[]);
  assert.deepEqual(h.rows.map(r=>[r.uploads,r.attaches]),[[1,1],[1,1]]);
 }
});
test('E2 close after upload leaves durable intent, but current foreground worker needs reopen',async()=>{
 const h=resilienceHarness();h.setFault('close_after_upload');await h.make().wake(0);
 assert.deepEqual(h.rows.map(r=>[r.uploaded,r.attached]),[[true,false],[false,false]]);
 assert.deepEqual(await h.make().wake(0),[]);h.setFault(null);h.setVisible(true);await h.make().wake(0);
 assert.deepEqual(h.rows.map(r=>[r.renders,r.uploads,r.attaches]),[[1,1,1],[1,1,1]]);
});
test('E2 revoked owner cannot list, upload or attach',async()=>{
 const h=resilienceHarness();h.setOwner(false);assert.deepEqual(await h.make().wake(0),[]);assert.equal(h.lists(),0);
 assert.ok(h.rows.every(r=>r.uploads===0&&r.attaches===0));
});
