(() => {
'use strict';
const $=id=>document.getElementById(id), valid=id=>/^(root|[a-f0-9]{32})$/.test(id);
const collator=new Intl.Collator('zh-CN',{numeric:true,sensitivity:'base'});
let rows=[],parent=null,page=1,sequence=0,request=null,timer=null,disposed=false,groups={},currentGroup='home';
let list=false;try{list=localStorage.getItem('xlist.library.layout')==='list';}catch(_){}
const directory=()=>valid(location.hash.slice(1))?location.hash.slice(1):'root';
const href=path=>new URL(path,document.baseURI).href;
const size=n=>n>=1073741824?(n/1073741824).toFixed(2)+' GB':n>=1048576?(n/1048576).toFixed(1)+' MB':n>=1024?(n/1024).toFixed(1)+' KB':n+' B';
function layout(){ $('items').classList.toggle('list',list);$('layout').textContent=list?'网格':'列表'; }
function render(){
 $('items').replaceChildren(); const query=$('search').value.toLocaleLowerCase(),type=$('filter').value;
 const visible=rows.filter(r=>r.name.toLocaleLowerCase().includes(query)&&(r.directory||type==='all'||r.kind===type)).sort((a,b)=>Number(b.directory)-Number(a.directory)||($('sort').value==='size'?b.size-a.size:0)||collator.compare(a.name,b.name));
 for(const row of visible){
  const li=document.createElement('li'),open=document.createElement('a'),icon=document.createElement('span'),name=document.createElement('span'),meta=document.createElement('div');
  open.className='open';icon.className='icon';icon.textContent=({folder:'📁',video:'▷',audio:'♫',image:'▧',text:'≡'})[row.kind]||'▤';icon.setAttribute('aria-hidden','true');name.className='name';name.textContent=row.name;
  open.href=row.directory?'#'+row.id:href((row.kind==='file'?'files/':'watch/')+row.id+(row.kind==='file'?'/media':''));
  if(row.kind==='file')open.download=row.name;
  open.append(icon,name);meta.className='meta';meta.textContent=row.directory?'打开目录':size(row.size);li.append(open,meta);
  if(!row.directory){const a=document.createElement('a');a.className='download';a.textContent='下载';a.href=href('files/'+row.id+'/media');a.download=row.name;li.append(a);}
  $('items').append(li);
 }
 $('status').textContent=rows.length===0?'此处暂无内容，可在手机添加后刷新共享。':visible.length===0?'当前页没有匹配的文件':'当前页 '+rows.length+' 项'+(query?' · 匹配 '+visible.length+' 项':'');layout();
}
async function load(){
 if(disposed)return;
 const own=++sequence;request?.abort();clearTimeout(timer);const controller=new AbortController();request=controller;
 timer=setTimeout(()=>controller.abort(),25000);$('previous').disabled=$('next').disabled=true;rows=[];$('items').replaceChildren();$('status').dataset.error='false';$('status').textContent='正在读取目录…';
 try{
  const response=await fetch(href('browse/'+directory()+'/'+page),{signal:controller.signal,cache:'no-store'});
  if(!response.ok)throw Error(response.status===404?'expired':'unavailable');
  const data=await response.json();if(own!==sequence||disposed)return;
  rows=data.items.filter(r=>/^[a-f0-9]{32}$/.test(r.id)&&typeof r.name==='string');parent=valid(data.parent)?data.parent:null;
  if(directory()==='root') { groups={};for(const row of rows){const key=({'服务器':'servers','本地文件':'local','收藏':'favorites'})[row.name];if(key)groups[key]=row.id;}currentGroup='home'; }
  else {const group=Object.keys(groups).find(key=>groups[key]===directory());if(group)currentGroup=group;}
  document.querySelectorAll('[data-group]').forEach(n=>n.setAttribute('aria-current',String(n.dataset.group===currentGroup)));
  $('name').textContent=directory()==='root'?'欢迎使用 Xlist':data.name;document.title=data.name+' · Xlist 网页端';$('hint').hidden=directory()!=='root';
  $('up').hidden=parent===null;$('previous').disabled=page<=1;$('next').disabled=data.more!==true;$('page').textContent='第 '+page+' 页';render();
 }catch(e){if(own===sequence&&!disposed){$('status').dataset.error='true';$('status').textContent=e.message==='expired'?'共享内容已更新，请点击首页重新浏览。':'目录读取失败。请检查手机网络；服务器可能需要在手机重新登录或输入目录密码，再刷新共享。';}}
 finally{if(own===sequence)clearTimeout(timer);}
}
async function go(group){
 if(group==='home'){location.hash='root';return;}
 if(!groups[group]){try{const response=await fetch(href('browse/root/1'));if(!response.ok)throw Error();const root=await response.json();for(const row of root.items){const key=({'服务器':'servers','本地文件':'local','收藏':'favorites'})[row.name];if(key&&valid(row.id))groups[key]=row.id;}}catch(_){$('status').textContent='无法连接手机，请刷新重试。';return;}}
 if(groups[group]){currentGroup=group;location.hash=groups[group];}
}
document.querySelectorAll('[data-group]').forEach(n=>n.onclick=()=>go(n.dataset.group));
$('home').onclick=()=>{if(directory()==='root')load();else location.hash='root';};$('up').onclick=()=>{if(parent)location.hash=parent;};
$('refresh').onclick=load;$('search').oninput=render;$('filter').onchange=render;$('sort').onchange=render;
$('layout').onclick=()=>{list=!list;layout();try{localStorage.setItem('xlist.library.layout',list?'list':'grid');}catch(_){}};
$('previous').onclick=()=>{if(page>1){page--;load();}};$('next').onclick=()=>{page++;load();};
window.addEventListener('hashchange',()=>{page=1;$('search').value='';load();});
window.addEventListener('pagehide',()=>{disposed=true;sequence++;clearTimeout(timer);request?.abort();});
window.addEventListener('pageshow',e=>{if(e.persisted){disposed=false;load();}});load();
})();