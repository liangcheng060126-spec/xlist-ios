const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const source=fs.readFileSync(path.join(__dirname,'../../android/app/src/main/assets/lan_share/playback-gestures.js'),'utf8');
class Node {
 constructor(){this.events={};this.dataset={};this.style={};this.children=[];this.captures=new Set();this.hidden=false;}
 addEventListener(n,f){(this.events[n]??=new Set()).add(f);}removeEventListener(n,f){this.events[n]?.delete(f);}
 emit(n,values={}){const event={pointerId:1,button:0,isPrimary:true,clientX:400,clientY:250,target:{closest:()=>null},preventDefault(){this.prevented=true;},stopPropagation(){this.stopped=true;},...values};for(const f of this.events[n]||[])f(event);return event;}
 setAttribute(){} append(n){this.children.push(n);n.parent=this;}remove(){if(this.parent)this.parent.children=this.parent.children.filter(x=>x!==this);}focus(){}
 getBoundingClientRect(){return {left:100,top:100,width:600,height:360};}
 setPointerCapture(id){this.captures.add(id);}hasPointerCapture(id){return this.captures.has(id);}releasePointerCapture(id){this.captures.delete(id);}
 querySelectorAll(){return this.media||[];}
}
function setup(saved=null){
 const window=new Node(),root=new Node(),button=new Node(),media=new Node(),frames=new Map(),timers=new Map(),switched=[],volumes=[];root.media=[media];let id=0,stored=saved,volume=.5;
 vm.runInNewContext(source,{window,document:{createElement:()=>new Node(),getElementById:()=>button},localStorage:{getItem:()=>stored,setItem:(_,value)=>stored=value},Date,
  requestAnimationFrame:fn=>{frames.set(++id,fn);return id;},cancelAnimationFrame:id=>frames.delete(id),setTimeout:fn=>{timers.set(++id,fn);return id;},clearTimeout:id=>timers.delete(id)});
 const api=window.XlistPlaybackGestures.create({container:root,getVolume:()=>volume,setVolume:v=>{volume=v;volumes.push(v);},onSwitch:d=>{switched.push(d);return true;}});
 const paint=()=>{const all=[...frames.values()];frames.clear();all.forEach(f=>f());};
 const swipe=(x,delta,cancel=false)=>{root.emit('pointerdown',{clientX:x});root.emit('pointermove',{clientX:x,clientY:250+delta});paint();root.emit(cancel?'pointercancel':'pointerup',{clientX:x,clientY:250+delta});};
 return{api,root,button,media,window,frames,timers,switched,volumes,paint,swipe,stored:()=>stored,config:window.XlistPlaybackGestures};
}
(async()=>{
 let count=0;const check=fn=>{fn();count++;};const s=setup();
 s.root.emit('pointerdown');s.root.emit('pointermove',{clientY:140});s.paint();check(()=>assert.equal(s.switched.length,0,'preview only before release'));
 s.root.emit('lostpointercapture',{target:s.media});s.root.emit('pointerup',{clientY:140});await new Promise(setImmediate);check(()=>assert.deepEqual(s.switched,[1]));
 s.swipe(400,110);await new Promise(setImmediate);check(()=>assert.deepEqual(s.switched,[1,-1]));
 s.swipe(400,-20);s.swipe(400,-110,true);check(()=>assert.equal(s.switched.length,2,'short and cancelled swipes do not switch'));
 s.swipe(650,-100);check(()=>assert(s.volumes.at(-1)>.5));
 s.swipe(150,120);check(()=>assert.match(s.media.style.filter,/brightness\(0\./));
 s.api.save({...s.api.getConfig(),left:'volume',right:'none',reverse:true});s.swipe(150,-100);check(()=>assert(s.volumes.length>=2,'custom region dispatch'));
 const before=s.volumes.length;s.swipe(650,-100);check(()=>assert.equal(s.volumes.length,before,'disabled region'));
 s.swipe(400,-110);await new Promise(setImmediate);check(()=>assert.equal(s.switched.at(-1),-1,'reverse direction'));
 s.api.save({...s.api.getConfig(),enabled:false});const switches=s.switched.length;s.swipe(400,120);check(()=>assert.equal(s.switched.length,switches,'master off'));
 s.api.save({...s.api.getConfig(),enabled:true});s.root.emit('pointerdown',{target:{closest:()=>({})}});s.root.emit('pointermove',{clientY:110});s.root.emit('pointerup',{clientY:110});check(()=>assert.equal(s.switched.length,switches,'controls excluded'));
 s.root.emit('pointerdown',{clientY:420});s.root.emit('pointermove',{clientY:200});s.root.emit('pointerup',{clientY:200});check(()=>assert.equal(s.switched.length,switches,'bottom controls excluded even when hidden'));
 s.root.emit('pointerdown');s.root.emit('pointermove',{clientX:520,clientY:245});s.root.emit('pointerup',{clientX:520,clientY:245});check(()=>assert.equal(s.switched.length,switches,'horizontal movement not interpreted as vertical'));
 const persisted=setup(s.stored());check(()=>assert.equal(persisted.api.getConfig().reverse,true));
 s.root.emit('pointerdown');s.root.emit('pointermove',{clientY:110});check(()=>assert.equal(s.frames.size,1));s.api.destroy();
 check(()=>assert.equal(s.frames.size,0));check(()=>assert.equal(s.timers.size,0));check(()=>assert.equal(s.root.children.length,0));check(()=>assert.equal(s.button.events.click.size,0));check(()=>assert.equal(s.media.style.filter,''));
 const bad=s.config.normalize({left:'bad',sensitivity:999,enabled:'false'});check(()=>assert.equal(bad.left,'brightness'));check(()=>assert.equal(bad.sensitivity,2));check(()=>assert.equal(bad.enabled,true));
 persisted.api.destroy();console.log('Playback gestures: '+count+' regression assertions passed');
})().catch(error=>{console.error(error);process.exitCode=1;});
