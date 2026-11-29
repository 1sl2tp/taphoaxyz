import test from 'node:test';
import assert from 'node:assert/strict';
import {readHostConfig,startServiceHost} from './service-host.mjs';
const env={ORDER_NOTICE_SERVICE_ENABLED:'true',SUPABASE_URL:'https://fixture.supabase.co',SUPABASE_SERVICE_ROLE_KEY:'sb_secret_'+('x'.repeat(48))};
test('host fails closed on missing explicit activation, public keys, insecure URL and bad interval',()=>{
 for(const change of [{ORDER_NOTICE_SERVICE_ENABLED:'false'},{SUPABASE_SERVICE_ROLE_KEY:'sb_publishable_'+('x'.repeat(48))},{SUPABASE_URL:'http://fixture.supabase.co'},{SUPABASE_URL:'https://fixture.supabase.co.evil.invalid'},{ORDER_NOTICE_POLL_MS:'1'}])assert.throws(()=>readHostConfig({...env,...change}));
});
test('host verifies service RPC before browser launch, no user session or unsafe restart',async()=>{
 let launched=0;const signal=new AbortController().signal;
 await assert.rejects(startServiceHost({env,signal,createClient:()=>({rpc:async()=>({error:Error('denied')}),storage:{from(){}}}),launchBrowser:()=>{launched++}}),/denied/);
 assert.equal(launched,0);
});
test('standalone host initializes nonpersistent service client and closes renderer on exit',async()=>{
 const controller=new AbortController(),calls=[];
 const browser={async close(){calls.push('close')}};
 await startServiceHost({env,signal:controller.signal,
 createClient:(url,key,opts)=>{assert.equal(url,env.SUPABASE_URL);assert.equal(key,env.SUPABASE_SERVICE_ROLE_KEY);assert.equal(opts.auth.persistSession,false);return {rpc:async(name,args)=>{calls.push(name);assert.equal(args.p_limit,1);return {data:{counts:{},review:[]}}},storage:{from(){}}}},
 launchBrowser:async opts=>{assert.equal(opts.headless,true);calls.push('launch');return browser},
 run:async args=>{assert.equal(args.browser,browser);assert.equal(args.intervalMs,60000);assert.equal(args.signal,controller.signal);calls.push('run');controller.abort()}});
 assert.deepEqual(calls,['taphoa_notice_service_reconcile','launch','run','close']);
});
