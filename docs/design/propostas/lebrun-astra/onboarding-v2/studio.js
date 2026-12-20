'use strict'
const plane=$('#plane'),traces=$('#traces'),page=$('#page'),go=$('#go'),prev=$('#prev'),later=$('#later'),hint=$('#hint')
let phase='open',step=0,time=0,then=performance.now(),raf=0,jobs=[],slosh=0,stamp=0,scheduled=0,hold=false
let audio=null,sound=false
const icon=path=>'<svg class="symbol" viewBox="0 0 24 24" aria-hidden="true"><path d="'+path+'"/></svg>'
const check=icon('M5 12l5 5L20 7'),cursor='<svg class="cursor" aria-hidden="true"><use href="#pointer"/></svg>'
const originalNose=$('#nose').getAttribute('d')
const pause=t=>{for(const a of document.getAnimations())t?a.pause():a.play()}
function wake(nextFrame=false){
 if(!raf&&!document.hidden){if(!nextFrame)then=performance.now();raf=requestAnimationFrame(run)}
}
function run(t){
 raf=0
 const dt=clamp((t-then)/1000,0,.05);then=t;time+=dt
 if(phase==='open'||phase==='close')cinema(time)
 else if(phase==='page'){
  while(jobs.length&&time>=jobs[0][0])jobs.shift()[1]()
  if(step===2&&voiceLive)water(time)
  if(slosh)settleGlass(time)
 }
 if(download>=0&&download<1){
  download=Math.min(1,download+dt/4.8)
  if(step===2&&phase==='page')refreshDownload()
 }
 if(phase==='open'||phase==='close'||(phase==='page'&&(jobs.length||slosh||step===2&&voiceLive&&!reduced))||download>=0&&download<1)wake(true)
}
function after(delay,fn){jobs.push([time+delay,fn]);jobs.sort((a,b)=>a[0]-b[0]);wake()}
function tone(hz,vol=.032,len=.18,bend=1){
 if(!audio||!sound||document.hidden)return
 const t=audio.currentTime,osc=audio.createOscillator(),gain=audio.createGain()
 osc.frequency.setValueAtTime(hz,t);osc.frequency.exponentialRampToValueAtTime(hz*bend,t+len)
 gain.gain.setValueAtTime(.0001,t);gain.gain.exponentialRampToValueAtTime(vol,t+.013);gain.gain.exponentialRampToValueAtTime(.0001,t+len)
 osc.connect(gain).connect(audio.destination);osc.start(t);osc.stop(t+len)
}
function tween(el,frames,duration=450,easing='cubic-bezier(.15,.84,.24,1.06)',delay=0){
 if(!el||reduced)return
 return el.animate(frames,{duration,easing,delay,fill:'backwards'})
}
function notify(s){
 $('#message').textContent=s;$('#message').style.opacity='1'
 clearTimeout(stamp);stamp=setTimeout(()=>$('#message').style.opacity='0',1750)
}
document.addEventListener('visibilitychange',()=>{
 if(document.hidden){cancelAnimationFrame(raf);raf=0;pause(true);audio?.suspend()}
 else {pause(false);if(sound)audio?.resume();wake()}
})
function style(){
 root.classList.toggle('dark',dark);root.classList.toggle('opaque',opaque);root.classList.toggle('still',reduced)
 for(const [id,state] of [['theme',dark],['opaque',opaque],['still',reduced],['audio',sound]])$('#'+id).setAttribute('aria-pressed',state)
}
function preferences(){
 if(reduced){
  for(const a of document.getAnimations())if(a.effect.getTiming().iterations===1)a.finish()
  slosh=0
  const art=$('.welcome .exhibit')
  if(art)art.style.transform=''
 }
 style();if(root.dataset.landscape!==String(dark))texture()
 if(phase==='open'||phase==='close')land(phase==='close')
 else if(phase==='page'){if(step===2){water(time);wake()}drawLens(X,Y,PW,PH,43*unit)}
}
$('#theme').onclick=()=>{dark=!dark;preferences()}
$('#opaque').onclick=()=>{opaque=!opaque;preferences();notify(opaque?'Transparência reduzida':'Transparência ativada')}
$('#still').onclick=()=>{reduced=!reduced;preferences();notify(reduced?'Movimento reduzido':'Movimento ativado')}
$('#audio').onclick=()=>{sound=!sound;if(sound){audio??=new AudioContext();audio.resume();tone(620)}else audio?.suspend();style();notify(sound?'Som ativado':'Som desligado')}
motionMedia.onchange=e=>{reduced=e.matches;preferences()}
opacityMedia.onchange=e=>{opaque=e.matches;preferences()}
window.addEventListener('resize',()=>{measure();if(phase==='page')position();wake()})
let dragged=false
$('header').onpointerdown=e=>{
 if(e.target.closest('button')||phase!=='page')return
 const x=e.clientX-X,y=e.clientY-Y,el=e.currentTarget
 el.setPointerCapture(e.pointerId)
 el.onpointermove=p=>{
  dragged=true;X=clamp(p.clientX-x,PW/2+2,W-PW/2-2);Y=clamp(p.clientY-y,PH/2+32,H-PH/2-60);position()
 }
 el.onlostpointercapture=()=>{el.onpointermove=null;dragged=false}
}
function position(){
 main.style.left=X-432+'px';main.style.top=Y-277+'px'
 drawLens(X,Y,PW,PH,43*unit)
}
let hoverFrame=0
addEventListener('pointermove',e=>{
 if(reduced||document.hidden)return
 mouse=[e.clientX/W,e.clientY/H]
 if(phase!=='page'||dragged||hoverFrame)return
 hoverFrame=requestAnimationFrame(()=>{
  hoverFrame=0;if(phase!=='page')return
  if(!opaque)drawLens(...slab)
  const rect=go.getBoundingClientRect()
  go.style.setProperty('--mx',clamp((e.clientX-rect.left)/rect.width)*100+'%')
  const hero=$('.welcome .exhibit')
  if(hero)hero.style.transform='rotateY('+((mouse[0]-.5)*13)+'deg) rotateX('+((.5-mouse[1])*11)+'deg)'
 })
})
// A path in screen space. Its tangent leads the arrow into the docking turn.
function track(t){
 const land=ease((t-2.11)/.91),a=ease((t+.22)/1.54),coast=spring(t-.65,1.54,.76)
 return [X+(-W*.78*(1-a)+28*a)*(1-land)+Math.sin(land*Math.PI)*W*.097,
   (H*(.78-.31*a)+.05*H*Math.sin(a*6.28)-18*coast)*(1-land)+land*9]
}
$('#traces g').innerHTML=Array.from({length:7},(_,i)=>'<path opacity="'+(.18+i*.072)+'" stroke-width="'+(i===4?2.2:.73)+'"/>').join('')
function flight(t){
 const bend=spring(t-1.03,1.20,.72),angle=1.09-2.20*bend,length=159+68*bend
 const x=207+Math.cos(angle)*length,y=294+Math.sin(angle)*length
 // Expose the underside only as the ribbon turns past its crease.
 const crease=ease((t-1.05)/.29)
 $('#tail').style.opacity=crease
 const reach=1-crease
 $('#nose').setAttribute('d','M27 89C19 57 40 39 70 51L200 111Q237 128 203 149L179 163Q166 171 176 193L'+(229+69*reach)+' '+(290+135*reach)+'Q'+(247+64*reach)+' '+(326+125*reach)+' '+(265+18*reach)+' '+(324+144*reach)+'C'+(243+10*reach)+' '+(376+118*reach)+' '+(168+46*reach)+' '+(376+113*reach)+' '+(140+51*reach)+' '+(325+97*reach)+'L109 263Q102 249 90 259Q73 274 66 247Z')
 const cx=207+length*(.23+.53*Math.sin(Math.PI*bend)),cy=294+length*(.45-.90*bend)
 for(const p of all('.strand'))p.setAttribute('d','M207 294 Q'+cx+' '+cy+' '+x+' '+y)
 $('#streak').setAttribute('d','M185 265 Q'+(cx-28)+' '+(cy-36)+' '+(x-6)+' '+(y-40))
 $('#streak').style.opacity=ease((t-1.18)/.42)*.9
 $('#flash').setAttribute('gradientTransform','translate('+(-175+860*ease((t-1.41)/.91))+' 0)')
 const approach=ease(t/1.34),dock=ease((t-2.11)/.91),turn=spring(t-.87,1.67,.67)
 const [px,py]=track(t)
 const size=(1.36-.32*approach+.06*Math.sin(bend*Math.PI))*(1-dock)+.062*dock
 const spin=96-98*turn+24*Math.sin(dock*Math.PI)
 const yaw=31*Math.sin(approach*4.5)+24*bend-42*Math.sin(Math.PI*dock)
 const tilt=6-4*turn+12*Math.sin(t*4)
 $('#thickness').setAttribute('transform','translate('+(-yaw*.23)+' '+(7-tilt*.19)+')')
 plane.style.opacity=ease(t/.46)*(1-ease((t-2.91)/.12))
 plane.style.transform='translate3d('+(px-110)+'px,'+(py-110)+'px,0) perspective(770px) rotateY('+yaw+'deg) rotateX('+tilt+'deg) rotateZ('+spin+'deg) scale('+size+')'
 const fuel=(1-ease((t-.65)/.61))*ease(t/.39)+.65*ease((t-2.17)/.25)*(1-ease((t-2.77)/.25))
 traces.style.opacity=fuel
 if(fuel>0)all('#traces path').forEach((line,j)=>{
  let d=''
  for(let k=24;k>=1;k--){
   const [x,y]=track(Math.max(0,t-k*.023))
   d+=(d?'L':'M')+(x+(j-3)*k*.72)+' '+(y+(j-3)*k*.7)
  }
  line.setAttribute('d',d)
 })
}
function plop(){
 tween($('#impact'),[{transform:'scale(.14,.1)',opacity:0},{opacity:.85,offset:.21},{transform:'scale(1.6,1.45)',opacity:0}],530)
 tween($('#notch'),[{transform:'translateX(-50%) scale(1,1)'},{transform:'translateX(-50%) scale(1.1,1.2)'},{transform:'translateX(-50%)'}],360)
 tone(308,.034,.21,2.1)
}
function cinema(t){
 const out=phase==='close'
 if(reduced){
  const a=ease(t/.22),v=out?1-a:a
  drawLens(X,Y,PW,PH,43*unit,v);main.style.opacity=v
  if(t>=.22)land(out)
  return
 }
 if(!out&&t<3.08)flight(t)
 else plane.style.opacity=traces.style.opacity=0
 if(!out&&t<2.96)return
 if(!hold&&(!out||t>.94)){plop();hold=true}
 const u=out?1.37-t*1.18:t-2.96
 const pull=ease(u/.60),neck=53*(1-ease((u-.345)/.208))
 const s=spring(u-.57,.88,.83),q=spring(u-.57,.81,.85),radius=16+18*pull
 const y=6+95*pull
 const w=2*radius+(PW-2*radius)*s,h=2*radius+(PH-2*radius)*q
 drawLens(W/2+(X-W/2)*s,y+(Y-y)*q,w,h,radius+(43*unit-radius)*s,ease(u/.16),neck)
 const blend=ease((u-.82)/.42)
 main.style.opacity=blend;main.style.setProperty('--size',.92+.08*blend)
 if(out?u<=0:t>4.53)land(out)
}
function land(out){
 $('#nose').setAttribute('d',originalNose)
 plane.style.opacity=traces.style.opacity=0
 phase=out?'rest':'page';main.inert=out;main.style.opacity=out?0:1;main.style.setProperty('--size','1')
 if(out){drawLens(0,0,0,0,0,0);page.replaceChildren();$('#again').focus({preventScroll:true});return}
 position();show(0,true);go.focus({preventScroll:true})
}
function play(out=false){
 jobs=[];slosh=0;hold=false;time=0;main.inert=true
 if(!out){
  phase='open';$('#message').style.opacity=0
  X=W/2;Y=H/2-9;position();reset();show(0,true);main.style.opacity=0;drawLens(0,0,0,0,0,0)
  tone(98,.019,1.55,3.7)
 }
 phase=out?'close':'open';wake()
}
$('#close').onclick=()=>play(true);$('#again').onclick=()=>play()
addEventListener('click',e=>{
 if(phase==='open'&&!e.target.closest('aside')){e.stopPropagation();land(false)}
},true)
function settleGlass(t){
 const u=t-scheduled,z=Math.sin(u*14.2)*Math.exp(-u*6)
 drawLens(X,Y,PW+20*z,PH-19*z,43*unit+11*z)
 if(u>.83){slosh=0;position()}
}
function ripple(){
 if(reduced)return
 slosh=1;scheduled=time;wake()
}
let grants,voice,voiceLive,download=-1,muted,groups,role,provider,shortcut,tested,calculating
function reset(){
 drafts.clear();grants=new Set();voice=-1;voiceLive=false;download=-1;muted=false;role=0;tested=false;calculating=false
 groups=[['Jev 1.16','Gemini Decision 2'],['QuebraGalho','OpenAI','Anthropic'],['Apple Speech','OpenAI Speech-to-Text']]
 provider=new Set(['Apple Speech']);shortcut='Option+Space'
}
const copy=[
 ['welcome','Bem-vindo ao<br>Versailles.','Fale ou digite um pedido. O Versailles vê sua tela e age por você.','Começar'],
 ['permissions','Permissões','Você escolhe os acessos. Os três primeiros permitem ver a tela, agir e parar na hora.','Continuar'],
 ['voice','Sua voz.','Escolha como transformar fala em texto. Você também pode digitar.','Salvar voz','Pular por enquanto'],
 ['providers','Provedores<br>e chaves','Escolha quem decide, escreve e fala. Para decidir, use uma chave ou siga no modo local.','Continuar','Usar só modo local'],
 ['shortcut','Atalho','Pressione as teclas para experimentar como chamar e parar o Versailles.','Ir ao teste'],
 ['demo','Teste final','Veja a Dobra abrir a Calculadora e fazer uma conta. Tudo aqui é uma simulação local.','Concluir'],
 ['finish','Tudo pronto.','Chame o Versailles pelo atalho ou pela barra de menus.','Fechar']
]
function valid(){go.disabled=[false,![0,1,2].every(i=>grants.has(i)),voice<0,!groups[0].some(s=>provider.has(s)),!shortcut,tested!==true,false][step]}
function show(i,initial=false){
 const direction=i<step?-1:1
 document.querySelectorAll(".retiring").forEach(el=>el.remove())
 const previous=page.firstElementChild
 if(!initial&&!reduced&&previous){
  const bounds=page.getBoundingClientRect()
  const shell=document.createElement('div')
  shell.inert=true
  shell.setAttribute('aria-hidden','true')
  Object.assign(shell.style,{position:'absolute',overflow:'hidden',left:'32px',right:'32px',top:'75px',height:bounds.height/unit+'px',perspective:'1200px',pointerEvents:'none'})
  previous.style.top=-page.scrollTop+'px'
  shell.append(previous)
  shell.className='retiring';main.append(shell)
  const retreat=tween(previous,[{opacity:1,transform:'none'},{opacity:0,transform:'rotateY('+(-direction*16)+'deg) translateZ(-125px)'}],245,'cubic-bezier(.3,.65,.31,1)')
  retreat.finished.then(()=>shell.remove(),()=>shell.remove())
 }
 $('#message').style.opacity=0
 step=i;time=0;jobs=[];voiceLive=false;calculating=false
 const [name,title,detail,primary,skip]=copy[i]
 page.innerHTML='<div class="spread '+name+'"><div class="story"><h1 tabindex="-1">'+title+'</h1><p>'+detail+'</p></div><div class="exhibit"></div></div>'
 const story=$('.story'),art=$('.exhibit')
 page.scrollTop=0
 $('#go span').textContent=primary;later.textContent=skip||'';later.hidden=!skip;prev.hidden=i===0||i===6
 hint.innerHTML=i===0?'<kbd>esc</kbd><kbd>esc</kbd>&nbsp; para interromper':i===6?'Na barra de menus':i===5?'Teste simulado':''
 const n=i
 all('#progress i').forEach((dot,k)=>dot.className=(k<=n?'lit ':'')+(k===n?'here':''))
 $('#progress').setAttribute('aria-label','Etapa '+(n+1)+' de 7')
 ;[welcome,permissions,voices,directory,keys,demo,finish][i](story,art)
 valid()
 if(!initial){
  ripple();tone(355+40*i,.012,.11,.7)
  const spread=$('.spread')
  spread.animate([{opacity:0,transform:reduced?'none':'rotateY('+direction*13+'deg) translateZ(-96px) scale(.96)'},{opacity:1,transform:'none'}],{fill:'backwards',delay:reduced?0:110,duration:reduced?180:490,easing:'cubic-bezier(.2,.78,.24,1)'})
  tween($('#brand svg'),[{transform:'rotate(-23deg) scale(.84)'},{transform:'none'}])
  tween(go,[{transform:'scale(.88,1.12)'},{transform:'none'}])
  $('h1').focus({preventScroll:true})
 }
}
go.onclick=()=>step===6?play(true):show(step+1)
prev.onclick=()=>show(step-1)
later.onclick=()=>show(step+1)
function welcome(story,art){
 story.insertAdjacentHTML('beforeend','<small>Ações de risco sempre pedem confirmação.</small>')
 const day=(weekday,number)=>'<div class="date"><div>'+weekday+'</div><b>'+number+'</b></div>'
 art.innerHTML='<div class="calendar">'+day('SEX','19')+day('QUI','18')+'</div><div class="clock">'+'<i></i>'.repeat(60)+'<b class="hour"></b><b class="minute"></b></div><div class="command"><svg><use href="#dobra"/></svg>Mude para sexta, às 10h</div>'+cursor
 art.setAttribute('role','img');art.setAttribute('aria-label','O cursor muda a data de quinta para sexta, às dez horas.')
 all('.clock i').forEach((el,i)=>el.style.transform='rotate('+i*6+'deg)')
 const flip=$('.date:last-child'),hour=$('.hour'),arrow=$('.cursor')
 if(reduced){flip.hidden=true;hour.style.transform='rotate(120deg)';arrow.style.transform='translate(-62px,30px)';return}
 if(phase!=='page')return
 tween($('.calendar'),[{transform:'rotateY(-38deg) rotateZ(-8deg) translateZ(-70px)'},{transform:getComputedStyle($('.calendar')).transform}],900)
 arrow.style.transform='translate(-87px,34px)'
 tween(arrow,[{transform:'translate(-96px,42px) rotate(-16deg)'},{transform:'translate(2px,-4px)',offset:.49},{transform:'translate(2px,-4px) scale(.78)',offset:.56},{transform:'translate(-87px,34px)'}],1780,'ease-in-out')
 after(.92,()=>{
  tone(870,.019,.1,.74)
  const turn=tween(flip,[{transform:'rotateX(0)'},{transform:'rotateX(-90deg)',offset:.72},{transform:'rotateX(-163deg)'}],530)
  if(turn)turn.finished.then(()=>flip.hidden=true,()=>{});else flip.hidden=true
  hour.style.transform='rotate(120deg)'
  tween(hour,[{transform:'rotate(100deg)'},{transform:'rotate(120deg)'}],670)
  tween($('.minute'),[{transform:'rotate(-180deg)'},{transform:'rotate(180deg)'}],810)
  tween($('.clock'),[{transform:'translateY(7px) rotate(-8deg) scale(.92)'},{transform:'rotate(9deg)'}],670)
 })
}
const permissionData=[
 ['Acessibilidade','Ler campos e clicar em botões.','M4 7l8 2 8-2M12 9v5m-5 7 5-7 5 7M10 4a2 2 0 1 0 4 0 2 2 0 1 0-4 0'],
 ['Gravação de Tela','Ver o contexto do pedido.','M3 5h18v12H3zM8 20h8M12 17v3'],
 ['Monitoramento de Entrada','Detectar Esc, mouse e teclado.','M2 6h20v12H2zM6 10h1m4 0h1m4 0h1M8 14h8'],
 ['Microfone','Opcional · ouvir comandos.','M9 5a3 3 0 1 1 6 0v6a3 3 0 0 1-6 0ZM5 11a7 7 0 0 0 14 0M12 18v3'],
 ['Reconhecimento de Fala','Opcional · transcrever no Mac.','M4 10v4m4-8v12m4-15v18m4-14v10m4-7v4']
]
function permissions(story,art){
 story.insertAdjacentHTML('beforeend','<div class="rings"><svg viewBox="0 0 120 120" aria-hidden="true"></svg><strong></strong></div>')
 function dial(){
  $('.rings strong').innerHTML=grants.size+'<span> / 5</span>'
  $('.rings svg').innerHTML=permissionData.map((_,i)=>'<circle cx="60" cy="60" r="48" fill="none" transform="rotate('+i*72+' 60 60)" stroke="'+(grants.has(i)?'var(--blue)':'var(--rule)')+'" stroke-width="8" stroke-linecap="round" stroke-dasharray="49 255"/>').join('')
 }
 function paint(row,i){
  const [name,purpose,path]=permissionData[i],granted=grants.has(i)
  row.innerHTML='<div class="seal '+(granted?'granted':'')+'">'+(granted?check:icon(path))+'</div><div class="stretch"><b>'+name+'</b><small>'+purpose+'</small></div>'+(granted?'<b class="ok">Concedida</b>':'<button class="link" aria-label="Abrir Ajustes · '+name+'">Abrir Ajustes</button><button aria-label="Solicitar '+name+'">Solicitar</button>')
  row.querySelectorAll('button').forEach(b=>b.onclick=()=>{
   grants.add(i);paint(row,i);dial();valid();ripple()
   tone(495+grants.size*72,.026,.26,1.31)
   tween(row.querySelector('.seal'),[{transform:'scale(.35)',boxShadow:'0 0 0 25px #48d79955'},{transform:'scale(1.28)',offset:.6},{transform:'none',boxShadow:'0 0 0 0 #48d79900'}],510)
   tween($('.rings svg circle:nth-child('+(i+1)+')'),[{strokeDasharray:'0 305'},{strokeDasharray:'49 255'}],430)
   notify(name+' · acesso simulado')
   ;(row.nextElementSibling?.querySelector('button')||go).focus()
  })
 }
 dial()
 permissionData.forEach((_,i)=>{const el=document.createElement('div');el.className='row';art.append(el);paint(el,i)})
}
function water(t){
 const canvas=$('.aqua');if(!canvas)return
 const c=canvas.getContext('2d');c.clearRect(0,0,920,248)
 const h=voiceLive?72:20
 if(reduced)t=0
 const ink=c.createLinearGradient(0,0,920,0)
 ink.addColorStop(0,'#19c7df35');ink.addColorStop(.3,dark?'#9aeaff':'#0674fa');ink.addColorStop(.54,'#19afed');ink.addColorStop(.72,dark?'#468aff':'#2046cd');ink.addColorStop(1,'#13c3ef55')
 c.strokeStyle=ink;c.lineWidth=1.45
 for(let j=0;j<58;j++){
  c.beginPath()
  for(let x=0;x<=920;x+=4){
   const u=x/920,k=j/58,g=Math.sin(u*Math.PI)**1.6
   const y=121+g*(h*(.74*Math.sin(16*u-3*t+k*2.6)+.5*Math.cos(25*u+t*5+k*2))+(k-.5)*82)
   if(x===0)c.moveTo(x,y);else c.lineTo(x,y)
  }
  c.stroke()
 }
}
function refreshDownload(){
 if(!$('#package'))return
 const ready=download===1,loading=download>=0&&!ready
 const refocus=$('#package').contains(document.activeElement)
 if(loading&&$('#percent')){
  $('.bar').setAttribute('aria-valuenow',Math.floor(download*100))
  $('#percent').textContent=Math.floor(download*100)+'%';$('.bar i').style.width=(download*100)+'%';return
 }
 $('#package').innerHTML='<div class="stretch"><b>Parakeet Ultra</b>'+(loading?'<div class="bar" role="progressbar" aria-label="Download simulado do Parakeet" aria-valuenow="0"><i></i></div><small id="percent">0%</small>':'<small>'+(ready?'Pronto para usar':'Transcrição local · português')+'</small>')+'</div><button>'+(ready?(voice===1?'Selecionado':'Usar'):loading?'Cancelar':'Baixar (630 MB)')+'</button>'
 if(refocus)$('#package button').focus()
 $('#package button').onclick=()=>{
  if(ready){voice=1;voices($('.story'),$('.exhibit'));valid();$('#package button').focus();return}
  download=loading?-1:0;refreshDownload();$('#package button').focus();wake()
 }
}
function voices(story,art){
 if(!$('#listen')){
  story.insertAdjacentHTML('beforeend','<button id="listen"></button><small>Simulação local. Nenhum áudio é gravado ou enviado.</small>')
  $('#listen').onclick=()=>{
   if(!grants.has(3)){notify('Ative o microfone na etapa Permissões');return}
   voiceLive=!voiceLive;$('#listen').textContent=voiceLive?'Parar teste':'Experimentar a voz';water(0);wake()
  }
  $('#listen').textContent='Experimentar a voz'
 }
 const row=(i,name,desc)=>'<div class="row"><div class="stretch"><b>'+name+'</b><small>'+desc+'</small></div><button data-voice="'+i+'">'+(voice===i?'Selecionado':'Usar')+'</button></div>'
 art.innerHTML='<canvas class="aqua" width="920" height="248" aria-label="Onda de voz simulada"></canvas>'+row(0,'Apple Speech','No Mac · recomendado')+'<div class="row" id="package"></div>'+row(2,'Nuvem','Com sua chave de API')+'<div class="row"><div class="stretch">Modo silencioso</div><button class="toggle" aria-label="Modo silencioso" aria-pressed="'+muted+'"></button></div><small>Parakeet Ultra · FluidInference / Moondream / NVIDIA · CC BY 4.0</small>'
 all('[data-voice]').forEach(b=>b.onclick=()=>{voice=+b.dataset.voice;voices(story,art);valid();all('[data-voice]').find(k=>+k.dataset.voice===voice).focus();tone(570)})
 $('.toggle').onclick=e=>{muted=!muted;e.currentTarget.setAttribute('aria-pressed',muted)}
 refreshDownload();water(0)
}
const drafts=new Map()
const roles=['Decisão','Texto','Voz']
const grip='<svg viewBox="0 0 16 20">'+[4,10,16].map(y=>'<circle cx="5" cy="'+y+'" r="1.6"/><circle cx="11" cy="'+y+'" r="1.6"/>').join('')+'</svg>'
function directory(story,art){
 if(!$('.explain'))story.insertAdjacentHTML('beforeend','<small class="explain">Os provedores podem receber texto e imagens da tela. Aqui, toda chave e conexão é simulada.</small>')
 const list=groups[role]
 art.innerHTML='<div class="options"><div class="rail">'+roles.map((r,i)=>'<button aria-pressed="'+(i===role)+'">'+r+'</button>').join('')+'</div><button class="circle" aria-label="Adicionar provedor">+</button></div><div id="list"></div>'
 all('.rail button').forEach((b,i)=>b.onclick=()=>{role=i;directory(story,art);all('.rail button')[i].focus();ripple()})
 $('.options .circle').onclick=()=>{
  const names=['QuebraGalho','QuebraGalho (Anthropic)','Compatível com OpenAI','Compatível com Anthropic']
  $('#list').innerHTML='<div class="catalog">'+names.map(n=>'<button>'+n+'</button>').join('')+'<button class="link">Cancelar</button></div>'
  $('.catalog button').focus()
  all('.catalog button').forEach((b,i)=>b.onclick=()=>{
   if(i===4){directory(story,art);$('.options .circle').focus()}
   else edit(names[i],true)
  })
 }
 function edit(name,add=false){
  const saved=drafts.get(name),kind=saved?.kind??name,custom=kind.startsWith('Compatível')
  $('#list').innerHTML='<div class="row"><b class="stretch">'+kind+'</b><button id="cancel">Voltar à lista</button></div><div class="form">'+(custom?'<div class="flex"><input id="customName" maxlength="36" placeholder="Nome" aria-label="Nome"><input id="address" placeholder="Endereço da API" aria-label="Endereço da API"></div>':'')+'<div class="flex"><input readonly value="Chave de demonstração" aria-label="Chave de demonstração"><button id="models">Modelos</button></div><div class="choices flex"></div><div class="flex"><button id="save">Salvar</button><button id="probe">Testar conexão</button></div>'+(name==='Jev 1.16'?'<button id="paid" class="link">Testar com chamada real (pode custar centavos)</button>':'')+'</div>'
  if(custom){
   $('#customName').value=saved?name:''
   $('#address').value=saved?.address??''
  }
  if(saved)$('#models').textContent=saved.model
  ;($('#customName')||$('#models')).focus()
  $('#models').onclick=()=>{
   $('.choices').innerHTML='<button>Modelo A</button><button>Modelo B</button>'
   all('.choices button').forEach(b=>b.onclick=()=>{$('#models').textContent=b.textContent;$('.choices').replaceChildren();$('#models').focus()})
  }
  $('#save').onclick=()=>{
   const label=custom?$('#customName').value.trim()||kind:name
   if(custom&&(add||label!==name)&&groups.flat().includes(label)){notify('Escolha outro nome');return}
   if(add){role=1;if(!groups[1].includes(label))groups[1].push(label)}
   else if(name!==label){list[list.indexOf(name)]=label;drafts.delete(name);provider.delete(name)}
   drafts.set(label,{kind,address:$('#address')?.value,model:$('#models').textContent})
   provider.add(label);directory(story,art);valid();all('.edit')[groups[role].indexOf(label)].focus();notify('Configuração simulada');tone(660)
  }
  $('#cancel').onclick=()=>{directory(story,art);$('.options .circle').focus()}
  $('#probe').onclick=()=>notify('Configuração local verificada · simulação')
  if($('#paid'))$('#paid').onclick=()=>notify('Simulação offline · nenhuma cobrança')
 }
 function move(from,to){
  to=clamp(to,0,list.length-1)
  list.splice(to,0,list.splice(from,1)[0]);directory(story,art)
  const row=all('#list .row')[to];row.querySelector('.grip').focus()
  notify(list[to]+' · '+(to?'Reserva '+to:'Principal'))
  tween(row,[{transform:'translateY('+(from-to)*65+'px)'},{transform:'none'}])
 }
 list.forEach((name,index)=>{
  const row=document.createElement('div');row.className='row'
  row.innerHTML='<button class="grip" aria-label="Ordenar">'+grip+'</button><div class="stretch"><b></b><small>'+(index?'Reserva '+index:'Principal')+'</small></div>'+(provider.has(name)?'<b class="ok">Pronto</b>':'<small>Falta a chave</small>')+'<button class="edit">Configurar</button>'
  row.querySelector('b').textContent=name
  row.querySelector('.grip').setAttribute('aria-label','Ordenar '+name)
  row.querySelector('.edit').setAttribute('aria-label','Configurar '+name)
  row.querySelector('.edit').onclick=()=>edit(name)
  const handle=row.querySelector('.grip')
  handle.onkeydown=e=>{if(e.key==='ArrowUp'||e.key==='ArrowDown'){e.preventDefault();move(index,index+(e.key==='ArrowUp'?-1:1))}}
  handle.onpointerdown=e=>{
   const y=e.clientY;handle.setPointerCapture(e.pointerId)
   handle.onpointermove=p=>{if(!reduced)row.style.transform='translateY('+(p.clientY-y)/unit+'px)'}
   handle.onpointerup=p=>move(index,index+Math.round((p.clientY-y)/unit/64))
  }
  $('#list').append(row)
 })
 $('#list').insertAdjacentHTML('beforeend','<small>Arraste pela alça ou use as setas para mudar a ordem.</small>')
}
function press(i,down){
 const cap=all('.key')[i]
 if(!cap)return
 cap.classList.toggle('down',down)
 if(down)tone(i?220:310,.031,.09,.62)
}
function keys(story,art){
 art.innerHTML='<div class="keys"><button class="key" aria-label="Option">⌥</button><button class="key space">Espaço</button></div><div class="flex"><input id="binding" aria-label="Atalho"><button id="apply">Aplicar</button></div><div class="row"><small>Ativo · <span id="registered"></span></small></div>'
 const field=$('#binding');field.value=shortcut
 function apply(){
  if(!/^(option|control|command)\+(space|[a-z])$/i.test(field.value)){notify('Use Option+Space, Command+V ou Control+B');return}
  shortcut=field.value;$('#registered').textContent=shortcut
  const [a,b]=shortcut.toLowerCase().split('+')
  $('.key').textContent={option:'⌥',control:'⌃',command:'⌘'}[a];$('.space').textContent=b==='space'?'Espaço':b.toUpperCase()
  $('.key').setAttribute('aria-label',a);go.disabled=false
 }
 apply();field.oninput=()=>go.disabled=field.value!==shortcut;$('#apply').onclick=apply
 all('.key').forEach((el,i)=>{
  tween(el,[{transform:'translateY(-160px) rotateX(50deg) rotateZ(-18deg)',opacity:0},{transform:'translateY(9px) rotateX(10deg) rotateZ(-5deg)',opacity:1,offset:.6},{transform:'translateY(-8px) rotateX(16deg) rotateZ(-5deg)',offset:.78},{transform:'rotateX(16deg) rotateZ(-5deg)'}],740,'ease-in-out',i*115)
  el.onpointerdown=()=>press(i,true);el.onpointerup=el.onpointerleave=()=>press(i,false)
 })
}
function keyEvent(e,down){
 if(e.key==='Escape'&&down){
  if(phase==='open')land(false)
  else if(phase==='page'&&step===3&&$('#cancel'))$('#cancel').click()
  else if(phase==='page'&&step===3&&$('.catalog')){$('.catalog button:last-child').click();$('.options .circle').focus()}
  else if(phase==='page')play(true)
  return
 }
 if(phase!=='page'||step!==4||e.target.tagName==='INPUT')return
 const [a,b]=shortcut.toLowerCase().split('+')
 const modifier={option:'Alt',control:'Control',command:'Meta'}[a]
 if(e.key===modifier)press(0,down)
 if(e.code===(b==='space'?'Space':'Key'+b.toUpperCase())&&(!down||e.getModifierState(modifier))){
  e.preventDefault();if(!e.repeat)press(1,down)
 }
}
addEventListener('keydown',e=>keyEvent(e,true));addEventListener('keyup',e=>keyEvent(e,false))
addEventListener('blur',()=>{press(0,false);press(1,false)})
function demo(story,art){
 story.insertAdjacentHTML('beforeend','<button id="test">Testar “abre a Calculadora”</button>')
 art.innerHTML='<div class="calc"><output>0</output><div class="pad">'+[...'789÷456×123−0,=+'].map(s=>'<i>'+s+'</i>').join('')+'</div></div>'+cursor
 const calc=$('.calc'),arrow=$('.cursor'),output=$('output')
 calc.style.opacity=tested?1:.48;arrow.style.transform='translate(55px,254px)';output.textContent=tested?'42':'0'
 $('#test').onclick=()=>{
  if(calculating)return
  calculating=true;tested=false;valid();output.textContent='0';calc.style.opacity=1
  tween(calc,[{transform:'scale(.18) rotate(18deg) translateY(54px)',opacity:0},{transform:'scale(1.05) rotate(-6deg)',offset:.8,opacity:1},{transform:'rotate(-5deg)'}],620)
  const moves=['6','×','7','=']
  moves.forEach((key,i)=>after(reduced?.12*i:.59+.57*i,()=>{
   const cap=all('.pad i').find(el=>el.textContent===key)
   // Target the settled key even if the entrance is still in perspective.
   const w=calc.offsetWidth/2,h=calc.offsetHeight/2,r=-5*Math.PI/180
   const x=cap.offsetLeft+cap.offsetWidth/2-w,y=cap.offsetTop+cap.offsetHeight/2-h
   const dest='translate('+(calc.offsetLeft+w+x*Math.cos(r)-y*Math.sin(r)-3)+'px,'+(calc.offsetTop+h+y*Math.cos(r)+x*Math.sin(r)-3)+'px)'
   tween(arrow,[{transform:arrow.style.transform},{transform:dest}],310);arrow.style.transform=dest
   after(reduced?0:.32,()=>{
    output.textContent=['6','6 ×','7','42'][i]
    tone(345+i*77,.015,.096,1.5)
    tween(cap,[{transform:'scale(.74)',background:'white'},{transform:'none'}],200)
    if(i===3){
     tested=true;calculating=false;valid();ripple();hint.textContent='6 × 7 = 42'
     tween(output,[{transform:'scale(.78)'},{transform:'none'}],390)
    }
   })
  }))
 }
}
function finish(story,art){
 art.innerHTML='<div class="seal granted">'+check+'</div>'
 tween($('.finish .seal'),[{transform:'scale(.24) rotate(-56deg)'},{transform:'scale(1.1)',offset:.76},{transform:'none'}],650)
 tone(660,.025,.3,1.5)
 after(2.15,()=>play(true))
}
style();play()
