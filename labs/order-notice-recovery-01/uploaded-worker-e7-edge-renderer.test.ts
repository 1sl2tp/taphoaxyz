// Run inside assembled local Edge bundle with Deno, no network or customer data.
import {createEdgeRenderer} from './uploaded-worker-e7-edge-renderer.ts';
import {verifyUploadedPng} from './worker.mjs';
const assert=(ok,message)=>{if(!ok)throw Error(message)};
const render=createEdgeRenderer(async()=>({wasm:await Deno.readFile(new URL('./renderer.wasm',import.meta.url)),fonts:Object.fromEntries(await Promise.all([600,700,800].map(async w=>[w,await Deno.readFile(new URL('./font-'+w+'.ttf',import.meta.url))])))}));
const sample=n=>({id:'00000000-0000-4000-8000-000000000501',status:'done',displayCode:'DG900',tenKH:'Khách mẫu Nguyễn Quyên',delivered_at:'2026-11-29T00:00:00Z',items:Array.from({length:n},(_,i)=>({qty:2,unit_price:125,product_name:'Hàng mẫu tiếng Việt '+(i+1)})),tongSL:2*n,tongTien:250*n});
let previous=0;
for(const n of [1,2,20,130]){
 const start=performance.now(),bytes=await render(sample(n),'print'),elapsed=Math.round(performance.now()-start);
 const p=verifyUploadedPng(bytes,bytes.length);
 assert(p.width===528&&p.height>previous,'geometry');
 previous=p.height;
 console.log(JSON.stringify({case:'edge_wasm_png',lines:n,width:p.width,height:p.height,bytes:p.size,elapsed_ms:elapsed}));
 await Deno.writeFile(new URL('fixture-'+n+'.png',import.meta.url),bytes);
}
try{await render({...sample(1),tongTien:99},'print');throw Error('bad_total_accepted');}catch(e){assert(e.message==='snapshot_total_invalid','snapshot guard');}
console.log('E7b Deno renderer 4/4 PNG and immutable totals PASS (not live Edge resource or recipient proof)');
