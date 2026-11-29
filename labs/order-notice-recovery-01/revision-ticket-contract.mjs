// Isolated candidate only: an exact server-issued ticket is mandatory.
// The legacy customer order-only RPC cannot provide this contract. Do not
// wire this adapter until the server derives the proof from the command log.
import {finishOrderNoticeImage} from '../../src/core/order-notice-finish.mjs';
export function verifyRevisionTicket(expected,ticket){
  if(!expected||!ticket||ticket.ok!==true)throw Error('notice_ticket_missing');
  if(expected.recipient!=='customer'&&expected.recipient!=='staff')throw Error('notice_recipient_invalid');
  for(const key of ['order_id','command_id','revision','recipient','message_id','conversation_id']){
    if(typeof expected[key]!=='string'||!expected[key]||ticket[key]!==expected[key])
      throw Error('notice_identity_mismatch:'+key);
  }
  // Quiet staging deliberately has a separate lifecycle, no immediate Chat ACK.
  if(ticket.deferred||!ticket.asset_id||typeof ticket.storage_key!=='string'||
     !ticket.storage_key.endsWith('/'+ticket.asset_id))throw Error('notice_ticket_invalid');
  return ticket;
}
export async function finishExactRevision({expected,ticket,renderOriginal,client,ownerCurrent,wait}){
  verifyRevisionTicket(expected,ticket);
  if(!ownerCurrent())throw Error('session_changed');
  // renderOriginal must read the immutable committed command snapshot, not the
  // current order or an unverified snapshot supplied by the browser.
  const {blob,width,height}=await renderOriginal(expected.command_id,expected.revision);
  if(!ownerCurrent())throw Error('session_changed');
  return finishOrderNoticeImage({client,ticket,blob,width,height,orderId:expected.order_id,
    staffCommandId:expected.recipient==='staff'?expected.command_id:null,ownerCurrent,wait});
}
