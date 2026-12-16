/* Xlist: original bytes stay proxied by the phone; decoding runs in this browser. */
(() => {
  const box=document.getElementById('player'), status=document.getElementById('status');
  const play=document.getElementById('play'), retry=document.getElementById('retry'), clock=document.getElementById('clock');
  const fullscreen=document.getElementById('fullscreen');
  let player=null, seekbar=null, gestures=null, sequence=0, busy=false, disposed=false, frameTimer=null, firstFrame=false;
  const deadlines=new Set();
  function timed(promise,ms){
    let cleanup;
    const deadline=new Promise((_,reject)=>{
      const id=setTimeout(()=>reject(Error('timeout')),ms);
      cleanup=()=>{clearTimeout(id);reject(Error('disposed'));};deadlines.add(cleanup);
    });
    return Promise.race([promise,deadline]).finally(()=>{cleanup();deadlines.delete(cleanup);});
  }
  const fail=()=>{
    status.dataset.error='true';
    status.textContent='视频读取或播放失败。请确认手机仍在分享、网络正常后重新连接；若此格式无法播放，可在手机关闭“浏览器直接解码”后重新分享，使用手机兼容模式。';
    play.disabled=true;
  };
  const time=n=>{n=Math.max(0,Math.floor(Number(n)/1000));return (n>=3600?Math.floor(n/3600)+':':'')+String(Math.floor(n/60)%60).padStart(2,'0')+':'+String(n%60).padStart(2,'0');};
  async function connect(){
    if(busy||disposed)return;
    busy=true;const current=++sequence;play.disabled=true;retry.disabled=true;clock.textContent='';
    clearTimeout(frameTimer);status.dataset.error='false';status.textContent='正在读取原始视频…';
    try{
      if(seekbar){seekbar.destroy();seekbar=null;}
      if(gestures){gestures.destroy();gestures=null;}
      if(player){await player.destroy();player=null;}
      box.replaceChildren();firstFrame=false;
      if(typeof AVPlayer!=='function')throw Error('player_unavailable');
      AVPlayer.level=2;
      const codecResponse=await timed(fetch(new URL('player/codec-map.json',document.baseURI||location.href)),10000);
      if(!codecResponse.ok)throw Error('codec_map_unavailable');
      const map=await codecResponse.json();
      // Baseline modules work without SharedArrayBuffer on private HTTP origins.
      const getWasm=(type,id)=>{
        let path;
        if(type==='decoder'){
          const name=map.codecs[id]||(id>map.pcmFirst&&id<=map.pcmLast?'pcm':id>=map.adpcmFirst&&id<=map.adpcmLast?'adpcm':null);
          if(!name)return null;
          path='decode/'+name+'.wasm';
        }else path=type==='resampler'?'resample/resample.wasm':'stretchpitch/stretchpitch.wasm';
        return new URL('player/wasm/'+path,document.baseURI||location.href).href;
      };
      const next=new AVPlayer({container:box,getWasm,
        enableWorker:true,enableAudioWorklet:false,checkUseMSE:()=>true,preLoadTime:1,
        fullscreenDom:box,ui:{hasFolder:false,hasHeader:false,hasFooter:true}});
      player=next;
      next.on('error',()=>{if(current===sequence&&!disposed)fail();});
      next.on('firstVideoRendered',()=>{firstFrame=true;clearTimeout(frameTimer);});
      next.on('playing',()=>{
        if(current!==sequence||disposed)return;
        status.textContent='正在播放原始流，手机未转换视频';
        clearTimeout(frameTimer);
        const audioOnly=['mp3','flac','wav','aac','m4a','ogg','opus','ape','wma'].includes((box.dataset.ext||'').toLowerCase());
        if(!next.isMSE()&&!audioOnly)frameTimer=setTimeout(()=>{
          // PLAYING may precede MSE initialization. Recheck at the deadline:
          // MSE renders through <video> and does not emit firstVideoRendered.
          if(current===sequence&&!disposed&&!firstFrame&&!next.isMSE()){fail();next.stop().catch(()=>{});}
        },15000);
      });
      next.on('paused',()=>{clearTimeout(frameTimer);if(current===sequence&&!disposed)status.textContent='已暂停，点击播放可继续';});
      next.on('ended',()=>{clearTimeout(frameTimer);if(current===sequence&&!disposed)status.textContent='播放结束';});
      next.on('time',value=>{
        if(current!==sequence||disposed)return;
        if(!seekbar?.isInteracting())clock.textContent=time(value)+' / '+time(next.getDuration());
        seekbar?.update(value);
        if(next.isMSE()&&Number(value)>0&&(next.getStatus()===5||next.getStatus()===6)){status.dataset.error='false';status.textContent='正在播放原始流，手机未转换视频';}
      });
      await timed(next.load(new URL(box.dataset.media||'media',document.baseURI||location.href).href,{ext:box.dataset.ext||undefined,maxProbeDuration:3}),30000);
      if(current!==sequence||disposed){await next.destroy();return;}
      seekbar=window.XlistSeekBar?.create({container:box,player:next,
        onPreview:(value,duration)=>{if(current===sequence&&!disposed)clock.textContent=time(value)+' / '+time(duration);},
        onStart:(value,slow)=>{if(current===sequence&&!disposed){play.disabled=true;status.textContent=slow?'定位较慢，正在等待视频数据；可点击重新连接重试':'正在定位到 '+time(value)+'…';}},
        onFinish:()=>{if(current===sequence&&!disposed){play.disabled=false;status.textContent=next.getStatus()===8?'已定位，点击播放可继续':'已定位，继续播放';}},
        onError:error=>{
          if(current!==sequence||disposed)return;
          if(error?.name==='NotAllowedError'){status.textContent='请先点击播放，再调整进度';play.disabled=false;return;}
          fail();status.textContent=error?.name==='SeekTimeout'?'定位超时，请点击重新连接后重试':'当前视频定位失败，请点击重新连接后重试';
          if(seekbar){seekbar.destroy();seekbar=null;}next.destroy().catch(()=>{});player=null;
        },
        seek:async value=>{
          if(next.getStatus()===4){await timed(next.play(),20000);await next.pause();}
          if(current!==sequence||disposed)throw Error('disposed');
          status.textContent='正在定位到 '+time(value)+'…';
          await next.seek(BigInt(value));
        }});
      gestures=window.XlistPlaybackGestures?.create({container:box,
        getVolume:()=>next.getVolume(),setVolume:value=>next.setVolume(value),
        onSwitch:direction=>window.XlistPlaylist?.switchVideo(direction)??false});
      play.disabled=false;status.textContent='已读取原始流，点击播放即可观看';
      clock.textContent='00:00 / '+time(next.getDuration());
      if(new URL(location.href).searchParams.get('play')==='1'){
        try{await timed(next.play(),20000);}
        catch(error){if(error?.name==='NotAllowedError'){status.textContent='已切换文件，点击播放即可继续';}else throw error;}
      }
    }catch(_){if(!disposed&&current===sequence){fail();if(seekbar){seekbar.destroy();seekbar=null;}if(player)player.destroy().catch(()=>{});player=null;}}
    finally{busy=false;retry.disabled=false;}
  }
  play.onclick=async()=>{
    if(!player||busy||disposed)return;
    busy=true;play.disabled=true;
    try{if(player.getStatus()===5||player.getStatus()===6)await player.pause();else await timed(player.play(),20000);}
    catch(_){fail();if(seekbar){seekbar.destroy();seekbar=null;}if(player)player.destroy().catch(()=>{});player=null;}
    finally{busy=false;play.disabled=player===null||status.dataset.error==='true';}
  };
  retry.onclick=connect;
  if(fullscreen)fullscreen.onclick=async()=>{
    try{
      if(document.fullscreenElement)await document.exitFullscreen();
      else if(box.requestFullscreen)await box.requestFullscreen();
      else{const video=box.querySelector('video');if(video?.webkitEnterFullscreen)video.webkitEnterFullscreen();else throw Error('fullscreen_unavailable');}
    }catch(_){if(status.dataset.error!=='true')status.textContent='请使用播放器内的全屏按钮，或将手机横放观看';}
  };
  window.addEventListener('pagehide',()=>{disposed=true;sequence++;clearTimeout(frameTimer);if(gestures){gestures.destroy();gestures=null;}if(seekbar){seekbar.destroy();seekbar=null;}for(const cancel of deadlines)cancel();deadlines.clear();if(player)player.destroy().catch(()=>{});player=null;});
  window.addEventListener('pageshow',event=>{if(event.persisted)location.reload();});
  connect();
})();
