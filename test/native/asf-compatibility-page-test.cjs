const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const html=fs.readFileSync('android/app/src/main/assets/lan_share/index.html','utf8');
const script=html.match(/<script>([\s\S]*)<\/script>/)[1];
async function check(scope){
 const requests=[],manifests=[],events={},timers=new Set();let serial=0;
 const elements=Object.fromEntries(['status','position','timeline','play','full','speed','gestures','retry','native-stage','clock'].map(id=>[id,{dataset:{},value:'1'}]));
 function video(){return {dataset:{scope},hidden:true,paused:true,currentTime:0,pause(){this.paused=true;},play(){this.paused=false;return Promise.resolve();},canPlayType(){return '';},cloneNode(){return video();},removeAttribute(){},replaceWith(next){elements.video=next;}};}
 elements.video=video();
 class Hls{static Events={ERROR:'error'};static isSupported(){return true;}on(){}loadSource(url){manifests.push(url);}attachMedia(){}destroy(){}}
 let state={stage:'ready',mode:'video',generation:'abcdef012345',duration:60,offset:0,canConvert:true};
 vm.runInNewContext(script,{URL,console,document:{baseURI:'http://192.168.1.2:5244/',getElementById:id=>elements[id]},location:{href:'http://192.168.1.2:5244/watch/test'},
  window:{Hls,addEventListener:(name,callback)=>events[name]=callback},Hls,
  fetch:async(url,options={})=>{requests.push([url,options.method||'GET']);if(url.includes('/seek?'))state={...state,generation:'12345abcdef0',offset:12};return {ok:true,headers:{get:()=> 'application/vnd.apple.mpegurl'},json:async()=>state};},
  setInterval:()=>{const id=++serial;timers.add(id);return id;},clearInterval:id=>timers.delete(id)});
 const settle=async()=>{await new Promise(setImmediate);await new Promise(setImmediate);};await settle();
 const base='http://192.168.1.2:5244/'+scope;
 assert(requests.some(([u])=>u===base+'status'),'status is scoped to the selected file');
 assert.equal(manifests[0],base+'h/abcdef012345/index.m3u8');
 elements.position.value='12';elements.position.onchange();await settle();
 assert(requests.some(([u,m])=>u===base+'seek?time=12.000'&&m==='POST'),'seeking controls the selected file only');
 assert.equal(manifests.at(-1),base+'h/12345abcdef0/index.m3u8');
 events.pagehide();assert.equal(timers.size,0,'page exit cancels polling');
}
(async()=>{await check('files/'+'a'.repeat(32)+'/');await check('');console.log('ASF compatibility page: 10 scoped and standalone checks passed');})().catch(e=>{console.error(e);process.exitCode=1;});
