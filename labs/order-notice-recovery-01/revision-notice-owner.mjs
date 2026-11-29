// E6c isolated integration adapter. Only injected, authorized API owners.
// Never fall back to order-only lookup when an exact automatic request fails.
import {finishOrderNoticeImage} from '../../src/core/order-notice-finish.mjs';
import {orderNoticePortraitOptions} from '../../src/core/order-notice-portrait-options.mjs';
import {verifyRevisionTicket} from './revision-ticket-contract.mjs';
export function createRevisionNoticeOwner({client,renderPng,ownerCurrent,wait}){
 const active=new Map();
 const guard=()=>{if(!ownerCurrent())throw Error('session_changed')};
 async function send({proof,templateId}){
  guard();
  if(!proof||!['customer','staff'].includes(proof.recipient)||!proof.command_id||!proof.order_id||!proof.revision||!proof.message_id||!proof.conversation_id)throw Error('exact_proof_required');
  if(!['print','minimal','navy','sage'].includes(templateId))throw Error('template_unverified');
  const request={p_order:proof.order_id,p_command:proof.command_id,p_recipient:proof.recipient};
  const res=await client.rpc('taphoa_exact_notice_ticket',request);guard();
  if(res.error)throw res.error;
  const ticket=verifyRevisionTicket(proof,res.data);
  if(!ticket.order||String(ticket.order.id)!==proof.order_id||!['done','delivered'].includes(ticket.order.status))throw Error('snapshot_unverified');
  const blob=await renderPng({...orderNoticePortraitOptions(ticket.order,ticket.order.status),templateId});guard();
  const b=new Uint8Array(await blob.slice(0,24).arrayBuffer());guard();
  if(blob.type!=='image/png'||blob.size<24||blob.size>15728640||[137,80,78,71,13,10,26,10].some((v,i)=>v!==b[i])||String.fromCharCode(...b.slice(12,16))!=='IHDR')throw Error('invalid_png');
  const d=new DataView(b.buffer),width=d.getUint32(16),height=d.getUint32(20);
  if(width<1||height<1||width>20000||height>20000)throw Error('invalid_dimensions');
  // Reuse the existing no-overwrite, byte-reconciliation and bounded retry owner,
  // replacing only the attach transport with the exact revision RPC.
  const exactClient={storage:client.storage,rpc:async(_name,args)=>{
   guard();
   const r=await client.rpc('taphoa_exact_notice_attach',{...request,p_revision:proof.revision,p_asset:args.p_asset_id,p_size:args.p_size_bytes,p_width:args.p_width_px,p_height:args.p_height_px});
   guard();
   if(!r.error&&(r.data?.revision!==proof.revision||r.data?.command_id!==proof.command_id||r.data?.asset_id!==ticket.asset_id||r.data?.message_id!==proof.message_id))throw Error('revision_ack_unverified');
   return r;
  }};
  return finishOrderNoticeImage({client:exactClient,ticket,blob,width,height,orderId:proof.order_id,staffCommandId:proof.recipient==='staff'?proof.command_id:null,ownerCurrent,wait});
 }
 return {send(input){
  const p=input?.proof;
  if(!p)return Promise.reject(Error('exact_proof_required'));
  const key=JSON.stringify([p.order_id,p.command_id,p.revision,p.recipient,p.message_id,p.conversation_id,input.templateId]);
  if(active.has(key))return active.get(key);
  const task=send(input).finally(()=>active.delete(key));active.set(key,task);return task;
 }};
}
