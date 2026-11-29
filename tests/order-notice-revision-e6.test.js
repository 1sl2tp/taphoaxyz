import test from 'node:test';
import assert from 'node:assert/strict';
import {finishOrderNoticeImage} from '../src/core/order-notice-finish.mjs';
import {finishExactRevision} from '../labs/order-notice-recovery-01/revision-ticket-contract.mjs';
const proof=(n,recipient='customer')=>({order_id:'order',command_id:'cmd'+n,revision:'rev'+n,recipient,message_id:recipient+'-msg'+n,conversation_id:recipient+'-room'});
const ticket=p=>({...p,ok:true,asset_id:p.message_id+'-asset',storage_key:'sender/'+p.conversation_id+'/'+p.message_id+'-asset'});
function fixture({hold=null,failStaff=false}={}){
 const uploads=[],attaches=[],renders=[];
 const snapshots=new Map([1,2,3,4].map(n=>['cmd'+n,'rev'+n]));
 const client={storage:{from:()=>({async upload(key,blob,opts){assert.equal(opts.upsert,false);uploads.push([key,await blob.text()]);if(hold&&key.includes('customer-msg1-'))await hold;if(failStaff&&key.includes('staff-'))return {error:{status:403}};return {error:null}}})},async rpc(name,args){attaches.push([name,args]);return {data:{ok:true,message_id:args.p_asset_id.replace(/-asset$/,''),asset_id:args.p_asset_id}}}};
 const renderOriginal=async (cmd,rev)=>{assert.equal(snapshots.get(cmd),rev);renders.push([cmd,rev]);return {blob:new Blob([rev],{type:'image/png'}),width:528,height:450}};
 const run=(p,t=ticket(p))=>finishExactRevision({expected:p,ticket:t,renderOriginal,client,ownerCurrent:()=>true,wait:async()=>{}});
 return {run,client,uploads,attaches,renders};
}
test('E0 existing finish owner accepts old snapshot with newer ticket when caller has no revision proof',async()=>{
 const h=fixture(),t=ticket(proof(2));
 assert.equal(await finishOrderNoticeImage({client:h.client,ticket:t,blob:new Blob(['rev1'],{type:'image/png'}),width:528,height:450,orderId:'order',ownerCurrent:()=>true}),true);
 assert.deepEqual(h.uploads,[[t.storage_key,'rev1']]);
 // This is a reproduced contract gap, NOT desired production behavior.
});
test('E6 rejects latest-ticket substitution before rendering or uploading',async()=>{
 const h=fixture();
 await assert.rejects(h.run(proof(1),ticket(proof(2))),/notice_identity_mismatch/);
 assert.equal(h.uploads.length,0);assert.equal(h.renders.length,0);assert.equal(h.attaches.length,0);
});
test('E6 edits 1,2,3 and delivery keep their own snapshots when first upload is still pending',async()=>{
 let release;const hold=new Promise(r=>release=r);const h=fixture({hold});
 const first=h.run(proof(1));try{
  await h.run(proof(2));await h.run(proof(3));await h.run(proof(4));
  assert.equal(h.attaches.length,3);
 }finally{release();await first}
 assert.equal(h.attaches.length,4);
 for(let n=1;n<=4;n++)assert.ok(h.uploads.some(([key,body])=>key===ticket(proof(n)).storage_key&&body==='rev'+n));
 assert.equal(new Set(h.attaches.map(([,a])=>a.p_asset_id)).size,4);
});
test('E6 staff error cannot reassign or block customer attachment',async()=>{
 const h=fixture({failStaff:true});const p=proof(2),s=proof(2,'staff');
 const results=await Promise.allSettled([h.run(p),h.run(s)]);
 assert.equal(results[0].status,'fulfilled');assert.equal(results[1].status,'rejected');
 assert.equal(h.attaches.length,1);assert.equal(h.attaches[0][1].p_asset_id,ticket(p).asset_id);
});
test('E6 rejects missing proof, wrong recipient, conversation, revision, and deferred staging',async()=>{
 const h=fixture(),p=proof(2),t=ticket(p);
 for(const bad of [{...t,command_id:undefined},{...t,recipient:'staff'},{...t,conversation_id:'foreign'},{...t,revision:'rev1'},{...t,deferred:true}]){
  await assert.rejects(h.run(p,bad));
 }
 assert.equal(h.uploads.length,0);assert.equal(h.attaches.length,0);
});
