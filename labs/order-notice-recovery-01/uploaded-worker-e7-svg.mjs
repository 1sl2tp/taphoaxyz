// E7 Edge-compatible Canvas subset. All invoice layout stays in the canonical
// renderCanvas function. This adapter only measures/paints glyphs and shapes.
// No HTML parsing, remote font fetch, business logic or global DOM mutation.
const f=n=>{if(!Number.isFinite(n)||Math.abs(n)>1000000)throw Error('geometry_invalid');return String(Math.round(n*1000)/1000);};
const point=(x,y)=>f(x)+' '+f(y);
const color=x=>{if(typeof x!=='string'||!/^#[0-9a-f]{6}$/i.test(x))throw Error('color_invalid');return x;};
export function createSvgCanvas(fonts){
 let w=300,h=150,operations=[],path=[],matrix=[1,0,0,1,0,0];
 const ctx={
  font:'600 12px Be Vietnam Pro',fillStyle:'#ffffff',strokeStyle:'#ffffff',lineWidth:1,textAlign:'left',textBaseline:'top',
  setTransform(...m){if(m.length!==6)throw Error('transform_invalid');m.forEach(f);matrix=m;},
  measureText(raw){
   const {font,size,text}=textStyle(this,raw);
   return {width:font.getAdvanceWidth(text,size,{kerning:true})};
  },
  fillRect(x,y,width,height){operations.push('<rect x="'+f(x)+'" y="'+f(y)+'" width="'+f(width)+'" height="'+f(height)+'" fill="'+color(this.fillStyle)+'"/>');},
  strokeRect(x,y,width,height){operations.push('<rect x="'+f(x)+'" y="'+f(y)+'" width="'+f(width)+'" height="'+f(height)+'" fill="none" stroke="'+color(this.strokeStyle)+'" stroke-width="'+f(this.lineWidth)+'"/>');},
  beginPath(){path=[];},moveTo(x,y){path.push('M'+point(x,y));},lineTo(x,y){path.push('L'+point(x,y));},
  quadraticCurveTo(x1,y1,x2,y2){path.push('Q'+point(x1,y1)+' '+point(x2,y2));},closePath(){path.push('Z');},
  fill(){operations.push('<path d="'+path.join(' ')+'" fill="'+color(this.fillStyle)+'"/>');},
  fillText(raw,x,y){
   const {font,size,text}=textStyle(this,raw);
   const width=font.getAdvanceWidth(text,size,{kerning:true});
   if(this.textAlign==='right')x-=width;else if(this.textAlign==='center')x-=width;else if(this.textAlign!=='left')throw Error('align_invalid');
   if(this.textBaseline!=='top')throw Error('baseline_invalid');
   const p=font.getPath(text,x,y+font.ascender/font.unitsPerEm*size,size,{kerning:true});
   const d=p.toPathData(3);
   if(!/^[MLCQZmlcqz0-9 .,+-]*$/.test(d))throw Error('glyph_path_invalid');
   operations.push('<path d="'+d+'" fill="'+color(this.fillStyle)+'"/>');
  }
 };
 function textStyle(ctx,raw){
  const m=/^(\d+) (\d+(?:\.\d+)?)px /.exec(ctx.font);
  if(!m)throw Error('font_style_invalid');
  const weight=Number(m[1]),size=Number(m[2]),font=fonts[weight>=775?800:weight>=675?700:600];
  const text=String(raw??'').normalize('NFC');
  if(!font||size<1||size>40||text.length>4000||Array.from(text).some(c=>!font.charToGlyphIndex(c)&&c!==' '))throw Error('glyph_unavailable');
  return {font,size,text};
 }
 return {
  get width(){return w;},set width(v){w=v;operations=[];},
  get height(){return h;},set height(v){h=v;operations=[];},
  getContext(type){if(type!=='2d')throw Error('canvas_context');return ctx;},
  toSvg(){
   if(!Number.isInteger(w)||!Number.isInteger(h)||w!==528||h<1||h>19500)throw Error('canvas_bounds');
   const svg='<svg xmlns="http://www.w3.org/2000/svg" width="'+w+'" height="'+h+'" viewBox="0 0 '+w+' '+h+'"><g transform="matrix('+matrix.map(f).join(' ')+')">'+operations.join('')+'</g></svg>';
   if(svg.length>8*1024*1024)throw Error('svg_limit');
   return svg;
  }
 };
}
