import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {readFileSync} from 'node:fs';
import {createRecoveryWorker} from '../src/core/delivery-recovery.mjs';
const source=readFileSync(new URL('../src/fixed-production-bridge.js',import.meta.url),'utf8');
const code=source.slice(source.indexOf('let orderRecoveryRetry=0'),source.indexOf('async function wakeOrderRecovery(messageId'));
function timerHarness(){
 let generation=1, next=0,calls=0;
 const jobs=new Map(),document={hidden:false},navigator={onLine:true};
 const context=vm.createContext({identity:{role:'admin'},publicAccess:null,employeeAccess:null,document,navigator,
 captureProductionOwner:()=>generation,productionOwnerCurrent:o=>o===generation,
 setTimeout:(fn,delay)=>{jobs.set(++next,{fn,delay});return next},clearTimeout:id=>jobs.delete(id),
 wakeOrderRecovery:async()=>{calls++}});
 vm.runInContext(code+';globalThis.api={queueOrderRecoveryRetry,stopOrderRecoveryRetry}',context);
 return {api:context.api,jobs,document,navigator,calls:()=>calls,revoke:()=>{generation++},
 async fire(){const [id,j]=jobs.entries().next().value;jobs.delete(id);j.fn();await new Promise(resolve=>setImmediate(resolve));}};
}
test('DG518 bounded recovery timer dedupes, fast then expiry pass, stops',async()=>{
 const h=timerHarness();h.api.queueOrderRecoveryRetry();h.api.queueOrderRecoveryRetry();
 assert.equal(h.jobs.size,1);assert.equal([...h.jobs.values()][0].delay,60000);
 await h.fire();assert.equal(h.calls(),1);assert.equal([...h.jobs.values()][0].delay,1260000);
 await h.fire();assert.equal(h.calls(),2);assert.equal(h.jobs.size,0);
});
test('DG518 hidden/offline or replaced owner prevents retry',async()=>{
 const h=timerHarness();h.document.hidden=true;h.api.queueOrderRecoveryRetry();assert.equal(h.jobs.size,0);
 h.document.hidden=false;h.navigator.onLine=false;h.api.queueOrderRecoveryRetry();assert.equal(h.jobs.size,0);
 h.navigator.onLine=true;h.api.queueOrderRecoveryRetry();h.revoke();await h.fire();
 assert.equal(h.calls(),0);assert.equal(h.jobs.size,0);
});
test('DG518 foreground recovery reuses uploaded bytes for both original recipients',async()=>{
 const bytes=new Uint8Array(24);bytes.set([137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82]);
 const dv=new DataView(bytes.buffer);dv.setUint32(16,528);dv.setUint32(20,450);
 const blob=new Blob([bytes],{type:'image/png'}),done=new Set(),rows=['customer','staff'];
 let reads=0,uploads=0;
 const client={async rpc(name,args){
 if(name.endsWith('_list'))return {data:rows.filter(id=>!done.has(id)).map(message_id=>({message_id}))};
 const id=args.p_message_id;
 if(name.endsWith('_prepare'))return {data:{ok:true,message_id:id,asset_id:'asset-'+id,storage_key:'owner/room/asset-'+id,mode:'reuse_upload',size_bytes:24}};
 if(name.endsWith('_attach')){assert.equal(args.p_asset_id,'asset-'+id);assert.equal(args.p_width_px,528);assert.equal(args.p_height_px,450);done.add(id);return {data:{ok:true,message_id:id,asset_id:args.p_asset_id}}}
 throw Error('business replay forbidden');
 },storage:{from(){return {async download(){reads++;return {data:blob}},async upload(){uploads++;throw Error('overwrite forbidden')}}}}};
 const worker=createRecoveryWorker({client,ownerCurrent:()=>true,renderOriginal:()=>{throw Error('rerender forbidden')}});
 assert.deepEqual((await worker.wake(0)).map(x=>x.state),['attached','attached']);
 assert.deepEqual(await worker.wake(60000),[]);assert.equal(reads,2);assert.equal(uploads,0);assert.equal(done.size,2);
});
