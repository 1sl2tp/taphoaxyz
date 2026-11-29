import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {readFileSync} from 'node:fs';
const bridge=readFileSync(new URL('../src/fixed-production-bridge.js',import.meta.url),'utf8');
assert.match(bridge,/import \{orderNoticePortraitOptions\} from '\.\/core\/order-notice-portrait-options\.mjs'/);
const projection=readFileSync(new URL('../src/core/order-notice-portrait-options.mjs',import.meta.url),'utf8');
const ctx=vm.createContext({Number,String,Math});
vm.runInContext(projection.replace('export function orderNoticePortraitOptions','function orderNoticePortraitOptions')+'globalThis.calc=orderNoticeTotals;',ctx);
const calc=ctx.calc;
const items=[
 {qty:1.5,unit_price:1000.5},
 {sl:2.25,gia:200.5}
];
test('portrait totals are summed from numeric line quantities, not formatted text',()=>{
 const r=calc({},items);
 assert.equal(r.totalQty,3.75);
 assert.equal(r.totalPrice,1951.875);
 assert.equal(Math.round(r.totalPrice),1952);
});
test('missing and null top-level totals fall back to line totals, not false zero',()=>{
 for(const value of [undefined,null,'']){
  const r=calc({tongSL:value,tongTien:value},items);
  assert.equal(r.totalQty,3.75);
  assert.equal(r.totalPrice,1951.875);
 }
});
test('valid authoritative totals take precedence; explicitly zero means zero',()=>{
 assert.equal(calc({tongSL:9,tongTien:15000},items).totalQty,9);
 assert.equal(calc({tongSL:9,tongTien:15000},items).totalPrice,15000);
 assert.equal(calc({tongSL:0,tongTien:0},items).totalPrice,0);
});
test('portrait still preserves precise line amounts but rounds displayed grand total only',()=>{
 assert.match(projection,/totalText:format\(qty\*price\)/);
 assert.match(projection,/totalQty:totals\.totalQty/);
 assert.match(projection,/totalPriceText:format\(Math\.sign\(totals\.totalPrice\)\*Math\.round\(Math\.abs\(totals\.totalPrice\)\)\)/);
 assert.doesNotMatch(projection,/Number\(String\(x\.qtyText\)\.replace\(/);
});
