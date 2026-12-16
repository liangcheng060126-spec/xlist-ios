const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const source=fs.readFileSync(path.join(__dirname,'../../android/app/src/main/assets/lan_share/seek-bar.js'),'utf8');
class Node{
  constructor(){this.dataset={};this.style={};this.attributes={};this.children=[];this.events={};this.captures=new Set();}
  setAttribute(k,v){this.attributes[k]=v;}append(...nodes){for(const n of nodes){n.parent=this;this.children.push(n);}}
  addEventListener(n,f){(this.events[n]??=new Set()).add(f);}removeEventListener(n,f){this.events[n]?.delete(f);}
  emit(name,options={}){const e={pointerId:1,button:0,clientX:100,preventDefault(){},stopPropagation(){},...options};for(const f of this.events[name]||[])f(e);}
  getBoundingClientRect(){return{left:100,width:400};}focus(){}
  setPointerCapture(id){this.captures.add(id);}hasPointerCapture(id){return this.captures.has(id);}releasePointerCapture(id){this.captures.delete(id);}
  remove(){if(this.parent)this.parent.children=this.parent.children.filter(n=>n!==this);}
}
function setup(deferred=false){
  const root=new Node(),host=new Node(),window=new Node(),frames=new Map(),timers=new Map(),calls=[],waiters=[],errors=[],previews=[];let serial=0;
  root.querySelector=()=>host;
  const player={getDuration:()=>120000n,seek:value=>{calls.push(value);return deferred?new Promise(resolve=>waiters.push(resolve)):Promise.resolve();}};
  vm.runInNewContext(source,{window,document:{createElement:()=>new Node()},requestAnimationFrame:f=>{const id=++serial;frames.set(id,f);return id;},cancelAnimationFrame:id=>frames.delete(id),setTimeout:(f,ms)=>{const id=++serial;timers.set(id,{f,ms});return id;},clearTimeout:id=>timers.delete(id)});
  const api=window.XlistSeekBar.create({container:root,player,onPreview:(...x)=>previews.push(x),onError:e=>errors.push(e)});
  const bar=host.children[0];
  const paint=()=>{const pending=[...frames];frames.clear();for(const [,f] of pending)f();};
  const click=x=>{bar.emit('pointerdown',{clientX:x});bar.emit('pointerup',{clientX:x});};
  return{api,root,window,host,bar,calls,waiters,frames,timers,errors,previews,paint,click};
}
const tick=()=>new Promise(setImmediate);
(async()=>{
  let count=0;const check=(fn)=>{fn();count++;};
  const s=setup();s.api.update(10000n);s.paint();
  check(()=>assert.equal(s.bar.attributes['aria-valuenow'],'10'));
  s.bar.emit('pointerdown',{clientX:200});s.bar.emit('pointermove',{clientX:300});s.bar.emit('pointermove',{clientX:420});
  check(()=>assert.equal(s.frames.size,1,'pointer moves coalesce into one animation frame'));
  s.paint();check(()=>assert.equal(s.bar.attributes['aria-valuenow'],'96'));
  check(()=>assert.equal(s.calls.length,0,'dragging only previews, without seeking'));
  check(()=>assert.equal(s.bar.captures.has(1),true,'pointer remains captured outside thin track'));
  s.bar.emit('pointerup',{clientX:460});await tick();s.paint();
  check(()=>assert.deepEqual(s.calls,[108000n]));
  check(()=>assert.equal(s.api.isInteracting(),false));
  s.api.update(110000n);s.paint();s.bar.emit('pointerdown',{clientX:300});s.bar.emit('pointercancel');s.paint();
  check(()=>assert.equal(s.calls.length,1,'pointer cancellation does not reposition video'));
  check(()=>assert.equal(s.bar.attributes['aria-valuenow'],'110'));
  s.bar.emit('keydown',{key:'ArrowRight'});s.bar.emit('keydown',{key:'ArrowRight'});s.paint();
  check(()=>assert.equal(s.calls.length,1,'held keyboard input also previews until release'));
  s.bar.emit('keyup',{key:'ArrowRight'});await tick();s.paint();check(()=>assert.equal(s.calls.at(-1),120000n));
  s.click(-200);await tick();s.paint();check(()=>assert.equal(s.calls.at(-1),0n,'tap outside start clamps to zero'));
  s.click(900);await tick();s.paint();check(()=>assert.equal(s.calls.at(-1),120000n,'tap outside end clamps to duration'));
  const q=setup(true);q.click(200);q.click(300);q.click(400);q.paint();
  check(()=>assert.deepEqual(q.calls,[30000n],'only one seek runs at once'));
  check(()=>assert.equal(q.bar.attributes['aria-valuenow'],'90','thumb stays at latest requested position'));
  q.waiters.shift()();await tick();check(()=>assert.deepEqual(q.calls,[30000n,90000n],'intermediate queued targets are skipped'));
  q.waiters.shift()();await tick();q.paint();check(()=>assert.equal(q.api.isInteracting(),false));
  const failed=setup(true);failed.click(200);[...failed.timers.values()].find(t=>t.ms===30000).f();await tick();
  check(()=>assert.equal(failed.errors[0]?.name,'SeekTimeout'));
  const dragTimeout=setup(true);dragTimeout.api.update(10000n);dragTimeout.paint();dragTimeout.click(200);
  dragTimeout.bar.emit('pointerdown',{clientX:300});dragTimeout.paint();
  [...dragTimeout.timers.values()].find(t=>t.ms===30000).f();await tick();dragTimeout.paint();
  check(()=>assert.equal(dragTimeout.bar.captures.has(1),false,'timeout releases active pointer capture'));
  check(()=>assert.equal(dragTimeout.api.isInteracting(),false,'timeout exits active drag interaction'));
  check(()=>assert.equal(dragTimeout.bar.dataset.dragging,'false','timeout clears dragging state'));
  check(()=>assert.equal(dragTimeout.root.dataset.scrubbing,'false','timeout clears scrubbing state'));
  check(()=>assert.equal(dragTimeout.bar.children[2].hidden,true,'timeout hides preview tooltip'));
  check(()=>assert.equal(dragTimeout.bar.attributes['aria-valuenow'],'10','timeout restores actual position'));
  dragTimeout.bar.emit('pointermove',{clientX:400});dragTimeout.bar.emit('pointerup',{clientX:400});await tick();dragTimeout.paint();
  check(()=>assert.equal(dragTimeout.calls.length,1,'trailing pointer release after timeout does not seek again'));
  check(()=>assert.equal(dragTimeout.bar.dataset.dragging,'false','trailing pointer release does not leave dragging stuck'));
  check(()=>assert.equal(dragTimeout.bar.attributes['aria-valuenow'],'10','trailing pointer move after timeout does not move thumb'));
  const keyTimeout=setup(true);keyTimeout.api.update(10000n);keyTimeout.paint();keyTimeout.click(200);
  keyTimeout.bar.emit('keydown',{key:'ArrowRight'});keyTimeout.paint();
  [...keyTimeout.timers.values()].find(t=>t.ms===30000).f();await tick();keyTimeout.paint();
  check(()=>assert.equal(keyTimeout.api.isInteracting(),false,'timeout exits active keyboard preview'));
  check(()=>assert.equal(keyTimeout.bar.dataset.dragging,'false','timeout clears keyboard preview dragging state'));
  check(()=>assert.equal(keyTimeout.root.dataset.scrubbing,'false','timeout clears keyboard preview scrubbing state'));
  check(()=>assert.equal(keyTimeout.bar.children[2].hidden,true,'timeout hides keyboard preview tooltip'));
  check(()=>assert.equal(keyTimeout.bar.attributes['aria-valuenow'],'10','timeout restores actual position after keyboard preview'));
  keyTimeout.bar.emit('keyup',{key:'ArrowRight'});await tick();keyTimeout.paint();
  check(()=>assert.equal(keyTimeout.calls.length,1,'trailing keyup after timeout does not seek again'));
  check(()=>assert.equal(keyTimeout.bar.dataset.dragging,'false','trailing keyup does not leave dragging stuck'));
  const mixed=setup();mixed.bar.emit('pointerdown',{clientX:300});
  mixed.bar.emit('keydown',{key:'ArrowRight'});mixed.bar.emit('keyup',{key:'ArrowRight'});mixed.paint();
  check(()=>assert.equal(mixed.calls.length,0,'keyboard release cannot submit an active drag'));
  check(()=>assert.equal(mixed.bar.attributes['aria-valuenow'],'60','keyboard does not move the drag preview'));
  mixed.bar.emit('pointerup',{clientX:400});await tick();
  check(()=>assert.deepEqual(mixed.calls,[90000n]));mixed.api.destroy();
  const closed=setup(true);closed.click(200);closed.click(300);closed.bar.emit('pointerdown');closed.api.destroy();
  check(()=>assert.equal(closed.api.isInteracting(),false,'destroy immediately drops queued seeks and previews'));
  check(()=>assert.equal(closed.bar.captures.size,0));await tick();
  check(()=>assert.equal(closed.timers.size,0,'destroy clears timeout handles'));
  check(()=>assert.equal(closed.frames.size,0,'destroy cancels pending animation frame'));
  check(()=>assert.equal(closed.errors.length,0,'disposed seek cannot report an error into next page'));
  check(()=>assert.equal(closed.host.children.length,0));
  s.api.destroy();q.api.destroy();failed.api.destroy();dragTimeout.api.destroy();keyTimeout.api.destroy();
  console.log('Touch seek bar: '+count+' regression assertions passed');
})().catch(error=>{console.error(error);process.exitCode=1;});
