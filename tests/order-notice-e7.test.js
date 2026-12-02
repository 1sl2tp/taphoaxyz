// E7 regression uses synthetic snapshots and valid CRC/IDAT PNG bytes.
import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {deflateSync} from 'node:zlib';
import {runUploadedRecovery,validateRenderSnapshot} from '../labs/order-notice-recovery-01/uploaded-worker.mjs';
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0');
const hash=b=>createHash('sha256').update(b).digest('hex');
function png(color){
 const crc=b=>{let c=0xffffffff;for(const x of b){c^=x;for(let i=0;i<8;i++)c=(c&1)?0xedb88320^(c>>>1):c>>>1;}return(c^0xffffffff)>>>0;};
 const chunk=(name,data)=>{const t=Buffer.from(name),len=Buffer.alloc(4),sum=Buffer.alloc(4);len.writeUInt32BE(data.length);sum.writeUInt32BE(crc(Buffer.concat([t,data])));return Buffer.concat([len,t,data,sum]);};
 const h=Buffer.alloc(13);h.writeUInt32BE(1,0);h.writeUInt32BE(1,4);h[8]=8;h[9]=6;
 return new Uint8Array(Buffer.concat([Buffer.from([137,80,78,71,13,10,26,10]),chunk('IHDR',h),chunk('IDAT',deflateSync(Buffer.from([0,color,0,0,255]))),chunk('IEND',Buffer.alloc(0))]));
}
const order=()=>({id:id(90),status:'done',displayCode:'DG900',tenKH:'Fixture',tongSL:3,tongTien:500,items:[{product_name:'Fixture A',qty:1,unit_price:200},{product_name:'Fixture B',qty:2,unit_price:150}]});
function harness(){
 const rows=[{message_id:id(10),asset_id:id(11),room:id(12)},{message_id:id(20),asset_id:id(21),room:id(22)}];
 const leases=new Map([[id(1),rows[0]],[id(2),rows[1]]]),store=new Map(),attached=new Map(),used=new Set();
 let renders=0,uploads=0,finishes=0,fault=null;
 const key=r=>id(99)+'/'+r.room+'/'+r.asset_id;
 const sealed=r=>({message_id:r.message_id,asset_id:r.asset_id,storage_key:key(r),object_version:'version-1',size_bytes:store.get(key(r)).length,render_sha256:r.sha});
 const api={
  async claim(token){if(used.has(token))return null;used.add(token);const r=leases.get(token);if(!r||attached.has(r.message_id))return null;
   if(store.has(key(r)))return sealed(r);
   return {mode:'render_original',message_id:r.message_id,asset_id:r.asset_id,storage_key:key(r),order:order(),template_id:'print'};},
  async render(snapshot,template){renders++;assert.equal(template,'print');assert.equal(snapshot.tongTien,500);return png(30);},
  async prepareRender(p){const r=leases.get(p.p_token);assert.equal(p.p_message,r.message_id);assert.equal(p.p_asset,r.asset_id);
   assert.equal(p.p_sha256,hash(png(30)));assert.equal(p.p_bytes,png(30).length);r.sha=p.p_sha256;
   return {ok:true,message_id:r.message_id,asset_id:r.asset_id,storage_key:key(r)};},
  async upload(path,b,opts){uploads++;assert.deepEqual(opts,{upsert:false,contentType:'image/png'});assert.ok(!store.has(path));
   if(fault==='before_upload'){fault=null;throw Error('offline');}
   store.set(path,b);
   if(fault==='lost_upload_ack'){fault=null;throw Error('response lost');}
  },
  async sealRender(p){const r=leases.get(p.p_token);assert.equal(r.asset_id,p.p_asset);return sealed(r);},
  async download(path,n){const b=store.get(path);assert.equal(n,b.length);return fault==='wrong_digest'?png(31):b;},
  async finish(p){finishes++;const r=leases.get(p.p_token);assert.equal(p.p_message,r.message_id);assert.equal(p.p_asset,r.asset_id);
   assert.equal(p.p_version,'version-1');assert.equal(p.p_width,1);assert.equal(p.p_height,1);assert.equal(p.p_bytes,store.get(key(r)).length);
   if(fault==='wrong_ack')return {ok:true,stage:'attached',message_id:id(123),asset_id:r.asset_id};
   attached.set(r.message_id,r.asset_id);return {ok:true,stage:'attached',message_id:r.message_id,asset_id:r.asset_id};}
 };
 return {api,rows,store,attached,setFault:v=>{fault=v;},retry:(i,token,rotate=false)=>{const r=rows[i];if(rotate){r.asset_id=id(200+i);r.sha=null;}leases.set(token,r);},counts:()=>({renders,uploads,finishes})};
}
test('E7 renders both exact recipients and routes through the same finish',async()=>{
 const h=harness();assert.deepEqual(await runUploadedRecovery([id(1),id(2)],h.api),{attached:2,skipped:0,review:0});
 assert.equal(h.attached.size,2);assert.deepEqual(h.counts(),{renders:2,uploads:2,finishes:2});
 assert.deepEqual(await runUploadedRecovery([id(1),id(2)],h.api),{attached:0,skipped:2,review:0});
});
test('E7 restart after committed upload and lost response reuses bytes, no duplicate render/upload',async()=>{
 const h=harness();h.setFault('lost_upload_ack');
 assert.deepEqual(await runUploadedRecovery([id(1),id(2)],h.api),{attached:1,skipped:0,review:1});
 h.retry(0,id(3));assert.deepEqual(await runUploadedRecovery([id(3)],h.api),{attached:1,skipped:0,review:0});
 assert.equal(h.attached.size,2);assert.deepEqual(h.counts(),{renders:2,uploads:2,finishes:2});
});
test('E7 interrupted before upload rotates stale asset on next lease without new message',async()=>{
 const h=harness();h.setFault('before_upload');
 assert.deepEqual(await runUploadedRecovery([id(1)],h.api),{attached:0,skipped:0,review:1});
 const old=h.rows[0].asset_id;h.retry(0,id(3),true);
 assert.deepEqual(await runUploadedRecovery([id(3)],h.api),{attached:1,skipped:0,review:0});
 assert.notEqual(h.attached.get(id(10)),old);assert.equal(h.attached.size,1);
});
test('E7 invalid revision snapshot totals stop before rendering or uploading',async()=>{
 const h=harness(),claim=h.api.claim;h.api.claim=async token=>{const r=await claim(token);r.order.tongTien=501;return r;};
 assert.equal((await runUploadedRecovery([id(1)],h.api)).review,1);
 assert.deepEqual(h.counts(),{renders:0,uploads:0,finishes:0});
 assert.throws(()=>validateRenderSnapshot({...order(),items:[{qty:1,unit_price:null,product_name:'fixture'}]}));
 assert.throws(()=>validateRenderSnapshot({...order(),status:'pending'}));
});
test('E7 different bytes and wrong exact ACK never report success',async()=>{
 const h=harness();h.setFault('wrong_digest');
 assert.equal((await runUploadedRecovery([id(1)],h.api)).review,1);assert.equal(h.counts().finishes,0);
 h.setFault('wrong_ack');h.retry(0,id(3));assert.equal((await runUploadedRecovery([id(3)],h.api)).review,1);assert.equal(h.attached.size,0);
});
test('E7 no canonical renderer/transport fails closed without production writes',async()=>{
 const h=harness();delete h.api.render;
 assert.equal((await runUploadedRecovery([id(1)],h.api)).review,1);assert.deepEqual(h.counts(),{renders:0,uploads:0,finishes:0});
});
