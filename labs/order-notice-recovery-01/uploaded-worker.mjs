// Exact uploaded ticket only; no render, upload, order mutation, or user session.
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
export async function runUploadedRecovery(tokens,api){
 if(!Array.isArray(tokens)||tokens.length<1||tokens.length>5||new Set(tokens).size!==tokens.length||tokens.some(x=>typeof x!=='string'||!UUID.test(x)))throw Error('invalid_dispatch');
 const counts={attached:0,skipped:0,review:0};
 for(const token of tokens){
  try{
   const row=await api.claim(token);if(!row){counts.skipped++;continue;}
   if(!UUID.test(row.message_id)||!UUID.test(row.asset_id)||typeof row.storage_key!=='string'||row.storage_key.split('/').length!==3||row.storage_key.split('/').some(x=>!UUID.test(x))||!row.storage_key.endsWith('/'+row.asset_id)||typeof row.object_version!=='string'||!row.object_version||!Number.isInteger(row.size_bytes)||row.size_bytes<24||row.size_bytes>MAX)throw Error('claim_mismatch');
   const bytes=await api.download(row.storage_key,row.size_bytes);
   const png=verifyUploadedPng(bytes,row.size_bytes);
   const ack=await api.finish({p_token:token,p_message:row.message_id,p_asset:row.asset_id,p_version:row.object_version,p_bytes:png.size,p_width:png.width,p_height:png.height});
   if(ack?.ok!==true||ack.stage!=='attached'||ack.message_id!==row.message_id||ack.asset_id!==row.asset_id)throw Error('chat_ack_unverified');
   counts.attached++;
  }catch{counts.review++;}
 }
 return counts;
}
