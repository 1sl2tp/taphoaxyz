// Candidate server composition. No credentials, endpoint, deploy, or auto-start.
// Caller supplies an authenticated service client and an isolated Chromium browser.
import {createServerRecoveryWorker} from './server-recovery-worker.mjs';
import {createServiceTransport} from './service-transport.mjs';
import {createCanonicalPngRenderer} from './server-portrait-renderer.mjs';
import {setTimeout as delay} from 'node:timers/promises';
export function createServicePass({client,browser,signal,report=()=>{}}){
 const service=createServiceTransport(client);
 const worker=createServerRecoveryWorker({service,renderPng:createCanonicalPngRenderer({browser}),active:()=>!signal.aborted,report});
 return async ()=>{
  let processed=[];
  try{processed=await worker.wake()}catch{report('poll_failed')}
  if(signal.aborted)return {processed,health:null};
  const health=await service.reconcile({limit:20});
  if(!health||typeof health.counts!=='object'||!Array.isArray(health.review))throw Error('reconcile_invalid');
  report('reconciled',{counts:health.counts,reviewCount:health.review.length});
  return {processed,health};
 };
}
export async function runServiceLoop({client,browser,signal,report=()=>{},intervalMs=60000}){
 if(!signal||typeof signal.aborted!=='boolean')throw Error('shutdown_signal_required');
 if(!Number.isInteger(intervalMs)||intervalMs<60000||intervalMs>300000)throw Error('invalid_poll_interval');
 const runPass=createServicePass({client,browser,signal,report});
 while(!signal.aborted){
  try{await runPass()}
  catch{report('reconcile_failed')}
  if(signal.aborted)break;
  try{await delay(intervalMs,undefined,{signal})}catch(e){if(!signal.aborted)throw e}
 }
 // Caller owns and closes browser/client. No lease release on shutdown:
 // an uncertain upload/attach is reconciled by the next expired lease.
}
