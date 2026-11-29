// E6f explicitly approved historical reconstruction, two exact messages only
// per invocation. No automatic scan, order write, new message or resend.
// The existing authenticated server prepare/attach contract is authoritative.
export async function recoverApprovedStaffPrint({client,targets,ownerCurrent,renderOriginal}){
 const uuid=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
 if(!Array.isArray(targets)||targets.length!==2||targets.some(t=>!uuid(t?.orderId)||!uuid(t?.messageId))||new Set(targets.map(t=>t.messageId)).size!==2)throw Error('two_exact_targets_required');
 // Explicit target scope: callers supply IDs privately, not in source or logs.
 const codes=new Set(['DG361','DG466']);
 if(targets.some(t=>!codes.has(t.orderCode))||new Set(targets.map(t=>t.orderCode)).size!==2)throw Error('approved_order_scope_required');
 const guard=()=>{if(!ownerCurrent())throw Error('session_changed')};
 const rpc=async(name,args)=>{guard();const r=await client.rpc(name,args);guard();if(r.error)throw r.error;return r.data};
 const bucket=client.storage.from('v21-media');
 const results=[];
 for(const {orderId,messageId,orderCode} of targets){
  guard();
  const rows=await rpc('taphoa_order_notice_recover_list',{p_limit:10,p_include_historical:true,p_order_id:orderId});
  if(!Array.isArray(rows)||!rows.some(r=>r.message_id===messageId&&r.kind==='staff-order')){results.push({messageId,state:'not_eligible'});continue}
  const t=await rpc('taphoa_order_notice_recover_prepare',{p_message_id:messageId});
  if(!t?.ok){results.push({messageId,state:'review'});continue}
  if(t.message_id!==messageId||t.order?.id!==orderId||t.order?.displayCode!==orderCode||!t.asset_id||typeof t.storage_key!=='string'||!t.storage_key.endsWith('/'+t.asset_id))throw Error('historical_ticket_mismatch');
  // Approval covers reconstruction only. Do not replace an existing object.
  if(t.mode!=='render_original'){results.push({messageId,state:'existing_object_review'});continue}
  const blob=await renderOriginal(t.order,'print');guard();
  if(blob?.type!=='image/png'||blob.size<24||blob.size>15728640)throw Error('invalid_png');
  const bytes=new Uint8Array(await blob.slice(0,24).arrayBuffer());guard();
  if([137,80,78,71,13,10,26,10].some((v,i)=>v!==bytes[i])||String.fromCharCode(...bytes.slice(12,16))!=='IHDR')throw Error('invalid_png');
  const v=new DataView(bytes.buffer),width=v.getUint32(16),height=v.getUint32(20);
  if(width!==528||height<1||height>20000)throw Error('invalid_dimensions');
  const upload=await bucket.upload(t.storage_key,blob,{contentType:'image/png',upsert:false,cacheControl:'3600'});guard();
  if(upload.error){results.push({messageId,state:'upload_review'});continue}
  const a=await rpc('taphoa_order_notice_recover_attach',{p_message_id:messageId,p_asset_id:t.asset_id,p_size_bytes:blob.size,p_width_px:width,p_height_px:height});
  if(a?.ok!==true||a.message_id!==messageId||a.asset_id!==t.asset_id||a.order_id!==orderId)throw Error('historical_ack_unverified');
  results.push({messageId,state:'attached'});
 }
 return results;
}
