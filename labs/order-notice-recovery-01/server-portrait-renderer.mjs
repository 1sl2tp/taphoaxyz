// Node-side isolated renderer candidate. Reuse the exact Web Canvas owner.
// No TAPHOA page, auth, network, customer fixture, or template guessing.
import {readFile} from 'node:fs/promises';
const paths=['../../src/fixed-ui-invoice-templates.js','../../src/fixed-ui-portrait-order.js'];
const sources=()=>Promise.all(paths.map(path=>readFile(new URL(path,import.meta.url),'utf8')));
const valid=new Set(['print','minimal','navy','sage']);
export function createCanonicalPngRenderer({browser,timeoutMs=30000}){
 if(typeof browser?.newContext!=='function')throw Error('isolated_browser_required');
 return async function renderPng(options,scale=1.2){
  if(!valid.has(options?.templateId)||!Array.isArray(options.items)||options.items.length<1||options.items.length>130)throw Error('invalid_portrait_options');
  if(scale!==1.2)throw Error('noncanonical_scale');
  const scripts=await sources();
  const context=await browser.newContext({locale:'vi-VN',timezoneId:'Asia/Ho_Chi_Minh',serviceWorkers:'block'});
  let timer;
  try{
   await context.route('**/*',route=>route.abort());
   const page=await context.newPage();
   page.setDefaultTimeout(timeoutMs);
   const task=(async()=>{
    await page.setContent('<!doctype html><html lang="vi"><head><meta charset="utf-8"></head><body></body></html>');
    for(const content of scripts)await page.addScriptTag({content});
    return page.evaluate(async ({options,scale})=>{
     const canvas=window.TAPHOA_ORDER_PORTRAIT.renderCanvas(options,scale);
     try{
      const blob=await new Promise((resolve,reject)=>canvas.toBlob(b=>b?resolve(b):reject(Error('png_encode_failed')),'image/png'));
      if(blob.size<24||blob.size>15728640)throw Error('png_size_invalid');
      const decoded=await createImageBitmap(blob);
      try{if(decoded.width!==canvas.width||decoded.height!==canvas.height||decoded.width<1||decoded.height<1||decoded.width>20000||decoded.height>20000)throw Error('png_dimensions_invalid')}
      finally{decoded.close()}
      return await new Promise((resolve,reject)=>{const reader=new FileReader();reader.onerror=()=>reject(Error('png_read_failed'));reader.onload=()=>resolve(reader.result);reader.readAsDataURL(blob)});
     }finally{canvas.width=1;canvas.height=1}
    },{options,scale});
   })();
   const result=await Promise.race([task,new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('renderer_timeout')),timeoutMs)})]);
   if(typeof result!=='string'||!result.startsWith('data:image/png;base64,'))throw Error('png_type_invalid');
   return new Blob([Buffer.from(result.slice('data:image/png;base64,'.length),'base64')],{type:'image/png'});
  }finally{clearTimeout(timer);await context.close()}
 };
}
