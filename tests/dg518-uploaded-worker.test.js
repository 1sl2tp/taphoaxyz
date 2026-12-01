import test from 'node:test';
import assert from 'node:assert/strict';
import {verifyUploadedPng,runUploadedRecovery} from '../labs/order-notice-recovery-01/uploaded-worker.mjs';
const bytes=new Uint8Array(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aA1sAAAAASUVORK5CYII=','base64'));
// Use generated CRC-correct fixture rather than treating a base64 example as trusted.
function png(){
 const crc=b=>{let c=0xffffffff;for(const x of b){c^=x;for(let i=0;i<8;i++)c=(c&1)?0xedb88320^(c>>>1):c>>>1;}return(c^0xffffffff)>>>0;};
 const chunk=(name,data)=>{const t=Buffer.from(name),len=Buffer.alloc(4),sum=Buffer.alloc(4);len.writeUInt32BE(data.length);sum.writeUInt32BE(crc(Buffer.concat([t,data])));return Buffer.concat([len,t,data,sum]);};
 const h=Buffer.alloc(13);h.writeUInt32BE(528,0);h.writeUInt32BE(450,4);h[8]=8;h[9]=6;
 return new Uint8Array(Buffer.concat([Buffer.from([137,80,78,71,13,10,26,10]),chunk('IHDR',h),chunk('IDAT',Buffer.from([1,2,3])),chunk('IEND',Buffer.alloc(0))]));
}
const id=n=>'00000000-0000-4000-8000-'+String(n).padStart(12,'0');
test('DG518 worker rejects truncated, corrupt, wrong-size PNG structures',()=>{
 const b=png();assert.deepEqual(verifyUploadedPng(b,b.length),{size:b.length,width:528,height:450});
 for(const x of [b.slice(0,-1),new Uint8Array(b.length),b.map((v,i)=>i===20?v^1:v)])assert.throws(()=>verifyUploadedPng(x,x.length));
 assert.throws(()=>verifyUploadedPng(b,b.length+1));
});
test('DG518 unattended worker independently verifies both original assets, lost ACK/replay no new write',async()=>{
 const b=png(),seen=new Set(),finished=new Set();let downloads=0;
 const api={claim:async token=>{if(seen.has(token))return null;seen.add(token);const n=token===id(1)?10:20;return {message_id:id(n),asset_id:id(n+1),storage_key:id(99)+'/'+id(n+2)+'/'+id(n+1),object_version:'v1',size_bytes:b.length}},download:async()=>{downloads++;return b},finish:async a=>{assert.equal(a.p_width,528);assert.equal(a.p_height,450);finished.add(a.p_message);return {ok:true,stage:'attached',message_id:a.p_message,asset_id:a.p_asset}}};
 assert.deepEqual(await runUploadedRecovery([id(1),id(2)],api),{attached:2,skipped:0,review:0});
 assert.deepEqual(await runUploadedRecovery([id(1),id(2)],api),{attached:0,skipped:2,review:0});
 assert.equal(downloads,2);assert.equal(finished.size,2);
 await assert.rejects(runUploadedRecovery([id(1),id(1)],api));
});
test('DG518 corrupt object or mismatched ACK never reported attached',async()=>{
 const b=png(),row={message_id:id(10),asset_id:id(11),storage_key:id(99)+'/'+id(12)+'/'+id(11),object_version:'v1',size_bytes:b.length};let calls=0;
 const api={claim:async()=>row,download:async()=>b.map((v,i)=>i===20?v^1:v),finish:async()=>{calls++;return {ok:true}}};
 assert.equal((await runUploadedRecovery([id(1)],api)).review,1);assert.equal(calls,0);
 api.download=async()=>b;assert.equal((await runUploadedRecovery([id(2)],api)).review,1);assert.equal(calls,1);
});
