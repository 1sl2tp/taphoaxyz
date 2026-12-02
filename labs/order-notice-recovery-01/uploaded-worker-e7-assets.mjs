// Fixed public dependency bytes, not a rendering service. Local static bundle
// is preferred; a text-only Edge deployment can bootstrap pinned package assets.
// No order data, credentials, cookies or caller-controlled URL leave the worker.
const entries=Object.freeze({
 'renderer.wasm':{url:'https://cdn.jsdelivr.net/npm/@resvg/resvg-wasm@2.6.2/index_bg.wasm',sha:'22bf6e9f9a100d972da0411a69c5ba504367fc1fa87b3b64e3f35e53926d2d70',max:3000000},
 'font-600.ttf':{url:'https://cdn.jsdelivr.net/npm/@expo-google-fonts/be-vietnam-pro@0.4.1/600SemiBold/BeVietnamPro_600SemiBold.ttf',sha:'04db63d2a82dd4bb35ba25e00dab1d12febcd0e917856b174b71a24d6f0c9afa',max:500000},
 'font-700.ttf':{url:'https://cdn.jsdelivr.net/npm/@expo-google-fonts/be-vietnam-pro@0.4.1/700Bold/BeVietnamPro_700Bold.ttf',sha:'2fe6c3f9dbb65f61554d530c16b2eb4ec32ca437dc8f9999a6ec0f6403b30bfe',max:500000},
 'font-800.ttf':{url:'https://cdn.jsdelivr.net/npm/@expo-google-fonts/be-vietnam-pro@0.4.1/800ExtraBold/BeVietnamPro_800ExtraBold.ttf',sha:'10fcb42b9cee8e30918843416676ae059e8f77fe439d0c3a4350617ef9f77a75',max:500000}
});
async function verified(bytes,e){
 if(!(bytes instanceof Uint8Array)||bytes.length<1||bytes.length>e.max)throw Error('asset_size_invalid');
 const digest=Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256',bytes)),x=>x.toString(16).padStart(2,'0')).join('');
 if(digest!==e.sha)throw Error('asset_digest_invalid');
 return bytes;
}
export async function loadPinnedAssets({readLocal,fetchAsset=fetch,allowBootstrap=false}){
 async function load(name){
  const e=entries[name];
  let local;
  try{local=await readLocal(name);}catch{if(!allowBootstrap)throw Error('asset_missing');}
  // Corrupt local assets are NEVER accepted or silently replaced.
  if(local!==undefined)return verified(local,e);
  const response=await fetchAsset(e.url,{method:'GET',redirect:'error',credentials:'omit',referrerPolicy:'no-referrer',signal:AbortSignal.timeout(12000)});
  if(!response.ok||!response.body)throw Error('asset_bootstrap_failed');
  const reader=response.body.getReader(),chunks=[];let size=0;
  try{
   for(;;){const {done,value}=await reader.read();if(done)break;size+=value.length;if(size>e.max)throw Error('asset_size_invalid');chunks.push(value);}
  }finally{await reader.cancel().catch(()=>{});}
  const bytes=new Uint8Array(size);let at=0;for(const part of chunks){bytes.set(part,at);at+=part.length;}
  return verified(bytes,e);
 }
 const [wasm,a,b,c]=await Promise.all(['renderer.wasm','font-600.ttf','font-700.ttf','font-800.ttf'].map(load));
 return {wasm,fonts:{600:a,700:b,800:c}};
}
