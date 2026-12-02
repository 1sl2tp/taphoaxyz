// Candidate canonical renderer adapter. No new worker, scheduler, URL or credentials.
// Reuse the existing Web Canvas owner and shared immutable order projection.
// This needs a verified Chromium-capable host; never enable in a bare Edge runtime.
import {orderNoticePortraitOptions} from '../../src/core/order-notice-portrait-options.mjs';
import {createCanonicalPngRenderer} from './server-portrait-renderer.mjs';
import {validateRenderSnapshot} from './uploaded-worker.mjs';
export function createE7CanonicalRenderer({browser}){
 const canonical=createCanonicalPngRenderer({browser});
 return async (order,templateId)=>{
  if(templateId!=='print')throw Error('render_template_invalid');
  validateRenderSnapshot(order);
  const blob=await canonical({...orderNoticePortraitOptions(order,order.status),templateId},1.2);
  return new Uint8Array(await blob.arrayBuffer());
 };
}
