// Canonical order notice projection, shared by browser and isolated server renderer.
function orderNoticeTotals(order,items){
  const numeric=value=>Number(value);
  const present=value=>value!==null&&value!==undefined&&String(value).trim()!==''&&Number.isFinite(numeric(value));
  const quantity=(items||[]).reduce((total,item)=>total+(numeric(item.qty??item.sl)||0),0);
  const amount=(items||[]).reduce((total,item)=>
    total+(numeric(item.qty??item.sl)||0)*(numeric(item.unit_price??item.gia)||0),0);
  return {
    totalQty:present(order?.tongSL)?numeric(order.tongSL):quantity,
    totalPrice:present(order?.tongTien)?numeric(order.tongTien):amount
  };
}
export function orderNoticePortraitOptions(order,state){
    const items=Array.isArray(order.items)?order.items:[];
    if(!items.length||items.length>130)throw Error('order_png_items_invalid');
    const format=v=>(Number(v)||0).toLocaleString('vi-VN');
    const displayCode=String(order.displayCode||order.display_code||order.maDon||'').trim();
    const stamp=order.delivered_at||order.ngay||order.created_at;
    const stampText=stamp?new Date(stamp).toLocaleString('vi-VN',{timeZone:'Asia/Ho_Chi_Minh',hour:'2-digit',minute:'2-digit',day:'2-digit',month:'2-digit',year:'numeric',hourCycle:'h23'}):'';
    const mapped=items.map((item,i)=>{
      const qty=Number(item.qty??item.sl)||0;
      const price=Number(item.unit_price??item.gia)||0;
      return{
        index:i+1,name:String(item.product_name||item.tenSP||item.ten||item.product_id||''),
        note:String(item.note||item.ghiChu||'').trim(),
        qtyText:format(qty),priceText:format(price),totalText:format(qty*price)
      };
    });
    const totals=orderNoticeTotals(order,items);
    return {
      isDraft:state==='pending',orderId:displayCode,customer:String(order.tenKH||'Khách hàng'),
      time:stampText,items:mapped,lineCount:mapped.length,
      totalQty:totals.totalQty,
      totalPriceText:format(Math.sign(totals.totalPrice)*Math.round(Math.abs(totals.totalPrice)))
    };

}
