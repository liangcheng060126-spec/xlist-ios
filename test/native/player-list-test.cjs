const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const source=fs.readFileSync(path.join(__dirname,'../../android/app/src/main/assets/lan_share/player-list.js'),'utf8');
class Element{
  constructor(){this.dataset={};this.attributes={};this.children=[];this.value='';this.textContent='';}
  setAttribute(k,v){this.attributes[k]=v;}removeAttribute(k){delete this.attributes[k];}
  append(...children){this.children.push(...children);}replaceChildren(){this.children=[];}
  set innerHTML(_){throw Error('Unsafe filename rendering');}
}
async function setup(fail=false){
  const ids=['playlist','list-items','list-state','list-summary','list-search','list-filter','list-more','list-previous','list-next'];
  const dom=Object.fromEntries(ids.map(id=>[id,new Element()])),requests=[],events={},timers=new Set(),targets=[];let timerId=0;
  dom.playlist.dataset={directory:'root',current:'1'.repeat(32),currentName:'Episode 1.mp4'};
  const row=(n,name,kind='video')=>({id:String(n).repeat(32),name,kind,directory:false});
  const pages=[{items:[row(3,'Episode 10.mp4'),row(1,'Episode 1.mp4'),row(4,'Notes <script>.txt','file'),{...row(5,'nested'),directory:true}],more:true},{items:[row(2,'Episode 2.mkv'),{id:'../../escape',name:'unsafe'}],more:false}];
  const win={addEventListener:(name,callback)=>{events[name]=callback;}};
  vm.runInNewContext(source,{
    document:{baseURI:'http://192.168.1.2/s/token/',getElementById:id=>dom[id],createElement:()=>new Element()},
    location:{href:'http://192.168.1.2/s/token/watch/current',reload(){},assign:url=>targets.push(url)},URL,Intl,AbortController,
    window:win,
    setTimeout:()=>{const id=++timerId;timers.add(id);return id;},clearTimeout:id=>timers.delete(id),
    fetch:async(url,options)=>{requests.push({url:url.href,signal:options.signal});if(fail)throw Error('offline');return{ok:true,json:async()=>pages[requests.length-1]};},
  });
  await new Promise(setImmediate);return{dom,requests,events,timers,targets,win};
}
(async()=>{
  const {dom,requests,events,timers,targets,win}=await setup();
  assert.deepEqual(requests.map(r=>r.url),['http://192.168.1.2/s/token/browse/root/1','http://192.168.1.2/s/token/browse/root/2']);
  assert.deepEqual(dom['list-items'].children.map(li=>li.children[0].textContent),['Episode 1.mp4','Episode 2.mkv','Episode 10.mp4','Notes <script>.txt']);
  assert.equal(dom['list-items'].children[0].attributes['aria-current'],'true');
  assert.equal(dom['list-previous'].attributes['aria-disabled'],'true');
  assert.equal(dom['list-next'].href,'http://192.168.1.2/s/token/watch/'+ '2'.repeat(32)+'?play=1');
  assert.equal(dom['list-more'].hidden,true);
  dom['list-search'].value='10';dom['list-search'].oninput();assert.equal(dom['list-items'].children.length,1);
  dom['list-search'].value='';dom['list-filter'].value='media';dom['list-filter'].onchange();assert.equal(dom['list-items'].children.length,3);
  assert.equal(win.XlistPlaylist.switchVideo(-1),false);
  assert.equal(win.XlistPlaylist.switchVideo(1),true);
  assert.equal(targets[0],dom['list-next'].href);
  assert.equal(win.XlistPlaylist.switchVideo(1),false,'only one pending navigation');
  events.pagehide();assert.equal(timers.size,0);assert.equal(requests.at(-1).signal.aborted,true);
  const offline=await setup(true);assert.equal(offline.dom['list-more'].hidden,false);assert.match(offline.dom['list-more'].textContent,/重试/);
  console.log('Player directory list: 16 regression assertions passed');
})().catch(error=>{console.error(error);process.exitCode=1;});
