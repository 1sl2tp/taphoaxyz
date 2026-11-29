import test from 'node:test';
import assert from 'node:assert/strict';
import {finishOrderNoticeImage} from '../src/core/order-notice-finish.mjs';
function fixture({uploadError=null,attachError=null,wrong=false,mismatch=false,deferred=false,staff=false,revoked=false}={}){
 const blob=new Blob(['fixture'],{type:'image/png'});
 let uploads=0,downloads=0,attaches=0,valid=true;
 const ticket={asset_id:'asset',storage_key:'sender/room/asset',message_id:'message',...(deferred?{deferred:true}:{})};
 const client={storage:{from:()=>({async upload(key,data,options){uploads++;assert.equal(options.upsert,false);if(revoked)valid=false;return {error:uploadError}},async download(){downloads++;return {data:mismatch?new Blob(['invalid'],{type:'image/png'}):blob}}})},async rpc(name,args){attaches++;assert.equal(name,staff?'taphoa_staff_order_image_attach':'taphoa_order_notice_image_attach');assert.equal(args.p_asset_id,'asset');if(staff)assert.equal(args.p_command_id,'cmd');if(attaches===1&&attachError)return {error:attachError};return {data:{ok:true,message_id:wrong?'wrong':'message',asset_id:'asset',order_id:'order',deferred}}}};
 const run=()=>finishOrderNoticeImage({client,ticket,blob,width:528,height:450,orderId:'order',staffCommandId:staff?'cmd':null,ownerCurrent:()=>valid,wait:async()=>{}});
 return {run,counts:()=>[uploads,downloads,attaches]};
}
test('normal customer and staff preserve one upload and exact attach',async()=>{for(const staff of [false,true]){const h=fixture({staff});assert.equal(await h.run(),true);assert.deepEqual(h.counts(),[1,0,1])}});
test('lost upload ACK reconciles identical bytes, no overwrite',async()=>{const h=fixture({uploadError:new TypeError('fetch failed')});assert.equal(await h.run(),true);assert.deepEqual(h.counts(),[1,1,1])});
test('different bytes never attach',async()=>{const h=fixture({uploadError:{statusCode:409},mismatch:true});await assert.rejects(h.run());assert.deepEqual(h.counts(),[1,1,0])});
test('lost attach ACK repeats only same attach',async()=>{const h=fixture({attachError:new TypeError('fetch failed')});assert.equal(await h.run(),true);assert.deepEqual(h.counts(),[1,0,2])});
test('denied attach and mismatched message do not retry',async()=>{for(const args of [{attachError:{status:403,message:'denied'}},{wrong:true}]){const h=fixture(args);await assert.rejects(h.run());assert.deepEqual(h.counts(),[1,0,1])}});
test('quiet staging stays staged, no new send',async()=>{const h=fixture({deferred:true});assert.equal(await h.run(),true);assert.deepEqual(h.counts(),[1,0,1])});
test('revoked owner stops before attach',async()=>{const h=fixture({revoked:true});await assert.rejects(h.run(),/session_changed/);assert.deepEqual(h.counts(),[1,0,0])});
