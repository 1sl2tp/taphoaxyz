const num=value=>Number.isFinite(Number(value))?Number(value):0;
const customerId=value=>{const id=String(value??'').trim();return !id||id==='le'?null:id;};

export function orderRpcPayload(payload={}) {
  return {
    customer_id:customerId(payload.maKH??payload.customer_id),
    status:String(payload.status||'pending'),
    note:String(payload.ghiChu||payload.note||''),
    edit_order_id:String(payload.editOrderId||payload.edit_order_id||''),
    ...(payload.refreshCostSnapshot===true?{refresh_cost_snapshot:true}:{}),
    items:(payload.items||[]).map((item,index)=>({
      product_id:String(item.maSP||item.product_id||''),
      qty:num(item.sl??item.qty),
      unit_price:num(item.gia??item.unit_price),
      line_no:Math.max(0,Math.trunc(num(item.lineNo??item.line_no??index+1))),
      note:String(item.ghiChu||item.note||'')
    }))
  };
}

function defaultIdFactory(){
  if(globalThis.crypto?.randomUUID)return globalThis.crypto.randomUUID();
  return `cmd-${Date.now()}-${Math.random().toString(36).slice(2)}`;
}

export function createBusinessService({gateway,idFactory=defaultIdFactory,noticeCommand=null}={}) {
  if(!gateway?.rpc)throw new Error('gateway.rpc is required');
  const commandId=()=>String(idFactory());
  return {
    bootstrap:()=>gateway.rpc('taphoa_app_bootstrap',{}),
    meta:()=>gateway.rpc('taphoa_app_meta',{}),
    domains:domains=>gateway.rpc('taphoa_app_domains',{p_domains:[...new Set((domains||[]).map(String))]}),
    orderDetail:id=>gateway.rpc('taphoa_order_detail',{p_order_id:String(id||'')}),
    manualShareOrder:(id,requestId)=>gateway.rpc('taphoa_manual_send_saved_order',{
      p_order_id:String(id||''),p_request_id:String(requestId||'')
    }),
    manualShareDebt:(id,requestId)=>gateway.rpc('taphoa_manual_send_customer_debt',{
      p_customer_id:String(id||''),p_request_id:String(requestId||'')
    }),
    debtCycles:()=>gateway.rpc('taphoa_debt_cycles',{}),
    orderCycles:()=>gateway.rpc('taphoa_order_cycles_view',{}),
    debtLedger:(maKH,{beforeAt=null,beforeId=null,limit=50}={})=>gateway.rpc('taphoa_debt_ledger_page',{
      p_customer_id:String(maKH||''),p_before_at:beforeAt||null,p_before_id:beforeId??null,p_limit:Math.max(1,Math.min(100,num(limit)||50))
    }),
    saveOrder:async payload=>{
      const id=commandId();
      if(noticeCommand){const result=await noticeCommand('save_order',id,{p_order:orderRpcPayload(payload)});return {...result,staff_notice_command_id:id};}
      const result=await gateway.rpc('taphoa_save_order',{p_order:orderRpcPayload(payload),p_command_id:id});
      return {...result,staff_notice_command_id:id};
    },
    // Single atomic server command. Never send two client saveOrder calls:
    // they could duplicate an order after a partial network failure.
    splitPendingOrder:async ({orderId,selectedCodes,expectedItems,targetStatus})=>{
      const command=commandId();
      if(noticeCommand)return noticeCommand('split_pending_order',command,{
        p_order_id:String(orderId||''),p_selected_codes:(selectedCodes||[]).map(String),
        p_expected_items:orderRpcPayload({items:expectedItems}).items,p_target_status:targetStatus==='delivered'?'delivered':'pending'
      });
      return gateway.rpc('taphoa_split_pending_order',{
        p_order_id:String(orderId||''),
        p_selected_codes:(selectedCodes||[]).map(String),
        p_expected_items:orderRpcPayload({items:expectedItems}).items,
        p_target_status:targetStatus==='delivered'?'delivered':'pending',
        p_command_id:command
      });
    },
    deliverOrder:async id=>{
      const command=commandId();
      if(noticeCommand){const result=await noticeCommand('deliver_order',command,{p_order_id:String(id||'')});return {...result,staff_notice_command_id:command};}
      const result=await gateway.rpc('taphoa_deliver_order',{p_order_id:String(id||''),p_command_id:command});
      return {...result,staff_notice_command_id:command};
    },
    reverseOrder:(id,reason='Hoàn đơn')=>gateway.rpc('taphoa_reverse_order',{p_order_id:String(id||''),p_reason:String(reason||'Hoàn đơn'),p_command_id:commandId()}),
    deletePending:id=>gateway.rpc('taphoa_delete_pending_order',{p_order_id:String(id||''),p_command_id:commandId()}),
    batchOrders:(action,ids)=>gateway.rpc('taphoa_batch_orders',{p_action:String(action||''),p_ids:(ids||[]).map(String),p_command_id:commandId()}),
    stockCheckLinks:customerId=>gateway.rpc('taphoa_stock_check_links_for_customer',{p_customer_id:String(customerId||'')}),
    // SPEC-DEBT-FAIL-CLOSED-TYPE-20261101: invalid types and monetary
    // values must never silently turn into an extra customer debt charge.
    debtTransaction:async(maKH,type,amount,note='')=>{
      const entryType=type==='thu_tien'?'collection':type==='ghi_no'?'payment':null;
      if(!entryType)throw new Error('invalid_debt_transaction_type');
      const exactAmount=Number(amount);
      if(!Number.isFinite(exactAmount)||!Number.isSafeInteger(exactAmount)||exactAmount<=0)
        throw new Error('invalid_debt_amount');
      const id=commandId();
      const result=await gateway.rpc('taphoa_debt_transaction',{
        p_customer_id:String(maKH||''),p_type:entryType,
        p_amount:exactAmount,p_note:String(note||''),p_command_id:id
      });
      // The same id links the committed debt transaction to its optional Chat PNG.
      // notice_sent is computed server-side from customer/event consent; callers
      // must not upload a receipt when there was no actual Chat notification.
      return {...result,notice_command_id:id};
    },
    createCustomer:name=>gateway.rpc('taphoa_admin_create_customer',{
      p_display_name:String(name||'').trim()
    }),
    productMediaCandidates:(query,limit=150)=>gateway.rpc('taphoa_product_media_candidates',{
      p_query:String(query||''),p_limit:Math.max(1,Math.min(200,Math.trunc(num(limit)||150)))
    }),
    marketSearch:(query,limit=60,source='',offset=0)=>gateway.rpc('taphoa_market_search',{
      p_query:String(query||''),
      p_limit:Math.max(1,Math.min(120,Math.trunc(num(limit)||60))),
      p_source:String(source||''),
      p_offset:Math.max(0,Math.trunc(num(offset)||0))
    }),
    setProductMedia:(productCode,canonicalProductId)=>gateway.rpc('taphoa_set_product_media',{
      p_product_code:String(productCode||''),p_canonical_product_id:String(canonicalProductId||'')
    }),
    setProductMediaCompare:(productCode,kind,unitsPerCarton=null)=>gateway.rpc('taphoa_set_product_media_compare',{
      p_product_code:String(productCode||''),p_kind:String(kind||''),p_units_per_carton:unitsPerCarton===null?null:num(unitsPerCarton)
    }),
    setProductMediaOwnQc:(productCode,unitsPerCarton)=>gateway.rpc('taphoa_set_product_media_own_qc',{
      p_product_code:String(productCode||''),p_units_per_carton:num(unitsPerCarton)
    }),
    clearProductMedia:productCode=>gateway.rpc('taphoa_clear_product_media',{
      p_product_code:String(productCode||'')
    })
  };
}