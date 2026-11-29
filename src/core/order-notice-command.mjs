// Optional server order-notice owner. Disabled until independent service is live.
// Never retry via the legacy mutation when a server command response is uncertain.
const templates=new Set(['print','minimal','navy','sage']);
const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export function createNoticeCommand({gateway,enabled=()=>false,selectedTemplate=()=>null}){
 return async function route(operation,command,args){
  if(!enabled())return gateway.rpc('taphoa_'+operation,{...args,p_command_id:command});
  const template=selectedTemplate();
  if(!templates.has(template)||!uuid.test(command))throw Error('notice_command_invalid');
  const p_args=operation==='save_order'?{order:args.p_order}:operation==='deliver_order'?{order_id:args.p_order_id}:{
   order_id:args.p_order_id,selected_codes:args.p_selected_codes,expected_items:args.p_expected_items,target_status:args.p_target_status
  };
  // No fallback, including timeout/ambiguous response: only original command ID can reconcile.
  return gateway.rpc('taphoa_notice_order_command',{p_operation:operation,p_command:command,p_template:template,p_args});
 };
}
export function serviceOwnsNotice(result,target,eventId){
 if(!uuid.test(String(eventId||''))||result?.ok!==true||result.service_notice_event_id!==eventId||!Array.isArray(result.service_notice_owners)
 ||result.service_notice_jobs!==result.service_notice_owners.length)return false;
 const owners=result.service_notice_owners;
 if(owners.some(o=>!uuid.test(String(o?.message_id||''))||!['customer','staff'].includes(o.target))
 ||new Set(owners.map(o=>o.message_id)).size!==owners.length||new Set(owners.map(o=>o.target)).size!==owners.length)return false;
 return owners.some(o=>o.target===target);
}
