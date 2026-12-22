'use strict'
const all=s=>Array.from(document.querySelectorAll(s)).filter(el=>!el.closest(".retiring")),$=s=>all(s)[0]
const root=document.documentElement,main=$('main'),scape=$('#scape'),lens=$('#lens')
const motionMedia=matchMedia('(prefers-reduced-motion:reduce)'),opacityMedia=matchMedia('(prefers-reduced-transparency:reduce)')
let reduced=motionMedia.matches,opaque=opacityMedia.matches,dark=matchMedia('(prefers-color-scheme:dark)').matches
let W,H,unit,X,Y,PW,PH,ratio,mouse=[.6,.14]
let slab=[0,0,0,0,0,0,0]
const clamp=(v,a=0,b=1)=>Math.max(a,Math.min(b,v))
function ease(v){v=clamp(v);return v*v*(3-2*v)}
function spring(s,r=.62,d=.8){
 const t=Math.max(s,0)*2*Math.PI/r,f=Math.sqrt(1-d*d)
 return 1-Math.exp(-d*t)*(Math.cos(f*t)+d/f*Math.sin(f*t))
}
// A surface of fine parallel ridges. Draw it once, then sample it optically.
function landscape(){
 const c=scape.getContext('2d')
 c.setTransform(scape.width/1440,0,0,scape.height/940,0,0)
 const grad=(colors,x=0,y=0,x2=0,y2=940)=>{
  const g=c.createLinearGradient(x,y,x2,y2)
  colors.forEach((v,i)=>g.addColorStop(i/(colors.length-1),v))
  return g
 }
 c.fillStyle=grad(['#a2babb','#e2ebe8','#e3e8e4','#a4c0bc'],0,100,1430,640)
 c.fillRect(0,0,1440,940)
 function fold(base,slope,amp,offset,tilt,colors,depth){
  const line=(j)=>{
   c.beginPath()
   for(let x=-10;x<=1460;x+=8){
    const p=x/1440,t=(p+offset+j*tilt)
    const y=base+slope*p+amp*Math.sin(t*5.2)+52*Math.cos(t*9.2)+depth*j
    c.lineTo(x,y)
   }
  }
  line(0);c.lineTo(1460,1150);c.lineTo(-10,1150);c.closePath()
  c.fillStyle=grad(colors,0,0,1440,0);c.fill()
  for(let i=0;i<310;i++){
   const j=i/310
   line(j)
   c.lineWidth=2.4;c.strokeStyle='rgba(5,38,42,'+(.15*(1-j)**1.5)+')';c.stroke()
   line(j+.0019)
   c.lineWidth=i===0?2:1.15;c.strokeStyle='rgba(244,255,255,'+(.62*(1-j)**2+.02)+')';c.stroke()
  }
 }
 fold(490,-190,228,.35,-.12,['#729597','#c5d5d1','#edf6f0','#91a9a3','#517578'],530)
 fold(294,120,228,-.07,.07,['#f2faf8','#92acad','#344f53','#b6cfc7','#e2eeea'],520)
 fold(480,200,190,-.15,-.07,['#416469','#102c34','#587477','#dbe7df','#7b9a98'],420)
 fold(955,-410,170,-.02,.056,['#a1bcb2','#94b4ab','#456569','#113335','#284b4c'],490)
 fold(892,-24,165,.64,.055,['#0e2e38','#26464e','#4c6b6c','#122428','#0d2227'],380)
 const pixels=c.getImageData(0,0,scape.width,scape.height),a=pixels.data
 let z=29
 for(let i=0;i<a.length;i+=4){
  z=(Math.imul(1664525,z)+1013904223)>>>0
  const noise=(z/4294967296-.5)*9
  for(let j=0;j<3;j++)a[i+j]=(dark?.32:1)*a[i+j]+noise
 }
 c.putImageData(pixels,0,0)
}
const fragment=`#version 300 es
precision highp float;
uniform sampler2D surface;
uniform vec2 viewport,pointer,center,extent;
uniform float radius,neck,opacity,night,solid,density;
out vec4 result;
float shape(vec2 p){
 vec2 q=abs(p-center)-extent+radius;
 float d=length(max(q,0.))+min(max(q.x,q.y),0.)-radius;
 if(neck>0.){
  float y=max(0.,p.y-27.);
  float edge=length(vec2(max(abs(p.x-center.x)-52.,0.),y+32.))-32.;
  float t=max(neck-abs(d-edge),0.)/neck;
  d=min(d,edge)-t*t*neck*.25;
  d=max(27.-p.y,d);
 }
 return d;
}
vec3 readAt(vec2 p,float lod){
 return textureLod(surface,p/viewport,lod).rgb;
}
void main(){
 vec2 p=vec2(gl_FragCoord.x/density,viewport.y-gl_FragCoord.y/density);
 float d=shape(p);
 if(d>1.){
   float shadow=exp(-max(0.,shape(p-vec2(0.,18.)))*.036)*.215;
   result=vec4(0.,.07,.10,shadow*opacity);
   return;
 }
 vec2 normal=normalize(vec2(shape(p+vec2(1,0))-d,shape(p+vec2(0,1))-d)+.00001);
 float bevel=1.-smoothstep(-.5,18.,-d);
 float rim=exp(-abs(d+1.45)*1.4);
 float lip=exp(-abs(d+4.5)*.56);
 vec2 light=normalize(pointer*viewport-p+.01);
 float shine=pow(abs(dot(light,normal)),9.);
 float glint=pow(abs(dot(normal,vec2(.46,-.888))),5.);
 float drop=1.-smoothstep(29.,92.,extent.y);
 vec2 shift=normal*(bevel*bevel*(32.+42.*shine)+drop*12.)+(p-center)*.038;
 vec2 uv=p-shift;
 float lod=mix(4.3,.8,bevel);
 vec2 fringe=normal*(bevel*2.2);
 vec3 glass=vec3(readAt(uv+fringe,lod).r,readAt(uv,lod).g,readAt(uv-fringe,lod).b);
 vec3 ink=mix(vec3(.98,.992,1.),vec3(.082,.099,.115),night);
 float glow=exp(-length(p-pointer*viewport)*.003);
 float frost=mix(.72,.63,night)-.56*bevel-.30*drop*(1.-bevel);
 vec3 color=mix(glass,ink,frost);
 color+=.028*glow+.018*dot(normal,light)*bevel;
 color+=bevel*(shine*.156+glint*.09-.137)+rim*(.19+.59*shine+.46*glint)+lip*.095;
 color-=.09*exp(-abs(d+6.)*.65);
 color+=vec3(-.26,-.075,.035)*drop*(1.-rim);
 color=mix(color,ink,solid);
 result=vec4(color,(1.-smoothstep(-.6,.7,d))*opacity);
}`
let gl,loc={}
function optics(){
 try{
 gl=lens.getContext('webgl2',{alpha:true,antialias:false,premultipliedAlpha:false,preserveDrawingBuffer:true})
 if(!gl)return
 const program=gl.createProgram()
 function shader(type,source){
  const s=gl.createShader(type);gl.shaderSource(s,source);gl.compileShader(s)
  if(!gl.getShaderParameter(s,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(s))
  gl.attachShader(program,s)
 }
 shader(gl.VERTEX_SHADER,`#version 300 es
 void main(){vec2 pos=vec2((gl_VertexID<<1)&2,gl_VertexID&2);gl_Position=vec4(pos*2.-1.,0.,1.);}`)
 shader(gl.FRAGMENT_SHADER,fragment)
 gl.linkProgram(program)
 if(!gl.getProgramParameter(program,gl.LINK_STATUS))throw Error(gl.getProgramInfoLog(program))
 gl.useProgram(program)
 for(const n of 'viewport pointer center extent radius neck opacity night solid density'.split(' '))loc[n]=gl.getUniformLocation(program,n)
 gl.bindTexture(gl.TEXTURE_2D,gl.createTexture())
 gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_MIN_FILTER,gl.LINEAR_MIPMAP_LINEAR)
 gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_S,gl.CLAMP_TO_EDGE)
 gl.texParameteri(gl.TEXTURE_2D,gl.TEXTURE_WRAP_T,gl.CLAMP_TO_EDGE)
 }catch(error){console.warn(error);gl=null}
}
function texture(){
 root.dataset.landscape=String(dark)
 landscape()
 if(!gl)return
 gl.viewport(0,0,lens.width,lens.height)
 gl.texImage2D(gl.TEXTURE_2D,0,gl.RGBA,gl.RGBA,gl.UNSIGNED_BYTE,scape)
 gl.generateMipmap(gl.TEXTURE_2D)
}
function drawLens(x,y,w,h,r,opacity=1,neck=0){
 slab=[x,y,w,h,r,opacity,neck]
 if(!gl){
  const el=$('#fallback');el.hidden=false
  Object.assign(el.style,{left:x-w/2+'px',top:y-h/2+'px',width:w+'px',height:h+'px',borderRadius:r+'px',opacity})
  return
 }
 gl.disable(gl.SCISSOR_TEST);gl.clearColor(0,0,0,0);gl.clear(gl.COLOR_BUFFER_BIT)
 if(opacity<=0)return
 gl.enable(gl.SCISSOR_TEST)
 gl.scissor(Math.floor((x-w/2-140)*ratio),Math.floor((H-y-h/2-160)*ratio),Math.ceil((w+280)*ratio),Math.ceil((h+300)*ratio))
 gl.uniform2f(loc.viewport,W,H);gl.uniform2f(loc.pointer,...mouse)
 gl.uniform2f(loc.center,x,y);gl.uniform2f(loc.extent,w/2,h/2)
 gl.uniform1f(loc.radius,r);gl.uniform1f(loc.neck,neck)
 gl.uniform1f(loc.night,+dark);gl.uniform1f(loc.opacity,opacity);gl.uniform1f(loc.solid,+opaque)
 gl.uniform1f(loc.density,ratio);gl.drawArrays(gl.TRIANGLES,0,3)
}
function measure(){
 W=innerWidth;H=innerHeight;ratio=Math.min(1.5,devicePixelRatio,2600/W)
 unit=Math.min(1,(W-32)/864,(H-112)/554);PW=864*unit;PH=554*unit
 X=W/2;Y=H/2-9
 root.style.setProperty('--scale',unit)
 for(const c of [scape,lens]){c.width=Math.round(W*ratio);c.height=Math.round(H*ratio)}
 texture()
}
optics();measure()
