/* ============================================================
   iPad / iOS 26 液态玻璃底栏（真实折射版）
   参考 https://github.com/xiaofangstudio/liquid-glass-web
   · 用内缩圆角矩形 SDF 生成 R/G 位移贴图，交给 backdrop-filter 的
     SVG feDisplacementMap 折射背后的画面，再叠 blur / contrast /
     brightness / saturate，形成玻璃棱边的真实弯折与厚薄感。
   · Chrome / Edge 与新版 WebKit（macOS 26+ / iOS 26+ 的 Safari / WKWebView）
     支持 backdrop-filter: url(#filter)；旧浏览器自动退回 css/app.css
     里的清透毛玻璃 + 棱边色散降级。
   ============================================================ */
(function(){
  'use strict';

  var PARAMS = {
    ref: 1.0,      // 折射率
    edge: 1.0,     // 折射圈厚度
    rad: 0.6,      // 形状圆角
    tint: 0.08,    // 玻璃染色
    blur: 0.25,    // 背景模糊
    sdfW: 0.3,     // 与参考实现一致的内缩矩形半宽（归一化）
    sdfH: 0.2
  };

  var SVGNS = 'http://www.w3.org/2000/svg';
  var XLINK = 'http://www.w3.org/1999/xlink';
  var FILTER_ID = 'lg-toolbar-filter';
  var MAP_ID = FILTER_ID + '-map';

  function smoothStep(a, b, t){
    t = Math.max(0, Math.min(1, (t - a) / (b - a)));
    return t * t * (3 - 2 * t);
  }

  function roundedRectSDF(x, y, w, h, r){
    var qx = Math.abs(x) - w + r;
    var qy = Math.abs(y) - h + r;
    return Math.min(Math.max(qx, qy), 0) +
      Math.sqrt(Math.max(qx, 0) * Math.max(qx, 0) + Math.max(qy, 0) * Math.max(qy, 0)) - r;
  }

  function canRefract(){
    if (!window.CSS || !window.CSS.supports) return false;
    try {
      /* 用 CSS.supports 实测内核是否接受 SVG 位移滤镜作为 backdrop-filter；
         不支持的内核直接走 CSS 降级，不会出现底栏失去模糊的情况 */
      return CSS.supports('backdrop-filter', 'url(#' + FILTER_ID + ')') ||
             CSS.supports('-webkit-backdrop-filter', 'url(#' + FILTER_ID + ')');
    } catch (e) {
      return false;
    }
  }

  function init(){
    var toolbar = document.getElementById('bottom-toolbar');
    if (!toolbar || toolbar.__lgInit || !canRefract()) return;
    toolbar.__lgInit = true;

    /* ---- 隐藏 SVG filter ---- */
    var svg = document.createElementNS(SVGNS, 'svg');
    svg.setAttribute('width', '0');
    svg.setAttribute('height', '0');
    svg.setAttribute('aria-hidden', 'true');
    svg.style.cssText = 'position:fixed;top:0;left:0;width:0;height:0;pointer-events:none;';

    var defs = document.createElementNS(SVGNS, 'defs');
    var filter = document.createElementNS(SVGNS, 'filter');
    filter.setAttribute('id', FILTER_ID);
    filter.setAttribute('filterUnits', 'userSpaceOnUse');
    filter.setAttribute('x', '0');
    filter.setAttribute('y', '0');
    filter.setAttribute('colorInterpolationFilters', 'sRGB');

    var feImage = document.createElementNS(SVGNS, 'feImage');
    feImage.setAttribute('id', MAP_ID);
    feImage.setAttribute('preserveAspectRatio', 'none');

    var feDisp = document.createElementNS(SVGNS, 'feDisplacementMap');
    feDisp.setAttribute('in', 'SourceGraphic');
    feDisp.setAttribute('in2', MAP_ID);
    feDisp.setAttribute('xChannelSelector', 'R');
    feDisp.setAttribute('yChannelSelector', 'G');

    filter.appendChild(feImage);
    filter.appendChild(feDisp);
    defs.appendChild(filter);
    svg.appendChild(defs);

    var canvas = document.createElement('canvas');
    var ctx = canvas.getContext('2d');

    var lastW = 0, lastH = 0, applied = false, raf = 0;

    function buildMap(W, H){
      canvas.width = W;
      canvas.height = H;
      var image = ctx.createImageData(W, H);
      var data = image.data;
      var raw = new Float32Array(W * H * 2);
      var maxScale = 0;
      var strength = 1;
      var edgeOff = 0.15 / PARAMS.edge / strength;

      var x, y, i = 0;
      for (y = 0; y < H; y++){
        for (x = 0; x < W; x++){
          var ix = x / W - 0.5;
          var iy = y / H - 0.5;
          var d = roundedRectSDF(ix, iy, PARAMS.sdfW, PARAMS.sdfH, PARAMS.rad);
          var disp = smoothStep(0.8, 0, d - edgeOff);
          var s = smoothStep(0, 1, disp);
          var px = (ix * s + 0.5) * W;
          var py = (iy * s + 0.5) * H;
          var dx = px - x;
          var dy = py - y;
          raw[i++] = dx;
          raw[i++] = dy;
          var adx = Math.abs(dx), ady = Math.abs(dy);
          if (adx > maxScale) maxScale = adx;
          if (ady > maxScale) maxScale = ady;
        }
      }
      maxScale *= 0.5;
      if (maxScale < 0.0001) maxScale = 0.0001;

      var j = 0, k = 0;
      for (i = 0; i < raw.length; i += 2){
        data[j++] = Math.max(0, Math.min(255, (raw[i] / maxScale + 0.5) * 255));
        data[j++] = Math.max(0, Math.min(255, (raw[i + 1] / maxScale + 0.5) * 255));
        data[j++] = 0;
        data[j++] = 255;
      }
      ctx.putImageData(image, 0, 0);
      return { url: canvas.toDataURL('image/png'), scale: maxScale * PARAMS.ref };
    }

    function apply(){
      raf = 0;
      var W = Math.max(2, Math.round(toolbar.offsetWidth));
      var H = Math.max(2, Math.round(toolbar.offsetHeight));
      if (applied && W === lastW && H === lastH) return;
      lastW = W;
      lastH = H;

      filter.setAttribute('width', String(W));
      filter.setAttribute('height', String(H));
      feImage.setAttribute('width', String(W));
      feImage.setAttribute('height', String(H));

      var map = buildMap(W, H);
      feImage.setAttributeNS(XLINK, 'href', map.url);
      feImage.setAttribute('href', map.url);
      feDisp.setAttribute('scale', String(map.scale));

      if (!svg.parentNode) document.body.appendChild(svg);
      toolbar.style.setProperty(
        '--lg-backdrop',
        'url(#' + FILTER_ID + ') blur(' + PARAMS.blur + 'px) contrast(1.2) brightness(1.05) saturate(1.1)'
      );
      toolbar.classList.add('lg-refract');
      applied = true;
    }

    function schedule(){
      if (raf) return;
      raf = window.requestAnimationFrame ? window.requestAnimationFrame(apply) : setTimeout(apply, 16);
    }

    /* 底栏宽度会随工具数量 / 紧凑模式 / 字号变化，尺寸变了就重建位移贴图 */
    if (window.ResizeObserver){
      new ResizeObserver(schedule).observe(toolbar);
    } else {
      window.addEventListener('resize', schedule);
    }
    window.addEventListener('load', schedule);
    /* 立即构建首帧，避免页面在后台 / 未激活时 rAF 未触发导致底栏一直没有折射 */
    apply();

    /* 体积光：光标划过玻璃时，一点柔和光线跟着指尖走（参考仓库 illumination） */
    toolbar.addEventListener('pointermove', function(e){
      if (!toolbar.classList.contains('lg-refract')) return;
      var rect = toolbar.getBoundingClientRect();
      if (!rect.width || !rect.height) return;
      toolbar.style.setProperty('--lg-x', ((e.clientX - rect.left) / rect.width * 100) + '%');
      toolbar.style.setProperty('--lg-y', ((e.clientY - rect.top) / rect.height * 100) + '%');
      toolbar.classList.add('lg-lit');
    }, { passive: true });
    toolbar.addEventListener('pointerleave', function(){
      toolbar.classList.remove('lg-lit');
    });

    window.LiquidGlassToolbar = {
      refresh: schedule,
      params: PARAMS,
      enabled: true
    };
  }

  if (document.readyState === 'loading'){
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();