// Isolated server adapter candidate. No production endpoint, secret or scheduler.
// The injected service transport must enforce service-only grants and atomic
// claim/lease validation at each storage/attach operation. Never reuse admin JWT.
import {createRecoveryWorker} from '../../src/core/delivery-recovery.mjs';
import {orderNoticePortraitOptions} from '../../src/core/order-notice-portrait-options.mjs';
const templates=new Set(['print','minimal','navy','sage']);
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function createServerRecoveryWorker({service,renderPng,active=()=>true,report=()=>{}}){
 for(const name of ['list','claim','download','upload','attach','status'])if(typeof service?.[name]!=='function')throw Error('service_transport_required');
 if(typeof renderPng!=='function')throw Error('canonical_renderer_required');
 const leases=new Map(),byKey=new Map(),renderOptions=new WeakMap();
 const verify=t=>{
  if(!active()||!t||!uuid.test(t.lease_token)||!uuid.test(t.message_id)||!uuid.test(t.asset_id))throw Error('lease_invalid');
  return {message_id:t.message_id,asset_id:t.asset_id,lease_token:t.lease_token};
 };
 const client={
  async rpc(name,args){
   if(name==='taphoa_order_notice_recover_list'){
    if(args.p_include_historical!==false)throw Error('historical_forbidden');
    leases.clear();byKey.clear();
    const rows=await service.list({limit:Math.min(args.p_limit,5)});
    if(!Array.isArray(rows)||rows.some(r=>!uuid.test(r.message_id)))throw Error('invalid_service_list');
    return {data:rows};
   }
   if(name==='taphoa_order_notice_recover_prepare'){
    const t=await service.claim({message_id:args.p_message_id});
    if(!t?.ok)return {data:t};
    verify(t);
    if(t.message_id!==args.p_message_id||typeof t.storage_key!=='string'||!t.storage_key.endsWith('/'+t.asset_id))throw Error('claim_mismatch');
    if(t.mode==='render_original'){
     // Existing browser preference is local-only: never silently guess for old jobs.
     if(!templates.has(t.template_id)||!t.order||!['done','delivered'].includes(t.order.status))return {data:{ok:false,reason:'template_or_snapshot_review'}};
     renderOptions.set(t.order,t.template_id);
    }
    leases.set(t.message_id,t);byKey.set(t.storage_key,t);
    return {data:t};
   }
   if(name==='taphoa_order_notice_recover_attach'){
    const t=leases.get(args.p_message_id),proof=verify(t);
    if(proof.asset_id!==args.p_asset_id)throw Error('lease_asset_mismatch');
    const ack=await service.attach({...proof,size_bytes:args.p_size_bytes,width_px:args.p_width_px,height_px:args.p_height_px});
    // Confirm the exact committed CHAT media and Storage evidence, not forwarding.
    if(ack?.lease_token!==proof.lease_token||ack?.stage!=='attached')throw Error('service_ack_unverified');
    const status=await service.status({message_id:proof.message_id});
    if(status?.chat_ack!=='committed'||status.message_id!==proof.message_id||status.asset_id!==proof.asset_id)throw Error('chat_ack_unverified');
    return {data:ack};
   }
   throw Error('business_rpc_forbidden');
  },
  storage:{from(bucket){
   if(bucket!=='v21-media')throw Error('bucket_forbidden');
   return {
    async download(key){const t=byKey.get(key);return {data:await service.download(verify(t))}},
    async upload(key,blob,opts){
     if(opts?.upsert!==false)throw Error('overwrite_forbidden');
     const t=byKey.get(key);await service.upload(verify(t),blob);return {};
    }
   };
  }}
 };
 const worker=createRecoveryWorker({client,ownerCurrent:active,renderOriginal:async order=>{
  const templateId=renderOptions.get(order);
  if(!templates.has(templateId))throw Error('template_required');
  return renderPng({...orderNoticePortraitOptions(order,order.status),templateId},1.2);
 },report});
 return {wake:worker.wake};
}
