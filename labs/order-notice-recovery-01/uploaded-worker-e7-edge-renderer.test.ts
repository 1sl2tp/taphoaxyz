// Run inside assembled local Edge bundle with Deno, no network or customer data.
import {createEdgeRenderer} from './uploaded-worker-e7-edge-renderer.ts';
import {verifyUploadedPng} from './worker.mjs';
import {loadPinnedAssets} from './uploaded-worker-e7-assets.mjs';
const assert=(ok,message)=>{if(!ok)throw Error(message)};
const local=name=>Deno.readFile(new URL('./'+name,import.meta.url));
let remoteCalls=0;
const localAssets=await loadPinnedAssets({readLocal:local,fetchAsset:async()=>{throw Error('unexpected network')}});
const mockFetch=async(url,opts)=>{
 remoteCalls++;assert(opts.credentials==='omit'&&opts.redirect==='error'&&!opts.headers,'asset request privacy');
 const name=url.endsWith('.wasm')?'renderer.wasm':'font-'+(/BeVietnamPro_(600|700|800)/.exec(url)?.[1])+'.ttf';
 return new Response(await local(name));
};
await loadPinnedAssets({readLocal:async()=>{throw Error('not bundled')},fetchAsset:mockFetch,allowBootstrap:true});
assert(remoteCalls===4,'bootstrap count');
try{await loadPinnedAssets({readLocal:async()=>new Uint8Array([1,2,3]),fetchAsset:mockFetch,allowBootstrap:true});throw Error('bad hash accepted');}catch(e){assert(e.message==='asset_digest_invalid','hash guard');}
assert(remoteCalls===4,'corrupt local must not fallback');
const render=createEdgeRenderer(async()=>localAssets);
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
