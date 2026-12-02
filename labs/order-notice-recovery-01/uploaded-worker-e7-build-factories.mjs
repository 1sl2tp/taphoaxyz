// Build-only adapter: do not fork the canonical browser geometry.
import {readFile,writeFile} from 'node:fs/promises';
const dir=new URL('./',import.meta.url);
function factory(source,name){
 const prefix='(function(){',suffix='})();';
 if(source.split(prefix).length!==2||!source.trimEnd().endsWith(suffix))throw Error('canonical wrapper changed');
 return source.trimEnd().slice(0,-suffix.length).replace(prefix,'export function '+name+'(window,document){')+'}\n';
}
export async function buildFactories(destination=dir){
 for(const [name,path] of [
  ['installOrderPortrait','../../src/fixed-ui-portrait-order.js'],
  ['installInvoiceTemplates','../../src/fixed-ui-invoice-templates.js']
 ]){
  const input=await readFile(new URL(path,dir),'utf8');
  await writeFile(new URL(name+'.generated.mjs',destination),factory(input,name));
 }
}
if(process.argv[1]&&new URL('file://'+process.argv[1]).href===import.meta.url)await buildFactories();
