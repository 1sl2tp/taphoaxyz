// Build/test only. Resolve pinned packages locally; stage all assets for the
// existing Edge host without network calls during actual rendering.
import {readFile,writeFile,mkdir,copyFile} from 'node:fs/promises';
import {createRequire} from 'node:module';
import {buildFactories} from './uploaded-worker-e7-build-factories.mjs';
const require=createRequire(import.meta.url),out=new URL('./.e7-edge-bundle/',import.meta.url);
await mkdir(out,{recursive:true});
await buildFactories(out);
for(const [src,dest] of [
 ['uploaded-worker-edge.ts','index.ts'],['uploaded-worker.mjs','worker.mjs'],
 ['uploaded-worker-e7-edge-renderer.ts','uploaded-worker-e7-edge-renderer.ts'],
 ['uploaded-worker-e7-svg.mjs','uploaded-worker-e7-svg.mjs'],
 ['uploaded-worker-e7-edge-renderer.test.ts','renderer.test.ts'],
 ['../../src/core/order-notice-portrait-options.mjs','order-notice-portrait-options.mjs']
])await copyFile(new URL(src,import.meta.url),new URL(dest,out));
await copyFile(require.resolve('@resvg/resvg-wasm/index_bg.wasm'),new URL('renderer.wasm',out));
for(const [weight,label] of [[600,'600SemiBold'],[700,'700Bold'],[800,'800ExtraBold']]){
 const path='@expo-google-fonts/be-vietnam-pro/'+label+'/BeVietnamPro_'+label+'.ttf';
 await copyFile(require.resolve(path),new URL('font-'+weight+'.ttf',out));
}
await writeFile(new URL('deno.json',out),JSON.stringify({nodeModulesDir:'auto'},null,2));
