import test from 'node:test';
import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {createCanonicalPngRenderer} from './server-portrait-renderer.mjs';
import {createRevisionNoticeOwner} from './revision-notice-owner.mjs';
test('E6c real PNG: three revisions, independent staff, no legacy fallback, exact ACK',async()=>{
 const browser=await chromium.launch({headless:true});
 try{
  const render=createCanonicalPngRenderer({browser}),store=new Map(),committed=new Map(),calls=[];
  const make=(i,recipient='customer')=>{const proof={order_id:'order',command_id:'cmd'+i,revision:'rev'+i,recipient,message_id:recipient+'-msg'+i,conversation_id:recipient+'-room'};return {...proof,ok:true,asset_id:proof.message_id+'-asset',storage_key:'sender/'+proof.conversation_id+'/'+proof.message_id+'-asset',order:{id:'order',status:'done',displayCode:'DG-FIXTURE',tenKH:'Khách mẫu',items:Array.from({length:i},(_,k)=>({product_name:'Hàng '+k,qty:i,unit_price:100}))}}};
  const tickets=[make(1),make(2),make(3),make(3,'staff')];
  let release,started;const gate=new Promise(r=>release=r),entered=new Promise(r=>started=r);
  let lost=true,wrong=false;
  const client={storage:{from:()=>({async upload(key,blob,opts){assert.equal(opts.upsert,false);assert.equal(blob.type,'image/png');if(key===tickets[0].storage_key){started();await gate}if(store.has(key))return {error:{status:409}};store.set(key,blob);if(key===tickets[0].storage_key&&lost){lost=false;return {error:new TypeError('fetch failed')}}return {error:null}},async download(key){return {data:store.get(key)}}})},async rpc(name,args){
   calls.push(name);const t=tickets.find(x=>x.command_id===args.p_command&&x.recipient===args.p_recipient);
   if(name==='taphoa_exact_notice_ticket')return {data:t};
   assert.equal(name,'taphoa_exact_notice_attach');assert.equal(args.p_revision,t.revision);assert.equal(args.p_asset,t.asset_id);assert.equal(args.p_size,store.get(t.storage_key).size);assert.equal(args.p_width,528);assert.ok(args.p_height>0);
   if(wrong)return {data:{ok:true,...t,revision:'wrong'}};
   committed.set(t.message_id,args.p_asset);return {data:t};
  }};
  const owner=createRevisionNoticeOwner({client,renderPng:render,ownerCurrent:()=>true,wait:async()=>{}});
  const send=t=>owner.send({proof:t,templateId:'print'});
  const first=send(tickets[0]);try{await entered;assert.equal(send(tickets[0]),first);await send(tickets[1]);await send(tickets[2]);await send(tickets[3]);assert.equal(committed.size,3)}finally{release();await first}
  assert.equal(committed.size,4);assert.equal(store.size,4);
  const sizes=await Promise.all(tickets.slice(0,3).map(async t=>new DataView(await store.get(t.storage_key).slice(0,24).arrayBuffer()).getUint32(20)));assert.ok(sizes[0]<sizes[1]&&sizes[1]<sizes[2]);
  await assert.rejects(owner.send({proof:{...tickets[2],revision:'old'},templateId:'print'}),/notice_identity_mismatch/);
  wrong=true;await assert.rejects(send(tickets[2]),/revision_ack_unverified/);
  assert.ok(calls.every(x=>['taphoa_exact_notice_ticket','taphoa_exact_notice_attach'].includes(x)));
  console.log('E6c four real PNG objects, exact revision ACK, delayed upload and byte reconciliation, no legacy fallback');
 }finally{await browser.close()}
});
