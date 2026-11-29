// Standalone Node/Chromium host entrypoint. No browser session, no forwarding service.
// Credentials stay in process environment, never in source, URLs, logs or PWA.
import {pathToFileURL} from 'node:url';
import {createServiceTransport} from './service-transport.mjs';
import {runServiceLoop} from './service-runner.mjs';
export function readHostConfig(env){
 if(env.ORDER_NOTICE_SERVICE_ENABLED!=='true')throw Error('service_disabled');
 let url;try{url=new URL(env.SUPABASE_URL)}catch{throw Error('invalid_service_url')}
 if(url.protocol!=='https:'||url.username||url.password||url.search||url.hash||url.pathname!=='/'||!url.hostname.endsWith('.supabase.co'))throw Error('invalid_service_url');
 const key=env.SUPABASE_SERVICE_ROLE_KEY;
 if(typeof key!=='string'||key.length<40)throw Error('service_key_required');
 // Fail closed on public/user keys. Backend RPC also verifies actual DB role.
 if(!key.startsWith('sb_secret_')){
  let claim;try{claim=JSON.parse(Buffer.from(key.split('.')[1],'base64url').toString('utf8'))}catch{throw Error('service_key_required')}
  if(claim.role!=='service_role')throw Error('service_key_required');
 }
 const intervalMs=Number(env.ORDER_NOTICE_POLL_MS||60000);
 if(!Number.isInteger(intervalMs)||intervalMs<60000||intervalMs>300000)throw Error('invalid_poll_interval');
 return {url:url.origin,key,intervalMs};
}
export async function startServiceHost({env=process.env,createClient,launchBrowser,signal,report=()=>{},run=runServiceLoop}){
 const {url,key,intervalMs}=readHostConfig(env);
 if(typeof createClient!=='function'||typeof launchBrowser!=='function'||!signal)throw Error('host_dependencies_required');
 if(signal.aborted)return;
 const client=createClient(url,key,{auth:{persistSession:false,autoRefreshToken:false,detectSessionInUrl:false},global:{fetch:(input,init={})=>fetch(input,{...init,redirect:'error',signal:AbortSignal.any([AbortSignal.timeout(30000),signal,...(init.signal?[init.signal]:[])])})}});
 // Fail before launching Chromium if the narrow service RPC is unavailable.
 const health=await createServiceTransport(client).reconcile({limit:1});
 if(!health||typeof health.counts!=='object'||!Array.isArray(health.review))throw Error('service_preflight_failed');
 if(signal.aborted)return;
 const browser=await launchBrowser({headless:true});
 try{await run({client,browser,signal,intervalMs,report})}
 finally{await browser.close()}
}
async function main(){
 // Check configuration before importing dependencies or starting anything.
 readHostConfig(process.env);
 const [{createClient},{chromium}]=await Promise.all([import('@supabase/supabase-js'),import('playwright')]);
 const controller=new AbortController();
 const shutdown=()=>controller.abort();
 process.once('SIGINT',shutdown);process.once('SIGTERM',shutdown);
 try{await startServiceHost({createClient,launchBrowser:opts=>chromium.launch(opts),signal:controller.signal,
 report:(stage,summary)=>{console.log(JSON.stringify({stage,...(summary?{counts:summary.counts,reviewCount:summary.reviewCount}:{})}))}})}
 finally{process.removeListener('SIGINT',shutdown);process.removeListener('SIGTERM',shutdown)}
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
 main().catch(()=>{console.error('order_notice_host_failed');process.exitCode=1});
}
