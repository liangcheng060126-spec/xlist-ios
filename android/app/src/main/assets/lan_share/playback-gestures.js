/* Xlist configurable playback gestures. No media or credentials leave this page. */
(() => {
  const defaults={enabled:true,left:'brightness',center:'playlist',right:'volume',reverse:false,sensitivity:1};
  const labels={none:'关闭',brightness:'画面亮度',volume:'播放音量',playlist:'切换视频'};
  const key='xlist.playbackGestures.v1';
  function normalize(data){
    const value=data&&typeof data==='object'?data:{};
    const config={...defaults,...value};
    for(const region of ['left','center','right'])if(!Object.hasOwn(labels,config[region]))config[region]=defaults[region];
    config.enabled=typeof value.enabled==='boolean'?value.enabled:true;config.reverse=value.reverse===true;
    config.sensitivity=Number.isFinite(value.sensitivity)?Math.max(.5,Math.min(2,value.sensitivity)):1;
    return config;
  }
  function read(){try{return normalize(JSON.parse(localStorage.getItem(key)));}catch(_){return {...defaults};}}
  function direction(delta,height,config){return Math.abs(delta)<Math.max(48,Math.min(100,height*.18))/config.sensitivity?0:(delta<0?1:-1)*(config.reverse?-1:1);}
  function create({container,getVolume,setVolume,onSwitch}){
    let config=read(),pointer=null,start=null,axis=null,action='none',initial=0,delta=0,brightness=1;
    let disposed=false,frame=null,hintTimer=null,suppressUntil=0,switching=false,dialog=null;
    const cleanups=[],hud=document.createElement('div');hud.className='xlist-gesture-hud';hud.hidden=true;hud.setAttribute('role','status');container.append(hud);
    const button=document.getElementById('gestures');
    const listen=(node,name,fn,options)=>{node.addEventListener(name,fn,options);cleanups.push(()=>node.removeEventListener(name,fn,options));};
    function hint(text){clearTimeout(hintTimer);hud.textContent=text;hud.hidden=false;}
    function hide(){clearTimeout(hintTimer);hintTimer=setTimeout(()=>{hud.hidden=true;},1100);}
    function release(){const id=pointer;pointer=null;if(id!==null&&container.hasPointerCapture?.(id))container.releasePointerCapture(id);}
    function cancel(){release();start=null;axis=null;if(frame!==null){cancelAnimationFrame(frame);frame=null;}hide();}
    function apply(){
      frame=null;if(disposed||!start||axis!=='vertical')return;
      if(action==='playlist'){const d=direction(delta,start.height,config);hint(d===0?'继续滑动以切换视频':d>0?'松手播放下一集':'松手播放上一集');return;}
      const level=Math.max(action==='brightness'?.15:0,Math.min(1,initial-delta/Math.max(80,start.height*.7)*config.sensitivity));
      try{
        if(action==='brightness'){
          brightness=level;for(const media of container.querySelectorAll('video,canvas'))media.style.filter='brightness('+level+')';
        }else setVolume(level);
        hint(labels[action]+' '+Math.round(level*100)+'%');
      }catch(_){hint('当前浏览器不允许调整音量，请使用设备音量键');}
    }
    function down(event){
      if(disposed||!config.enabled||pointer!==null||event.isPrimary===false||event.button>0)return;
      if(event.target.closest?.('button,a,input,select,[role="slider"],.avplayer-ui-progress-container,.avplayer-ui-header,.avplayer-ui-control,.avplayer-ui-selector,.avplayer-ui-setting'))return;
      const rect=container.getBoundingClientRect();
      // Keep native controls and the custom seek bar outside the gesture area.
      if(event.clientY>rect.top+rect.height-Math.min(104,rect.height*.3))return;
      const fraction=(event.clientX-rect.left)/rect.width;
      action=config[fraction<1/3?'left':fraction<2/3?'center':'right'];if(action==='none')return;
      pointer=event.pointerId;start={x:event.clientX,y:event.clientY,height:rect.height};axis=null;delta=0;
      initial=action==='brightness'?brightness:Number(getVolume());if(!Number.isFinite(initial))initial=.5;
    }
    function move(event){
      if(event.pointerId!==pointer||!start)return;
      const dx=event.clientX-start.x,dy=event.clientY-start.y;
      if(!axis&&Math.max(Math.abs(dx),Math.abs(dy))>=10){
        axis=Math.abs(dy)>Math.abs(dx)*1.2?'vertical':'horizontal';
        if(axis==='vertical')container.setPointerCapture?.(pointer);
      }
      if(axis!=='vertical')return;
      event.preventDefault();event.stopPropagation();delta=dy;
      if(frame===null)frame=requestAnimationFrame(apply);
    }
    async function end(event){
      if(event.pointerId!==pointer||!start)return;
      const vertical=axis==='vertical',height=start.height;delta=event.clientY-start.y;
      if(vertical){if(frame!==null){cancelAnimationFrame(frame);frame=null;}apply();event.preventDefault();event.stopPropagation();suppressUntil=Date.now()+400;}
      const step=vertical&&action==='playlist'?direction(delta,height,config):0;
      release();start=null;axis=null;
      if(step&&!switching){
        switching=true;
        try{const changed=await onSwitch(step);if(!changed&&!disposed)hint('当前没有上一集或下一集，列表可能仍在加载');}
        catch(_){if(!disposed)hint('视频切换失败，请重试');}
        finally{switching=false;}
      }
      if(!disposed)hide();
    }
    function save(next){
      cancel();config=normalize(next);container.dataset.playbackGestures=config.enabled?'on':'off';
      try{localStorage.setItem(key,JSON.stringify(config));return true;}catch(_){return false;}
    }
    function openSettings(){
      cancel();if(dialog){dialog.showModal();return;}
      dialog=document.createElement('dialog');dialog.className='xlist-gesture-settings';dialog.setAttribute('aria-label','手势设置');
      dialog.innerHTML='<form method="dialog"><header><button aria-label="返回播放器">‹ 返回</button><h2>手势设置</h2><button type="button" id="gesture-reset">恢复默认</button></header></form>'+
        '<div class="gesture-body"><label class="gesture-row">播放滑动手势<input id="gesture-enabled" type="checkbox"></label>'+
        '<div class="gesture-map"><span>左侧 ↕</span><span>中间 ↕</span><span>右侧 ↕</span></div>'+
        ['left','center','right'].map((r,i)=>'<label class="gesture-row">'+['左侧','中间','右侧'][i]+'上下滑动<select id="gesture-'+r+'">'+Object.entries(labels).map(([v,l])=>'<option value="'+v+'">'+l+'</option>').join('')+'</select></label>').join('')+
        '<label class="gesture-row">反转视频切换方向<input id="gesture-reverse" type="checkbox"></label>'+
        '<label class="gesture-row">滑动灵敏度 <output id="gesture-gain"></output></label><input id="gesture-sensitivity" aria-label="滑动灵敏度" type="range" min="0.5" max="2" step="0.1">'+
        '<p>默认上滑下一集、下滑上一集；松手才切换，列表首尾不循环。区域按落点固定，底部控件不触发手势。</p>'+
        '<p>网页亮度只调整视频画面，音量只影响当前播放器。部分浏览器需使用设备音量键。设置仅保存于当前浏览器地址，不与软件内设置同步。</p><p id="gesture-saved" role="status"></p></div>';
      document.body.append(dialog);
      const field=name=>dialog.querySelector('#gesture-'+name);
      function render(){
        for(const name of ['enabled','reverse'])field(name).checked=config[name];
        for(const name of ['left','center','right','sensitivity']){field(name).value=config[name];field(name).disabled=!config.enabled;}
        field('reverse').disabled=!config.enabled;field('gain').textContent=config.sensitivity.toFixed(1)+'×';
      }
      for(const name of ['enabled','reverse','left','center','right','sensitivity'])listen(field(name),name==='sensitivity'?'input':'change',()=>{
        const value=['enabled','reverse'].includes(name)?field(name).checked:name==='sensitivity'?Number(field(name).value):field(name).value;
        const persisted=save({...config,[name]:value});render();field('saved').textContent=persisted?'已保存，即时生效':'当前浏览器无法保存，设置在本页仍有效';
      });
      listen(field('reset'),'click',()=>{const persisted=save(defaults);render();field('saved').textContent=persisted?'已恢复默认':'已恢复默认，本页有效';});
      listen(dialog,'close',()=>button?.focus());render();dialog.showModal();
    }
    container.dataset.playbackGestures=config.enabled?'on':'off';
    listen(container,'pointerdown',down,true);listen(container,'pointermove',move,{capture:true,passive:false});listen(container,'pointerup',end,true);
    listen(container,'pointercancel',event=>{if(event.pointerId===pointer)cancel();},true);
    // Transferring implicit touch capture from <video> to the stage emits a
    // bubbling lostpointercapture on the video; it does not cancel our drag.
    listen(container,'lostpointercapture',event=>{
      if(event.pointerId===pointer&&event.target===container&&!container.hasPointerCapture?.(pointer))cancel();
    },true);
    listen(container,'touchmove',event=>{if(axis==='vertical'){event.preventDefault();event.stopPropagation();}},{capture:true,passive:false});
    listen(container,'click',event=>{if(Date.now()<suppressUntil){event.preventDefault();event.stopPropagation();}},true);
    listen(window,'resize',cancel);listen(window,'blur',cancel);
    if(button)listen(button,'click',openSettings);
    return {openSettings,save,getConfig:()=>({...config}),destroy(){
      if(disposed)return;disposed=true;cancel();clearTimeout(hintTimer);for(const off of cleanups)off();hud.remove();dialog?.remove();
      for(const media of container.querySelectorAll('video,canvas'))media.style.filter='';delete container.dataset.playbackGestures;
    }};
  }
  window.XlistPlaybackGestures={create,normalize,direction};
})();
