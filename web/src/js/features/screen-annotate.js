/* ============================================================
   屏幕批注模式（macOS）
   · 底栏「批注屏幕」入口 → 通知 AppKit 宿主收起黑板窗口，显示全屏透明批注层
   · 宿主悬浮底栏（与黑板同款）里点画笔 / 橡皮自动开始批注；
     停止批注分「停止并保留 / 停止并清屏 / 返回黑板」三个按钮，由宿主原生底栏完成
   · 宿主通过 window.EN10Screen.onNative / postMessage 回传状态；
     web/index.html 的 iframe 外壳负责把消息转发给真正的页面
   ============================================================ */
(function(){
  var active = false;
  var pendingReply = null;
  var pendingTimer = 0;
  var pageFullscreenBeforeAnno = false;
  var starting = false;

  function isPageFullscreen(){
    return !!(document.fullscreenElement || document.webkitFullscreenElement);
  }

  /* 网页全屏时先退出全屏（等 WebKit 把页面搬回黑板窗口），再通知宿主启动批注 */
  function beginAnnotation(){
    if(active || starting) return;
    if(isPageFullscreen()){
      pageFullscreenBeforeAnno = true;
      starting = true;
      var finished = false;
      var finish = function(){
        if(finished) return;
        finished = true;
        starting = false;
        request('start');
      };
      var safety = setTimeout(finish, 300);
      try{
        var p = document.exitFullscreen ? document.exitFullscreen() : null;
        if(p && typeof p.then === 'function'){
          p.then(function(){
            clearTimeout(safety);
            setTimeout(finish, 40);
          }).catch(function(){
            clearTimeout(safety);
            finish();
          });
        } else {
          setTimeout(function(){ clearTimeout(safety); finish(); }, 140);
        }
      }catch(e){
        clearTimeout(safety);
        setTimeout(finish, 60);
      }
      return;
    }
    request('start');
  }

  /* 返回黑板后，如果进入批注前是网页全屏就恢复全屏；
     脚本无权重新进入全屏时，让原生宿主把黑板窗口切回全屏兜底 */
  function restorePageFullscreen(){
    if(!pageFullscreenBeforeAnno) return;
    pageFullscreenBeforeAnno = false;
    setTimeout(function(){
      var el = document.documentElement;
      var req = el && (el.requestFullscreen || el.webkitRequestFullscreen);
      if(!req){ request('restoreFullscreen'); return; }
      try{
        var result = req.call(el);
        if(result && typeof result.then === 'function'){
          result.catch(function(){ request('restoreFullscreen'); });
        } else {
          setTimeout(function(){
            if(!isPageFullscreen()) request('restoreFullscreen');
          }, 650);
        }
      }catch(e){
        request('restoreFullscreen');
      }
    }, 90);
  }

  function directBridge(){
    try{
      if(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.en10Screen){
        return window.webkit.messageHandlers.en10Screen;
      }
    }catch(e){}
    return null;
  }

  function parentWindow(){
    try{ return (window.parent && window.parent !== window) ? window.parent : null; }
    catch(e){ return null; }
  }

  function toastUnsupported(){
    if(window.EN10 && EN10.toast) EN10.toast('屏幕批注仅支持 Mac 桌面版', 'fa-display');
  }

  function toastStopped(){
    if(window.EN10 && EN10.toast) EN10.toast('已停止屏幕批注', 'fa-display');
  }

  /* 发消息给原生宿主：
     direct = 页面自己或父页面直接持有 WKWebView 桥；
     relay  = 交给 web/index.html 外壳中继（宿主是否在线由 bridge 回执告知）；
     none   = 普通浏览器，没有宿主。 */
  function send(action, payload){
    var msg = { action: action };
    if(payload){
      for(var k in payload){
        if(Object.prototype.hasOwnProperty.call(payload, k)) msg[k] = payload[k];
      }
    }

    var h = directBridge();
    if(h){ try{ h.postMessage(msg); return 'direct'; }catch(e){} }

    var p = parentWindow();
    if(p){
      try{
        if(p.webkit && p.webkit.messageHandlers && p.webkit.messageHandlers.en10Screen){
          p.webkit.messageHandlers.en10Screen.postMessage(msg);
          return 'direct';
        }
      }catch(e){}
      try{
        p.postMessage({ source:'en10-whiteboard', payload:msg }, '*');
        return 'relay';
      }catch(e){}
    }
    return 'none';
  }

  function request(action, payload){
    var mode = send(action, payload);
    if(mode === 'direct') return;
    if(mode === 'none'){ toastUnsupported(); return; }
    /* relay：外壳收到后会立即转发给宿主并回 bridge 消息；收不到回执或没有宿主就提示 */
    pendingReply = function(ok){ if(!ok) toastUnsupported(); };
    if(pendingTimer) clearTimeout(pendingTimer);
    pendingTimer = setTimeout(function(){
      pendingReply = null;
      pendingTimer = 0;
      toastUnsupported();
    }, 700);
  }

  function setActive(on){
    active = !!on;
    document.body.classList.toggle('screen-annotating', active);
    var entry = document.getElementById('tool-screen');
    if(entry){
      entry.classList.toggle('on', active);
      entry.setAttribute('aria-pressed', active ? 'true' : 'false');
    }
  }

  function handleNative(msg){
    if(!msg || typeof msg !== 'object') return;
    if(msg.event === 'bridge'){
      var ok = !!msg.available;
      var cb = pendingReply;
      pendingReply = null;
      if(pendingTimer){ clearTimeout(pendingTimer); pendingTimer = 0; }
      if(cb) cb(ok);
      return;
    }
    if(msg.event === 'started'){
      starting = false;
      setActive(true);
      return;
    }
    if(msg.event === 'stopped'){
      var wasActive = active;
      setActive(false);
      if(wasActive) toastStopped();
      restorePageFullscreen();
    }
  }

  var entryBtn = document.getElementById('tool-screen');
  if(entryBtn){
    entryBtn.addEventListener('click', function(e){
      e.stopPropagation();
      if(window.EN10){
        if(EN10.closeSubmenu) EN10.closeSubmenu();
      }
      if(window.EN10Tiles && EN10Tiles.close) EN10Tiles.close(true);
      if(active) request('stop');
      else beginAnnotation();
    });
  }

  window.addEventListener('message', function(e){
    handleNative(e.data);
  });

  window.addEventListener('beforeunload', function(){
    if(active) send('stop');
  });

  window.EN10Screen = {
    onNative: handleNative,
    isActive: function(){ return active; },
    isAvailable: function(){
      if(directBridge()) return true;
      var p = parentWindow();
      try{
        return !!(p && p.webkit && p.webkit.messageHandlers && p.webkit.messageHandlers.en10Screen);
      }catch(e){ return false; }
    },
    start: function(){ if(!active) beginAnnotation(); },
    stop: function(){ if(active) request('stop'); },
    toggle: function(){ if(active) request('stop'); else beginAnnotation(); },
    /* 原生黑板窗口全屏切换（设置 → 全屏模式） */
    toggleFullscreen: function(){ send('toggleFullscreen'); }
  };
})();