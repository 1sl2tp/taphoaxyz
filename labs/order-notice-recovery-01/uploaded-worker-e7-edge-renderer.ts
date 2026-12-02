// Same canonical layout in a Deno-compatible WASM rasterizer. Assets are
// loaded locally by the host (not fetched over the network on a live job).
import opentype from 'npm:opentype.js@1.3.4';
import {initWasm,Resvg} from 'npm:@resvg/resvg-wasm@2.6.2';
import {createSvgCanvas} from './uploaded-worker-e7-svg.mjs';
import {installOrderPortrait} from './installOrderPortrait.generated.mjs';
import {installInvoiceTemplates} from './installInvoiceTemplates.generated.mjs';
import {orderNoticePortraitOptions} from './order-notice-portrait-options.mjs';
import {validateRenderSnapshot,verifyUploadedPng} from './worker.mjs';
let initialization;
export function createEdgeRenderer(loadAssets){
 return async (order,templateId)=>{
  validateRenderSnapshot(order);
  if(templateId!=='print')throw Error('render_template_invalid');
  initialization??=(async()=>{
   const a=await loadAssets();
   const fonts={};
   for(const weight of [600,700,800]){
    const b=a.fonts[weight];if(!(b instanceof Uint8Array)||b.length>500000)throw Error('font_asset_invalid');
    fonts[weight]=opentype.parse(b.buffer.slice(b.byteOffset,b.byteOffset+b.byteLength));
   }
   await initWasm(a.wasm);
   return fonts;
  })();
  const fonts=await initialization;
  const win={},doc={readyState:'loading',addEventListener(){},createElement(tag){if(tag!=='canvas')throw Error('noncanvas_dom');return createSvgCanvas(fonts);}};
  installInvoiceTemplates(win,doc);installOrderPortrait(win,doc);
  const opts={...orderNoticePortraitOptions(order,order.status),templateId};
  const paper=win.TAPHOA_ORDER_PORTRAIT.renderCanvas(opts,1.2);
  const engine=new Resvg(paper.toSvg(),{font:{loadSystemFonts:false}});
  let raster;
  try{
   raster=engine.render();
   const bytes=new Uint8Array(raster.asPng());
   const p=verifyUploadedPng(bytes,bytes.length);
   if(p.width!==paper.width||p.height!==paper.height)throw Error('png_geometry_mismatch');
   return bytes;
  }finally{raster?.free?.();engine.free?.();}
 };
}
