// Candidate transport; instantiate ONLY inside a server with injected service
// client. No credentials, scheduler, live URL, or browser import here.
export function createServiceTransport(client){
 if(typeof client?.rpc!=='function'||typeof client?.storage?.from!=='function')throw Error('service_client_required');
 const call=async(name,args)=>{const {data,error}=await client.rpc('taphoa_notice_service_'+name,args);if(error)throw error;return data};
 const params=p=>({p_message:p.message_id,p_asset:p.asset_id,p_lease:p.lease_token});
 const key=async p=>{
  const t=await call('storage',params(p));
  if(t?.message_id!==p.message_id||t.asset_id!==p.asset_id||t.lease_token!==p.lease_token||typeof t.storage_key!=='string'||!t.storage_key.endsWith('/'+p.asset_id))throw Error('storage_lease_mismatch');
  return t.storage_key;
 };
 const bucket=()=>client.storage.from('v21-media');
 return {
  list:({limit})=>call('list',{p_limit:limit}),
  claim:({message_id})=>call('claim',{p_message:message_id}),
  status:({message_id})=>call('status',{p_message:message_id}),
  reconcile:({limit=20}={})=>call('reconcile',{p_limit:Math.min(50,Math.max(1,limit))}),
  async download(p){const path=await key(p);const {data,error}=await bucket().download(path);if(error)throw error;return data},
  async upload(p,blob){const path=await key(p);const {error}=await bucket().upload(path,blob,{contentType:'image/png',upsert:false,cacheControl:'3600'});if(error)throw error},
  attach:p=>call('attach',{...params(p),p_bytes:p.size_bytes,p_width:p.width_px,p_height:p.height_px})
 };
}
