// Candidate Edge host; cron sends a fixed wake signal only. Service-only DB
// RPC consumes the armed gate and returns exact leases. No work tokens in pg_net,
// public request or response, and no user JWT impersonation.
import {runUploadedRecovery} from './worker.mjs';
const base=Deno.env.get('SUPABASE_URL');
const key=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
const headers={apikey:key,Authorization:'Bearer '+key};
async function rpc(name,args){
 const r=await fetch(base+'/rest/v1/rpc/'+name,{method:'POST',headers:{...headers,'Content-Type':'application/json'},body:JSON.stringify(args),redirect:'error',signal:AbortSignal.timeout(8000)});
 if(!r.ok)throw Error('rpc_failed');return await r.json();
}
// Lazy render initialization leaves the existing uploaded-only path unchanged.
let renderer;
const api={
 async render(order,templateId){
  if(!renderer){
   const {createEdgeRenderer}=await import('./uploaded-worker-e7-edge-renderer.ts');
   renderer=createEdgeRenderer(async()=>({wasm:await Deno.readFile(new URL('./renderer.wasm',import.meta.url)),fonts:Object.fromEntries(await Promise.all([600,700,800].map(async w=>[w,await Deno.readFile(new URL('./font-'+w+'.ttf',import.meta.url))])))}));
  }
  return await renderer(order,templateId);
 },
 prepareRender:args=>rpc('taphoa_uploaded_notice_render_prepare',args),
 sealRender:args=>rpc('taphoa_uploaded_notice_render_seal',args),
 async upload(path,bytes,opts){
  if(opts?.upsert!==false||opts?.contentType!=='image/png')throw Error('upload_options');
  const r=await fetch(base+'/storage/v1/object/v21-media/'+path,{method:'POST',headers:{...headers,'Content-Type':'image/png','x-upsert':'false'},body:bytes,redirect:'error',signal:AbortSignal.timeout(8000)});
  if(!r.ok)throw Error('storage_upload_unverified');
 },
 claim:p_token=>rpc('taphoa_uploaded_notice_claim',{p_token}),
 finish:args=>rpc('taphoa_uploaded_notice_finish',args),
 async download(path,size){
  const r=await fetch(base+'/storage/v1/object/authenticated/v21-media/'+path,{headers,redirect:'error',signal:AbortSignal.timeout(8000)});
  if(!r.ok||!r.body)throw Error('storage_failed');
  const reader=r.body.getReader(),out=new Uint8Array(size);let at=0;
  try{for(;;){const {done,value}=await reader.read();if(done)break;if(at+value.length>size)throw Error('storage_size');out.set(value,at);at+=value.length;}}
  finally{await reader.cancel().catch(()=>{});}
  if(at!==size)throw Error('storage_size');return out;
 }
};
Deno.serve(async req=>{
 if(req.method!=='POST'||!base||!key)return new Response(null,{status:405});
 try{
  const reader=req.body?.getReader();if(!reader)throw Error('empty');
  const decoder=new TextDecoder();let raw='',n=0;
  try{for(;;){const {done,value}=await reader.read();if(done)break;n+=value.length;if(n>512)throw Error('size');raw+=decoder.decode(value,{stream:true});}raw+=decoder.decode();}
  finally{await reader.cancel().catch(()=>{});}
  const body=JSON.parse(raw);
  if(!body||typeof body!=='object'||Array.isArray(body)||Object.keys(body).length!==1||body.wake!==true)throw Error('wake_only');
  const tokens=await rpc('taphoa_uploaded_notice_take_wake',{});
  if(!Array.isArray(tokens))throw Error('invalid_wake_ack');
  const result=tokens.length?await runUploadedRecovery(tokens,api):{attached:0,skipped:0,review:0};
  return Response.json(result,{headers:{'Cache-Control':'no-store'}});
 }catch{return new Response(null,{status:400});}
});
