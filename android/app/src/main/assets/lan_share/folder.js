(() => {
  const byId=id=>document.getElementById(id), items=byId('items'), status=byId('status');
  const previous=byId('previous'), next=byId('next'), up=byId('up'), search=byId('search');
  let page=1, rows=[], parent=null, request=null, timer=null, sequence=0, disposed=false;
  const valid=id=>/^(root|[a-f0-9]{32})$/.test(id);
  const directory=()=>valid(location.hash.slice(1))?location.hash.slice(1):'root';
  const collator=new Intl.Collator('zh-CN',{numeric:true,sensitivity:'base'});
  const size=n=>n>=1073741824?(n/1073741824).toFixed(2)+' GB':n>=1048576?(n/1048576).toFixed(1)+' MB':n>=1024?(n/1024).toFixed(1)+' KB':n+' B';
  function render(){
    items.replaceChildren();
    const query=search.value.toLocaleLowerCase();
    const visible=rows.filter(row=>row.name.toLocaleLowerCase().includes(query));
    for(const row of visible){
      const li=document.createElement('li'), icon=document.createElement('span'), info=document.createElement('div'), name=document.createElement('a'), meta=document.createElement('div'), actions=document.createElement('div');
      icon.className='icon';icon.textContent=row.directory?'📁':row.kind==='video'?'🎬':row.kind==='audio'?'🎵':row.kind==='image'?'🖼️':'📄';icon.setAttribute('aria-hidden','true');
      info.className='info';name.className='name';name.textContent=row.name;meta.className='meta';meta.textContent=row.directory?'文件夹':size(row.size);actions.className='actions';
      if(row.directory) name.href='#'+row.id;
      else{
        name.href=new URL((row.kind!=='file'?'watch/':'files/')+row.id+(row.kind==='file'?'/media':''),document.baseURI).href;
        if(row.kind==='file')name.download=row.name;
        if(row.kind!=='file'){const play=document.createElement('a');play.textContent=row.kind==='image'||row.kind==='text'?'查看':'播放';play.href=name.href;actions.append(play);}
        const download=document.createElement('a');download.textContent='下载';download.href=new URL('files/'+row.id+'/media',document.baseURI).href;download.download=row.name;actions.append(download);
      }
      info.append(name,meta);li.append(icon,info,actions);items.append(li);
    }
    status.textContent=rows.length===0?'此文件夹为空':visible.length===0?'当前页没有匹配的文件':'当前页 '+rows.length+' 项'+(query?'，匹配 '+visible.length+' 项':'');
  }
  async function load(){
    if(disposed)return;
    const current=++sequence;request?.abort();clearTimeout(timer);request=new AbortController();
    timer=setTimeout(()=>request.abort(),25000);previous.disabled=true;next.disabled=true;up.disabled=true;rows=[];items.replaceChildren();status.dataset.error='false';status.textContent='正在读取目录…';
    try{
      const response=await fetch(new URL('browse/'+directory()+'/'+page,document.baseURI),{signal:request.signal,cache:'no-store'});
      if(!response.ok)throw Error(response.status===404?'expired':'unavailable');
      const data=await response.json();if(current!==sequence||disposed)return;
      rows=data.items.filter(row=>/^[a-f0-9]{32}$/.test(row.id)&&typeof row.name==='string').sort((a,b)=>Number(b.directory)-Number(a.directory)||collator.compare(a.name,b.name));
      parent=valid(data.parent)?data.parent:null;byId('name').textContent=data.name;document.title=data.name+' · Xlist 文件夹分享';
      up.hidden=parent===null;up.disabled=false;previous.disabled=page<=1;next.disabled=data.more!==true;byId('page').textContent='第 '+page+' 页';render();
    }catch(error){if(current===sequence&&!disposed){status.dataset.error='true';status.textContent=error.message==='expired'?'分享已停止或链接失效，请向手机获取新链接。':'目录暂时无法读取，请确认手机仍在分享、网络正常，且服务器登录和文件夹访问权限有效，再点击刷新。';}}
    finally{if(current===sequence)clearTimeout(timer);}
  }
  window.addEventListener('hashchange',()=>{page=1;search.value='';load();});
  byId('refresh').onclick=load;search.oninput=render;
  up.onclick=()=>{if(parent)location.hash=parent;};
  previous.onclick=()=>{if(page>1){page--;load();}};next.onclick=()=>{page++;load();};
  window.addEventListener('pagehide',()=>{disposed=true;sequence++;clearTimeout(timer);request?.abort();});
  window.addEventListener('pageshow',event=>{if(event.persisted){disposed=false;load();}});
  load();
})();
