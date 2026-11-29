// Candidate server composition. No credentials, endpoint, deploy, or auto-start.
// Caller supplies an authenticated service client and an isolated Chromium browser.
import {createServerRecoveryWorker} from './server-recovery-worker.mjs';
import {createServiceTransport} from './service-transport.mjs';
import {createCanonicalPngRenderer} from './server-portrait-renderer.mjs';
import {setTimeout as delay} from 'node:timers/promises';
export async function runServiceLoop({client,browser,signal,report=()=>{},intervalMs=60000}){
 if(!signal||typeof signal.aborted!=='boolean')throw Error('shutdown_signal_required');
 if(!Number.isInteger(intervalMs)||intervalMs<60000||intervalMs>300000)throw Error('invalid_poll_interval');
 const service=createServiceTransport(client);
 const worker=createServerRecoveryWorker({service,renderPng:createCanonicalPngRenderer({browser}),active:()=>!signal.aborted,report});
 while(!signal.aborted){
  try{await worker.wake()}
  catch{report('poll_failed')}
  if(signal.aborted)break;
  try{await delay(intervalMs,undefined,{signal})}catch(e){if(!signal.aborted)throw e}
 }
 // Caller owns and closes browser/client. No lease release on shutdown:
 // an uncertain upload/attach is reconciled by the next expired lease.
}
