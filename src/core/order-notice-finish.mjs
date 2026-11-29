// Order PNG delivery only. Never invokes save/deliver/finance or creates a message.
const retryable=e=>{
 const status=Number(e?.statusCode??e?.status);
 return e instanceof TypeError||[0,408,429,500,502,503,504].includes(status)
  ||/fetch|network|timeout|connection|abort/i.test(String(e?.message||''));
};
async function equalBytes(a,b){
 if(!a||a.size!==b.size||a.type!=='image/png')return false;
 const [x,y]=await Promise.all([a.arrayBuffer(),b.arrayBuffer()]);
 const u=new Uint8Array(x),v=new Uint8Array(y);
 return u.every((byte,i)=>byte===v[i]);
}
export async function finishOrderNoticeImage({client,ticket,blob,width,height,orderId,staffCommandId=null,ownerCurrent,wait=ms=>new Promise(r=>setTimeout(r,ms))}){
 const guard=()=>{if(!ownerCurrent())throw Error('session_changed')};
 const staff=staffCommandId!==null;
 if(!ticket?.asset_id||typeof ticket.storage_key!=='string'||!ticket.storage_key.endsWith('/'+ticket.asset_id)
  ||(!ticket.message_id&&!ticket.deferred)||ticket.deferred&&staff)throw Error('invalid_notice_ticket');
 guard();
 const bucket=client.storage.from('v21-media');
 let uploadError=null;
 try{
  const res=await bucket.upload(ticket.storage_key,blob,{contentType:'image/png',upsert:false,cacheControl:'3600'});
  if(res.error)throw res.error;
 }catch(e){uploadError=e}
 guard();
 if(uploadError){
  // A lost upload response is NOT proof the bytes were lost. Never overwrite.
  if(!retryable(uploadError)&&Number(uploadError?.statusCode??uploadError?.status)!==409)throw uploadError;
  const downloaded=await bucket.download(ticket.storage_key);
  guard();
  if(downloaded.error||!await equalBytes(downloaded.data,blob))throw uploadError;
  guard();
 }
 const args={p_order_id:orderId,p_asset_id:ticket.asset_id,p_size_bytes:blob.size,p_width_px:width,p_height_px:height};
 if(staff)args.p_command_id=staffCommandId;
 const name=staff?'taphoa_staff_order_image_attach':'taphoa_order_notice_image_attach';
 for(let attempt=0;attempt<2;attempt++){
  guard();
  let data;
  try{
   const res=await client.rpc(name,args);
   if(res.error)throw res.error;
   data=res.data;
  }catch(e){
   guard();
   if(attempt!==0||!retryable(e))throw e;
   await wait(750);continue;
  }
  guard();
  // Existing customer idempotent response may omit asset_id; exact original
  // message is still mandatory. Quiet edit is a staged (not delivered) ACK.
  if(data?.ok!==true||data.asset_id&&data.asset_id!==ticket.asset_id)throw Error('order_image_attach_failed');
  if(ticket.deferred){
   if(data.deferred!==true||data.asset_id!==ticket.asset_id||data.order_id!==orderId)throw Error('staged_ack_unverified');
  }else if(data.message_id!==ticket.message_id)throw Error('chat_ack_unverified');
  return true;
 }
 throw Error('attach_retry_exhausted');
}
