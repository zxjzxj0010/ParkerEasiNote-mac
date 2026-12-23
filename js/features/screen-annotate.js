/* ============================================================
   屏幕批注模式（macOS）
   · 底栏「批注屏幕」入口 → 通知 AppKit 宿主收起黑板窗口，显示全屏透明批注层
   · 宿主悬浮工具栏里点任意画笔 / 橡皮自动开始批注；批注中底栏出现「停止批注」
   · 宿主通过 window.EN10Screen.onNative / postMessage 回传状态；
     web/index.html 的 iframe 外壳负责把消息转发给真正的页面
   ============================================================ */
(function(){
  var active = false;
  var pendingReply = null;
  var pendingTimer = 0;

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
    var stop = document.getElementById('tool-screen-stop');
    if(stop) stop.style.display = active ? 'flex' : 'none';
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
      setActive(true);
      return;
    }
    if(msg.event === 'stopped'){
      var wasActive = active;
      setActive(false);
      if(wasActive) toastStopped();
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
      else request('start');
    });
  }

  var stopBtn = document.getElementById('tool-screen-stop');
  if(stopBtn){
    stopBtn.addEventListener('click', function(e){
      e.stopPropagation();
      request('stop');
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
    start: function(){ if(!active) request('start'); },
    stop: function(){ if(active) request('stop'); },
    toggle: function(){ if(active) request('stop'); else request('start'); }
  };
})();