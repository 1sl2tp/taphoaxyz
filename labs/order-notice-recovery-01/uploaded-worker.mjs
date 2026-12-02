// One exact-message recovery owner: uploaded PNG or explicitly enabled E7 render. No order mutation or user session.
const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const MAX=15728640;
const crcTable=Uint32Array.from({length:256},(_,i)=>{let c=i;for(let j=0;j<8;j++)c=(c&1)?(0xedb88320^(c>>>1)):(c>>>1);return c>>>0;});
export function verifyUploadedPng(bytes,expected){
 if(!(bytes instanceof Uint8Array)||!Number.isInteger(expected)||expected<24||expected>MAX||bytes.length!==expected)throw Error('png_size');
 if([137,80,78,71,13,10,26,10].some((v,i)=>bytes[i]!==v))throw Error('png_signature');
 const v=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength);
 let at=8,width=0,height=0,hasData=false,ended=false;
 while(at+12<=bytes.length){
  const n=v.getUint32(at),end=at+12+n;
  if(n>MAX||end>bytes.length)throw Error('png_chunk');
  const type=String.fromCharCode(...bytes.subarray(at+4,at+8));
  let crc=0xffffffff;for(let i=at+4;i<end-4;i++)crc=crcTable[(crc^bytes[i])&255]^(crc>>>8);
  if(((crc^0xffffffff)>>>0)!==v.getUint32(end-4))throw Error('png_crc');
  if(at===8){
   if(type!=='IHDR'||n!==13)throw Error('png_header');
   width=v.getUint32(at+8);height=v.getUint32(at+12);
   if(width<1||height<1||width>20000||height>20000)throw Error('png_dimensions');
  }else if(type==='IHDR')throw Error('png_header');
  if(type==='IDAT'&&n>0)hasData=true;
  if(type==='IEND'){if(n!==0||end!==bytes.length||!hasData)throw Error('png_end');ended=true;break;}
  at=end;
 }
 if(!ended)throw Error('png_truncated');
 return {size:bytes.length,width,height};
}
const SHA256=/^[0-9a-f]{64}$/;
const proofFor=(token,row)=>({p_token:token,p_message:row.message_id,p_asset:row.asset_id});
function validateIdentity(row){
 if(!row||!UUID.test(row.message_id)||!UUID.test(row.asset_id)||typeof row.storage_key!=='string'||row.storage_key.split('/').length!==3||row.storage_key.split('/').some(x=>!UUID.test(x))||!row.storage_key.endsWith('/'+row.asset_id))throw Error('claim_mismatch');
}
function validateObject(row){
 validateIdentity(row);
 if(typeof row.object_version!=='string'||!row.object_version||row.object_version==='render-pending'||!Number.isInteger(row.size_bytes)||row.size_bytes<24||row.size_bytes>MAX)throw Error('claim_mismatch');
 if(row.render_sha256!==undefined&&!SHA256.test(row.render_sha256))throw Error('render_proof_invalid');
}
function sameTicket(a,b){
 return a?.message_id===b?.message_id&&a?.asset_id===b?.asset_id&&a?.storage_key===b?.storage_key;
}
async function digest(bytes){
 if(!globalThis.crypto?.subtle)throw Error('sha256_unavailable');
 return Array.from(new Uint8Array(await globalThis.crypto.subtle.digest('SHA-256',bytes)),b=>b.toString(16).padStart(2,'0')).join('');
}
// Validate the immutable committed snapshot before asking the shared renderer.
// Use the actual existing order projection; never substitute a current cart.
export function validateRenderSnapshot(order){
 if(!order||!UUID.test(order.id)||!['done','delivered'].includes(order.status)||typeof order.displayCode!=='string'||!/^DG[0-9]+$/.test(order.displayCode)||!Array.isArray(order.items)||order.items.length<1||order.items.length>130)throw Error('snapshot_invalid');
 let total=0,qty=0;
 for(const i of order.items){
  const rawQty=i.qty??i.sl,rawPrice=i.unit_price??i.gia;
  const validNumeric=x=>(typeof x==='number'||(typeof x==='string'&&x.trim()!==''))&&Number.isFinite(Number(x));
  if(!validNumeric(rawQty)||!validNumeric(rawPrice)||Number(rawQty)<=0||Number(rawPrice)<0||!String(i.product_name||i.tenSP||i.ten||i.product_id||'').trim())throw Error('snapshot_line_invalid');
  qty+=Number(rawQty);total+=Number(rawQty)*Number(rawPrice);
 }
 const close=(a,b)=>Number.isFinite(Number(a))&&Math.abs(Number(a)-b)<1e-6;
 if(order.tongTien!=null&&!close(order.tongTien,total))throw Error('snapshot_total_invalid');
 if(order.tongSL!=null&&!close(order.tongSL,qty))throw Error('snapshot_quantity_invalid');
 return order;
}
export async function runUploadedRecovery(tokens,api){
 if(!Array.isArray(tokens)||tokens.length<1||tokens.length>5||new Set(tokens).size!==tokens.length||tokens.some(x=>typeof x!=='string'||!UUID.test(x)))throw Error('invalid_dispatch');
 const counts={attached:0,skipped:0,review:0};
 for(const token of tokens){
  try{
   let row=await api.claim(token);if(!row){counts.skipped++;continue;}
   validateIdentity(row);
   if(row.mode==='render_original'){
    // Admission remains off until the existing owner has a verified renderer.
    for(const name of ['render','prepareRender','upload','sealRender'])if(typeof api[name]!=='function')throw Error('render_transport_required');
    if(row.template_id!=='print')throw Error('render_template_invalid');
    const bytes=await api.render(validateRenderSnapshot(row.order),row.template_id);
    const png=verifyUploadedPng(bytes,bytes?.length);
    const sha=await digest(bytes),proof=proofFor(token,row);
    const prepared=await api.prepareRender({...proof,p_sha256:sha,p_bytes:png.size});
    if(prepared?.ok!==true||!sameTicket(row,prepared))throw Error('render_prepare_unverified');
    // No upsert. An ambiguous upload is recovered by the next durable lease.
    await api.upload(row.storage_key,bytes,{upsert:false,contentType:'image/png'});
    const sealed=await api.sealRender(proof);
    if(!sameTicket(row,sealed)||sealed.render_sha256!==sha||sealed.size_bytes!==png.size)throw Error('render_seal_unverified');
    row=sealed;
   }
   validateObject(row);
   const bytes=await api.download(row.storage_key,row.size_bytes);
   const png=verifyUploadedPng(bytes,row.size_bytes);
   if(row.render_sha256!==undefined&&await digest(bytes)!==row.render_sha256)throw Error('render_digest_mismatch');
   // Both cases go through the exact same existing attachment writer.
   const ack=await api.finish({...proofFor(token,row),p_version:row.object_version,p_bytes:png.size,p_width:png.width,p_height:png.height});
   if(ack?.ok!==true||ack.stage!=='attached'||ack.message_id!==row.message_id||ack.asset_id!==row.asset_id)throw Error('chat_ack_unverified');
   counts.attached++;
  }catch{counts.review++;}
 }
 return counts;
}
