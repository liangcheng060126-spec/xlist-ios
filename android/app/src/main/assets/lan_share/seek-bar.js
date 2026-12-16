/* Xlist touch scrubbing: preview per animation frame; seek once on release. */
(() => {
  function create({container,player,onPreview=()=>{},onStart=()=>{},onFinish=()=>{},onError=()=>{},seek=ms=>player.seek(BigInt(ms))}){
    let duration=Number(player.getDuration());
    if(!Number.isFinite(duration)||duration<=0)return null;
    const host=container.querySelector('.avplayer-ui-progress-container')||container;
    const bar=document.createElement('div'),track=document.createElement('div'),fill=document.createElement('div'),thumb=document.createElement('div'),tip=document.createElement('div');
    const timeLabel=document.createElement('span'),nativeTime=container.querySelector('.avplayer-ui-control-timer');
    timeLabel.className='xlist-seek-time';timeLabel.setAttribute('aria-hidden','true');
    nativeTime?.parentNode?.insertBefore(timeLabel,nativeTime.nextSibling);
    bar.className='xlist-seek';track.className='xlist-seek-track';fill.className='xlist-seek-fill';thumb.className='xlist-seek-thumb';tip.className='xlist-seek-preview';
    bar.tabIndex=0;bar.setAttribute('role','slider');bar.setAttribute('aria-label','播放进度');bar.setAttribute('aria-valuemin','0');bar.setAttribute('aria-valuemax',String(Math.round(duration/1000)));
    bar.setAttribute('aria-valuenow','0');tip.hidden=true;track.append(fill);bar.append(track,thumb,tip);host.append(bar);container.dataset.smoothSeek='true';
    let actual=0,preview=null,pointer=null,rect=null,frame=null,disposed=false,active=false,pending=null,target=null,hardTimer=null,softTimer=null,cancelWait=null,failed=false;
    const cleanups=[];
    const clamp=value=>Math.max(0,Math.min(duration,Number(value)||0));
    const format=value=>{let n=Math.max(0,Math.floor(value/1000));return(n>=3600?Math.floor(n/3600)+':':'')+String(Math.floor(n/60)%60).padStart(2,'0')+':'+String(n%60).padStart(2,'0');};
    const interacting=()=>pointer!==null||preview!==null||active||pending!==null;
    const shown=()=>preview??pending??(active?target:actual)??actual;
    function draw(){
      frame=null;if(disposed)return;
      const value=clamp(shown()),fraction=value/duration;
      fill.style.transform='scaleX('+fraction+')';thumb.style.left=(fraction*100)+'%';
      bar.setAttribute('aria-valuenow',String(Math.floor(value/1000)));bar.setAttribute('aria-valuetext',format(value)+' / '+format(duration));
      timeLabel.textContent=format(value)+' / '+format(duration);
      bar.dataset.dragging=String(preview!==null);bar.dataset.seeking=String(active);
      container.dataset.scrubbing=String(interacting());
      tip.hidden=preview===null;tip.textContent=format(value)+' / '+format(duration);
      if(rect)tip.style.left=Math.min(Math.max(fraction*rect.width,64),Math.max(64,rect.width-64))+'px';
      onPreview(value,duration,interacting());
    }
    function schedule(){if(frame===null&&!disposed)frame=requestAnimationFrame(draw);}
    function listen(node,name,callback,options){node.addEventListener(name,callback,options);cleanups.push(()=>node.removeEventListener(name,callback,options));}
    function releasePointer(){
      const captured=pointer;pointer=null;
      if(captured!==null&&bar.hasPointerCapture?.(captured))try{bar.releasePointerCapture(captured);}catch(_){}
    }
    function cancel(){releasePointer();preview=null;rect=null;schedule();}
    const position=x=>clamp((x-rect.left)/Math.max(1,rect.width)*duration);
    function start(event){
      if(disposed||failed||pointer!==null||(event.button!==undefined&&event.button!==0))return;
      event.preventDefault();event.stopPropagation();rect=track.getBoundingClientRect();pointer=event.pointerId;preview=position(event.clientX);
      try{bar.setPointerCapture(pointer);}catch(_){}
      bar.focus({preventScroll:true});schedule();
    }
    function move(event){if(event.pointerId!==pointer)return;event.preventDefault();event.stopPropagation();preview=position(event.clientX);schedule();}
    function end(event){
      if(event.pointerId!==pointer)return;
      event.preventDefault();event.stopPropagation();const value=position(event.clientX);releasePointer();preview=null;commit(value);
    }
    function commit(value){if(disposed||failed)return;pending=Math.round(clamp(value));schedule();if(!active)drain();}
    async function drain(){
      while(pending!==null&&!disposed&&!failed){
        target=pending;pending=null;active=true;bar.setAttribute('aria-busy','true');onStart(target,false);schedule();
        try{
          await new Promise((resolve,reject)=>{
            cancelWait=()=>reject(Error('disposed'));
            softTimer=setTimeout(()=>{if(!disposed)onStart(pending??target,true);},10000);
            hardTimer=setTimeout(()=>{const error=Error('seek_timeout');error.name='SeekTimeout';reject(error);},30000);
            try{Promise.resolve(seek(target)).then(resolve,reject);}catch(error){reject(error);}
          });
          if(disposed)return;
          actual=target;onFinish(target);
        }catch(error){
          if(!disposed){failed=error?.name!=='NotAllowedError';pending=null;if(failed)cancel();onError(error);}
        }finally{
          clearTimeout(softTimer);clearTimeout(hardTimer);softTimer=hardTimer=null;cancelWait=null;active=false;
          if(!disposed){bar.setAttribute('aria-busy','false');schedule();}
        }
      }
    }
    listen(bar,'pointerdown',start);listen(bar,'pointermove',move);listen(bar,'pointerup',end);
    listen(bar,'pointercancel',event=>{if(event.pointerId===pointer)cancel();});
    listen(bar,'lostpointercapture',event=>{if(event.pointerId===pointer)cancel();});
    // The vendor progress container has mouse handlers; do not trigger a second seek.
    for(const name of ['mousedown','mousemove','mouseup','click','touchstart','touchmove','touchend'])listen(bar,name,event=>event.stopPropagation());
    listen(bar,'keydown',event=>{
      if(disposed||failed)return;
      if(event.key==='Escape'){event.preventDefault();cancel();return;}
      if(pointer!==null)return;
      let value=shown();
      if(event.key==='ArrowRight'||event.key==='ArrowUp')value+=event.shiftKey?30000:5000;
      else if(event.key==='ArrowLeft'||event.key==='ArrowDown')value-=event.shiftKey?30000:5000;
      else if(event.key==='Home')value=0;else if(event.key==='End')value=duration;else return;
      event.preventDefault();event.stopPropagation();rect=track.getBoundingClientRect();preview=clamp(value);schedule();
    });
    listen(bar,'keyup',event=>{
      if(pointer!==null||!['ArrowRight','ArrowLeft','ArrowUp','ArrowDown','Home','End'].includes(event.key)||preview===null)return;
      event.preventDefault();event.stopPropagation();const value=preview;preview=null;commit(value);
    });
    listen(bar,'blur',()=>{if(preview!==null)cancel();});listen(window,'resize',cancel);
    schedule();
    return {
      isInteracting:interacting,
      update(value){if(disposed)return;const next=Number(player.getDuration());if(Number.isFinite(next)&&next>0){duration=next;bar.setAttribute('aria-valuemax',String(Math.round(duration/1000)));}actual=clamp(value);schedule();},
      destroy(){if(disposed)return;disposed=true;cancel();active=false;pending=null;for(const cleanup of cleanups)cleanup();if(frame!==null)cancelAnimationFrame(frame);clearTimeout(softTimer);clearTimeout(hardTimer);cancelWait?.();bar.remove();timeLabel.remove();delete container.dataset.smoothSeek;delete container.dataset.scrubbing;},
    };
  }
  window.XlistSeekBar={create};
})();
