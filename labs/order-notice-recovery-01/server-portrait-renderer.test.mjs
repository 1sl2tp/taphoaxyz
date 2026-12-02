import test from 'node:test';
import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {orderNoticePortraitOptions} from '../../src/core/order-notice-portrait-options.mjs';
import {createCanonicalPngRenderer} from './server-portrait-renderer.mjs';
test('headless real PNG: canonical Web projection and Canvas owner, four templates, 1 and 130 lines',async()=>{
 const browser=await chromium.launch({headless:true});
 try{
  const render=createCanonicalPngRenderer({browser});
  const heights=new Map();
  for(const n of [1,130])for(const templateId of ['print','minimal','navy','sage']){
   const order={status:'done',displayCode:'DG-FIXTURE',tenKH:'Khách mẫu',created_at:'2026-11-29T00:00:00Z',items:Array.from({length:n},(_,i)=>({qty:2,unit_price:125,product_name:'Hàng mẫu '+i}))};
   const opts={...orderNoticePortraitOptions(order,order.status),templateId};
   assert.equal(opts.totalQty,2*n);assert.equal(opts.totalPriceText,(250*n).toLocaleString('vi-VN'));
   const png=await render(opts);const bytes=new Uint8Array(await png.arrayBuffer());const v=new DataView(bytes.buffer);
   assert.deepEqual([...bytes.slice(0,8)],[137,80,78,71,13,10,26,10]);assert.equal(v.getUint32(16),528);
   const height=v.getUint32(20);assert.ok(height>0&&height<=20000);
   if(heights.has(n))assert.equal(height,heights.get(n));else heights.set(n,height);
  }
  assert.ok(heights.get(130)>heights.get(1));
  console.log('canonical headless PNG: 8/8 decoded; 1/130 rows and 4 templates; width 528');
 }finally{await browser.close()}
});

test('E7 real PNG from immutable edited-order snapshot, same canonical renderer',async()=>{
 const {createE7CanonicalRenderer}=await import('./uploaded-worker-e7-renderer.mjs');
 const {verifyUploadedPng}=await import('./uploaded-worker.mjs');
 const browser=await chromium.launch({headless:true});
 try{
  const render=createE7CanonicalRenderer({browser});
  const order={id:'00000000-0000-4000-8000-000000000501',status:'done',displayCode:'DG900',tenKH:'Khách mẫu',delivered_at:'2026-11-29T00:00:00Z',items:[{qty:2,unit_price:125,product_name:'Hàng mẫu A'},{qty:3,unit_price:110,product_name:'Hàng mẫu B'}],tongSL:5,tongTien:580};
  const bytes=await render(order,'print'),verified=verifyUploadedPng(bytes,bytes.length);
  assert.equal(verified.width,528);assert.ok(verified.height>0);
  await assert.rejects(render({...order,tongTien:581},'print'));
  await assert.rejects(render(order,'navy'));
  console.log('E7 canonical decoded PNG, exact snapshot total, explicit print fallback PASS');
 }finally{await browser.close();}
});
