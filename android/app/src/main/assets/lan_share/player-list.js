(() => {
  const panel=document.getElementById('playlist');
  if(!panel||!/^(root|[a-f0-9]{32})$/.test(panel.dataset.directory||''))return;
  panel.hidden=false;
  const items=document.getElementById('list-items'),state=document.getElementById('list-state'),summary=document.getElementById('list-summary');
  const search=document.getElementById('list-search'),filter=document.getElementById('list-filter'),more=document.getElementById('list-more');
  const previous=document.getElementById('list-previous'),next=document.getElementById('list-next');
  const base=document.baseURI||location.href, directory=panel.dataset.directory;
  const collator=new Intl.Collator('zh-CN',{numeric:true,sensitivity:'base'});
  const rows=new Map();let page=1,hasMore=true,busy=false,disposed=false,controller=null,timer=null;
  const selected=row=>row.id===panel.dataset.current||(!panel.dataset.current&&row.name===panel.dataset.currentName);
  const media=row=>row.kind==='video'||row.kind==='audio';
  const watch=row=>new URL('watch/'+row.id+'?play=1',base).href;
  function navigation(link,row){
    link.setAttribute('aria-disabled',String(!row));link.tabIndex=row?0:-1;
    if(row){link.href=watch(row);link.title=row.name;}else{link.removeAttribute('href');link.removeAttribute('title');}
  }
  let navigating=false;
  window.XlistPlaylist={switchVideo(direction){
    if(disposed||navigating)return false;
    const ordered=[...rows.values()].sort((a,b)=>collator.compare(a.name,b.name));
    const active=ordered.findIndex(selected);if(active<0)return false;
    for(let index=active+(direction>0?1:-1);index>=0&&index<ordered.length;index+=direction>0?1:-1){
      if(ordered[index].kind==='video'){
        navigating=true;location.assign(watch(ordered[index]));return true;
      }
    }
    return false;
  }};
  function render(){
    const ordered=[...rows.values()].sort((a,b)=>collator.compare(a.name,b.name));
    const playable=ordered.filter(media),active=playable.findIndex(selected);
    navigation(previous,active>0?playable[active-1]:null);navigation(next,active>=0?playable[active+1]:null);
    summary.textContent=ordered.length+' 个文件 · '+playable.length+' 个音视频';
    const query=search.value.toLocaleLowerCase();let shown=0;items.replaceChildren();
    for(const row of ordered){
      if(!row.name.toLocaleLowerCase().includes(query)||(filter.value==='media'&&!media(row)))continue;
      shown++;const li=document.createElement('li'),name=document.createElement('a'),label=document.createElement('span'),download=document.createElement('a');
      name.className='file-name';name.textContent=row.name;name.href=media(row)?watch(row):new URL('files/'+row.id+'/media',base).href;
      if(!media(row))name.download=row.name;
      if(selected(row))li.setAttribute('aria-current','true');
      label.className='file-label';label.textContent=selected(row)?'正在播放':row.kind==='video'?'视频':row.kind==='audio'?'音频':'文件';name.append(label);
      download.className='file-action';download.textContent='下载';download.href=new URL('files/'+row.id+'/media',base).href;download.download=row.name;
      li.append(name,download);items.append(li);
    }
    if(!busy)state.textContent=shown===0?(query?'没有匹配的文件':'当前目录没有其他文件'):hasMore?'已分批读取，可继续加载。':'按文件名自然排序';
    more.hidden=!hasMore;more.disabled=busy;
  }
  async function load(){
    if(busy||disposed||!hasMore)return;
    busy=true;more.disabled=true;state.textContent='正在识别同目录文件…';
    try{
      for(let batch=0;batch<20&&hasMore&&!disposed;batch++){
        controller=new AbortController();timer=setTimeout(()=>controller.abort(),25000);
        const response=await fetch(new URL('browse/'+directory+'/'+page,base),{signal:controller.signal,cache:'no-store'});
        if(!response.ok)throw Error('unavailable');
        const data=await response.json();clearTimeout(timer);timer=null;if(disposed)return;
        for(const row of data.items||[])if(!row.directory&&/^[a-f0-9]{32}$/.test(row.id)&&typeof row.name==='string')rows.set(row.id,row);
        page++;hasMore=data.more===true;render();
      }
      busy=false;render();
    }catch(_){if(!disposed){state.textContent='目录暂时无法读取，当前视频可继续播放；点击重试加载列表。';more.hidden=false;more.textContent='重试加载列表';}}
    finally{busy=false;clearTimeout(timer);more.disabled=false;}
  }
  search.oninput=render;filter.onchange=render;more.onclick=load;
  window.addEventListener('pagehide',()=>{disposed=true;clearTimeout(timer);controller?.abort();});
  window.addEventListener('pageshow',event=>{if(event.persisted)location.reload();});
  load();
})();
