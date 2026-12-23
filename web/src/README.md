<p align="center">
  <img src="assets/img/logo.png" width="96" alt="ParkerEasiNote10">
</p>

<h1 align="center">ParkerEasiNote10 · 快捷白板</h1>

<p align="center"><b>让板书成为画面里唯一的主角</b></p>

<p align="center">
  <img alt="version" src="https://img.shields.io/badge/version-10.3.5-2DC360">
  <img alt="license" src="https://img.shields.io/badge/license-MIT-2C6BE0">
  <img alt="build" src="https://img.shields.io/badge/web%20build-none-brightgreen">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-11%2B%20native-000000">
</p>

ParkerEasiNote10（快捷白板10）是一个**离线优先的课堂白板**：网页部分用纯 HTML / CSS / JavaScript 写成，没有构建步骤、没有后端、没有 CDN 依赖；macOS 版额外提供一个原生 AppKit + WKWebView 外壳，以及**全屏屏幕批注模式**——你不仅可以在黑板窗口里写字，也可以直接把整块屏幕当成黑板来批注。

> 面向「一台讲台电脑 + 一块触屏 / 数位板」的真实课堂，而不是通用绘图软件。**只提供 macOS 桌面版，不提供 Windows 版**；网页版可在任意现代浏览器中直接打开。

---

## 目录

- [一、这是什么](#一这是什么)
- [二、屏幕批注模式（macOS）](#二屏幕批注模式macos)
- [三、快速开始](#三快速开始)
- [四、功能地图](#四功能地图)
- [五、使用手册](#五使用手册)
- [六、实现原理](#六实现原理)
- [七、目录结构](#七目录结构)
- [八、二次开发与构建](#八二次开发与构建)
- [九、已知限制](#九已知限制)
- [十、常见问题](#十常见问题)
- [十一、致谢与许可](#十一致谢与许可)

---

## 一、这是什么

### 定位

把老师上课真正会用的几件事做在一页里：

- **写**：低延迟手写、压感笔锋、手势橡皮、多点并行书写、套索元素化改板书；
- **批注屏幕（macOS）**：退出黑板窗口，在全屏透明覆盖层上直接圈画任意应用 / 课件 / 视频，底栏常驻，随时暂停、清屏或返回黑板；
- **讲**：打开现成的 PPT / Word / PDF，PPT 与 PDF 可直接圈画，Word 分页阅读并可批注；
- **备**：页面排版、加图形文字图片、打包成 `.pnbx`，下次直接放映；
- **补**：计时、板中板、随机点名、视频展台，以及汉字 / 拼音 / 古诗 / 几何 / 函数 / 公式 / 化学 / 3D 星球 / 思维导图 / 钢琴等学科与创作工具；
- **总结**（可选）：接任意 OpenAI 兼容接口，把整页板书截图或圈选区域丢进去总结、提问。

### 特点一览

| 方面 | 说明 |
| --- | --- |
| 网页版运行 | 双击 `index.html`，或任意静态服务器托管 |
| macOS 版 | 原生 `WKWebView` 壳 + 全屏屏幕批注层，通用二进制（Apple Silicon + Intel），最低 macOS 11 |
| 依赖 | 全部本地化（JSZip / PDF.js / Three.js / MathJax / Font Awesome / face-api） |
| Web 构建 | 无。改完文件刷新即生效 |
| 账号体系 | **无登录、无账号、无云同步**；数据全部留在本机 |
| 首页 / 启动页 | 新建板书、屏幕批注、打开课件、打开文档、视频展台 5 个入口 + 最近板书（最多 100 条） |
| 界面风格 | 黑板底栏与屏幕批注底栏均采用 iOS 26 式「液态玻璃」：黑板在 Chromium / 新版 WebKit 下用 SVG 位移贴图做真实折射，原生批注底栏在 macOS 26+ 直接用系统 `NSGlassEffectView`（与 iOS 26 同源），旧系统用 `NSVisualEffectView` + CoreGraphics 棱边玻璃 |
| 存储 | 板书存档走 IndexedDB（自动保存最近 100 条），设置与单板快照走 `localStorage` |
| 网络 | 默认零请求；仅「检查更新」「AI」「物理/化学实验外链」会联网，且都可不用 |
| 版本 | 当前 `10.3.5`（本仓库在此基础上加入并完善 macOS 屏幕批注与液态玻璃底栏） |

### 最近更新

**屏幕批注与液态玻璃（macOS 原生）**

- 底栏新增「批注屏幕」入口，启动页（欢迎页）同步新增「屏幕批注」大按钮；
- 批注层一比一复现黑板的多点触控与手掌橡皮：每指独立平滑 / 速度压力 / 补点 / 收笔，多指并行书写，第二根手指不误判手掌，手势橡皮阈值 / 自适应基线 / 橡皮宽度 / 圆环光标与黑板一致；橡皮二级面板提供「手势橡皮（笔模式可用）」开关与「触发灵敏度」滑杆；
- 屏幕批注底栏与黑板底栏统一为 iOS 26 式液态玻璃：黑板底栏在 Chrome / Edge 与新版 WebKit（macOS 26+ / iOS 26+ 的 Safari / WKWebView）下用 SVG `feDisplacementMap` 做真实背景折射（参考 [liquid-glass-web](https://github.com/xiaofangstudio/liquid-glass-web)），不支持的内核退回清透毛玻璃 + 棱边色散；原生批注底栏在 macOS 26+ 直接使用系统 `NSGlassEffectView`（`Regular` 深色外观 + `effectIsInteractive`，与 iOS 26 液态玻璃同源），旧系统用 `NSVisualEffectView` + CoreGraphics 绘制清透玻璃、棱边色散、底部内阴影；
- 原生批注底栏动画对齐 iOS 26 官方感受：切换选中项时玻璃指示块左右边缘走两组独立弹簧（前缘先走、后缘稍慢，拖动中拉长并上下压扁，到站回弹聚拢），选中图标轻弹一下，整条玻璃底栏被“拨动”时做一次极轻的液波形变，按钮按住果冻压扁、松手欠阻尼弹回，底栏入场由底部凝聚弹出，光标划过带随指柔光；
- 首次进入屏幕批注默认停在「停止并清屏」态（绿色高亮在「停止并清屏」上、不拦截屏幕、无墨迹）；点画笔 / 橡皮自动开始批注并恢复正常工具高亮；
- 修复真实鼠标 / 触屏在批注中无效：收起黑板后显式把应用拉回前台并让覆盖层成为 key/main window（同时禁用系统自动终止）；不再按 `NSEventSubtypeTouch` 直接丢弃鼠标事件——只有当直接触控手势识别器确实收到活跃 `NSTouch` 时才忽略系统合成的鼠标事件，远程触控 / 只上报 `subtype=Touch` 的触控设备会按普通单指针正常绘制；点击后台底栏先激活应用，画布落笔时自动把覆盖层切为 key window，避免“合成事件能画、真实鼠标和触屏没反应”；
- 黑板处于全屏时点击屏幕批注，先退出全屏再进入批注；返回黑板后自动恢复全屏（同时兼容网页 `document.fullscreenElement` 全屏并在必要时由宿主兜底切回窗口全屏）；
- 点「停止并保留」/「停止并清屏」后，底栏绿色高亮会移动到刚按下的停止按钮上，再次点画笔 / 橡皮开始批注时回到工具高亮；
- 停止批注拆成三个按钮：**停止并保留**、**停止并清屏**、**返回黑板**；批注过程与批注间歇期悬浮底栏都保留在屏幕上；
- 左下角菜单「关闭白板」与关闭主窗口（左上角红点 / `Cmd+W`）都会真正退出并结束进程：页面通过 `en10Screen` 桥发送 `{action:'exit'}`，宿主调用 `NSApp terminate:`；屏幕批注收起黑板只用 `orderOut:`，不会误触发退出；
- 删除账号登录入口；批注模式画笔默认红色 4px，笔锋、多点触控、手掌橡皮等与黑板一致；
- 仅实现 macOS 版，不关注 Windows 兼容性。

**10.3.5**

- 加载存档修复界面缩放（125% / 150%）下启动页被放大出屏的问题，转屏 / 改缩放会自动重新适配；
- 橡皮与撤销支持长按 620ms 快速清屏（可撤销找回）；
- 画笔与形状二级菜单合并为同一套面板，右上角图钉可钉在画布上并拖动；
- 形状补齐到 28 种，图标改为真实几何预览。

---

## 二、屏幕批注模式（macOS）

屏幕批注只在 macOS 桌面版提供；网页版点击入口会提示「屏幕批注仅支持 Mac 桌面版」。

### 入口与流程

1. 在黑板底栏点击 **「批注屏幕」**，或在启动页点击 **「屏幕批注」**；若黑板窗口正处于全屏（绿色按钮的原生全屏，或网页全屏），会先退出全屏再进入批注；
2. 宿主收起黑板窗口，在全部屏幕上方铺一层**全屏透明覆盖层**，并显示悬浮底栏（位置可拖动，自动记住）；同时把应用保持在前台，保证真实鼠标、触控屏和压感笔都能落到批注层；
3. 刚进入时默认停在 **「停止并清屏」** 态：不拦截屏幕、画布为空，底栏绿色高亮停在「停止并清屏」按钮上；鼠标 / 触摸会直接落到下层应用；**点击底栏的画笔或橡皮后自动开始批注**，高亮随之回到当前工具（笔默认红色）；
4. 批注过程中与批注间歇期，悬浮底栏始终保留在屏幕上：点「停止并保留」/「停止并清屏」后覆盖层进入穿透态，可以直接操作下层应用，再点底栏画笔 / 橡皮又自动恢复捕获；
5. 点「返回黑板」回到黑板窗口并清屏；若进入批注前黑板是全屏，返回后自动恢复全屏。

### 批注底栏与二级面板

底栏与黑板底栏保持同款胶囊布局、交互与 iPad 液态玻璃外观，共 7 个按钮 + 1 条分隔线：

| 位置 | 按钮 | 说明 |
| --- | --- | --- |
| 1 | 画笔 | 默认红色 4px；再次点击打开 / 收起画笔面板；自动开始批注 |
| 2 | 橡皮 | 再次点击打开 / 收起橡皮面板；自动开始批注 |
| 3 | 撤销 | 快照式撤销（`⌘Z`） |
| 4 | 清空 | 清空当前批注（可撤销） |
| — | 分隔线 | — |
| 5 | 停止并保留 | 停止批注，**保留墨迹在屏幕上**，不返回黑板（`Esc` 同此行为） |
| 6 | 停止并清屏 | 停止批注并清除全部墨迹，不返回黑板 |
| 7 | 返回黑板 | 停止批注、清屏并回到黑板窗口 |

> 高亮规则：首次进入默认高亮「停止并清屏」；批注中高亮跟随当前工具（画笔 / 橡皮）；点击「停止并保留」或「停止并清屏」后，绿色指示块以液态拉伸动画滑到对应的停止按钮上并停住，不再停在画笔上；再次点击画笔 / 橡皮开始批注时高亮回到工具。

两个二级面板均支持右上角图钉固定到屏幕、拖动、`×` 关闭：

- **画笔面板**：8 色色块、粗细 1–24px 滑杆；
- **橡皮面板**：全部擦除、橡皮大小 12–180px 滑杆、**手势橡皮（笔模式可用）** 开关、**触发灵敏度** 0–100 滑杆（显示「关闭 / 迟钝 N / 适中 N / 灵敏 N」）。灵敏度拖到 0 自动关闭开关，重新打开会恢复适中 50。

### 多点触控与手势橡皮（与黑板一致）

| 能力 | 实现行为 |
| --- | --- |
| 多指并行书写 | 每个 pointer（鼠标 / 数位板 / 每根 direct touch）拥有独立的平滑坐标、速度、压力与笔迹，互不串线，可同时写多条线 |
| 平滑 / 补点 | 画笔指数平滑 `k = min(0.94, 0.62 + rawDist × 0.055)`，大间隔补最多 6 个中间点；橡皮固定 `0.92` |
| 笔锋 / 压力 | 笔模式速度模拟压力 `clamp(0.94 − v × 0.46, 0.42, 0.94)`，再做 `0.72 / 0.28` 平滑；数位板 / 压感笔优先使用原生压力（0<p<1 且 ≠0.5） |
| 手掌 / 大接触面当橡皮 | 笔模式下，笔迹中几乎没有活跃触点时，大接触面积直接作为手势橡皮；**抬手自动回到笔**，不改变当前工具；已有手在写时第二根手指落下不判手掌 |
| 阈值 / 自适应基线 | `阈值 = max(14, 基线 × (2.55 − 灵敏度/100 × 1.35))`；初始基线 24，普通落笔按 `0.82 / 0.18` 指数更新；每次开始批注重置基线 |
| 手势橡皮宽度 | `max(橡皮大小, min(橡皮大小 × 1.5, 接触面积 × 1.6))`，并显示同款圆环光标 |
| macOS 触控屏近似 | `NSTouch` 不公开接触面积：同一时刻 **3 个以上紧邻触点**（归一化包围盒对角线 ≤ 0.38）合并为一枚手掌指针，按触点数量与扩散度折算等效接触面积，再走同一套阈值公式；分散的多指仍逐指书写 |
| 收笔兜底 | 暂停批注、切换工具、清空、失焦或 `touchesCancelled` 时，把仍在写的笔迹正常提交，避免墨迹卡在画布上 |
| 鼠标 / 数位板 | 继续走原生 mouse / tablet 事件，鼠标永不触发手势橡皮；直接触控活跃时系统合成的 `subtype=Touch` 鼠标事件会被去重，不会在画布上重复画第二笔；没有 `NSTouch` 的远程触控 / 触控笔驱动仍可单指书写 |

设置（手势橡皮开关、灵敏度）通过 `NSUserDefaults` 持久化：`EN10AnnoGestureEraser`、`EN10AnnoGestureSens`、`EN10ScreenToolbarFrame`。

### 液态玻璃底栏

参考 [xiaofangstudio/liquid-glass-web](https://github.com/xiaofangstudio/liquid-glass-web) 的 iOS 26 折射方案实现：

- **黑板底栏**（`js/features/liquid-glass.js` + `css/app.css` + `css/components.css`）：在 Chrome / Edge 与新版 WebKit（macOS 26+ 的 Safari / WKWebView）下，用内缩圆角矩形 SDF 生成 R/G 位移贴图，通过 SVG `feDisplacementMap` + `backdrop-filter: url(#lg-toolbar-filter) blur(.25px) contrast(1.2) brightness(1.05) saturate(1.1)` 对背后的画面做真实折射，再叠 `rgba(255,255,255,.08)` 薄染色、底部内阴影与棱边亮线；指针划过带柔光（体积光），按钮按下 `scale(1.06,.92)` 果冻按压；底栏尺寸变化时 `ResizeObserver` 自动重建位移贴图。不支持 `backdrop-filter: url()` 的旧内核自动降级为清透毛玻璃 + 棱边色散，深色自适应（`body.bar-dark`）保留深色染色保证白底可读；
- **屏幕批注底栏**（`ScreenAnnotation.m`）：macOS 26+ 直接用 AppKit 的 `NSGlassEffectView`（`NSGlassEffectViewStyleRegular`、深色外观、`effectIsInteractive = YES`）获得与 iOS 26 同源的真实折射、悬停响应；旧系统退回 `NSVisualEffectView` + CoreGraphics 自绘清透玻璃胶囊（白色薄染色、左青右粉棱边色散、顶部镜面高光、底部内阴影、1px 亮边）。两种路径共用绿色玻璃指示块与一套 **iOS 26 液态动画**：
  - **液态指示块**：左右边缘分别由欠阻尼弹簧推进（前缘先出发、后缘稍慢），移动过程中指示块被横向拉长、上下压扁，到站回弹聚拢；
  - **图标与底栏回弹**：选中项图标被“吸住”时轻弹一下，整条玻璃底栏做一次极轻的横向拉伸 / 竖向压扁形变波；
  - **果冻按压**：按钮按住时横向张开、纵向压扁，松手沿欠阻尼弹簧回弹过冲后收回；
  - **入场与柔光**：底栏从底部凝聚弹出（缩放弹簧 + 上移 + 淡入），光标划过玻璃时有跟随指针的高光；macOS 27 上同时启用系统 `effectIsInteractive`。

---

## 三、快速开始

### 方式一：网页版直接打开

下载 / 解压后双击根目录 `index.html` 即可。多数功能在 `file://` 下可用；以下三项建议改用本地静态服务器：

- 视频展台（`getUserMedia` 要求安全上下文）
- PDF Web Worker（部分内核会退回主线程解析，速度略慢）
- 启动时更新检查（`file://` 下自动跳过）

```bash
cd ParkerEasiNote-mac
python3 -m http.server 8080
# 浏览器打开 http://localhost:8080
```

也可以把整个目录直接部署到 Nginx / GitHub Pages / 对象存储 / 内网共享盘。摄像头功能需要 HTTPS（`localhost` 除外）。

### 方式二：构建 macOS 桌面版

需要 macOS + Xcode Command Line Tools（`clang`、`sips`、`iconutil`、`hdiutil`、`python3`）。在仓库根目录执行：

```bash
bash desktop-build/macos/build.sh
```

脚本会：

1. 用 `clang -arch arm64 -arch x86_64 -mmacosx-version-min=11.0 -fobjc-arc -O2 -Wall` 编译 `main.m` 与 `ScreenAnnotation.m`；
2. 把 `web/` 原样打进 `EasiNote.app/Contents/Resources/www/`；
3. 生成 App 图标、写入版本号（读取 `web/version.json` → `web/src/version.json` → `version.json`）；
4. 产出：
   - `desktop-build/macos/build/EasiNote.app`
   - `desktop-build/macos/build/EasiNote.dmg`

`.app` 与 `.dmg` 为本地未签名构建，首次打开若被 Gatekeeper 拦截，请右键 → 打开，或在「系统设置 → 隐私与安全性」里放行。`desktop-build/macos/build/` 已在 `.gitignore` 中忽略，验证后可删除。

### 第一次打开建议做三件事

1. 在启动页点 **新建板书** 或 **屏幕批注**；不想每次看到启动页，可在 **设置 → 启动时默认新建板书** 打开开关；
2. 点左下 **菜单 → 设置**，把「界面缩放」调到舒服的比例，并在 **底栏快捷功能** 里挑几个常用工具常驻底栏（最多 5 个）；
3. 在 **设置 → 手势橡皮** 确认开关与灵敏度（默认开启、适中 50），Mac 批注模式的同名开关在橡皮二级面板里。

---

## 四、功能地图

| 模块 | 能力 |
| --- | --- |
| **板书** | 压感笔锋、手势橡皮、多点并行书写、套索选择 / 移动 / 缩放 / 复制 / 删除（元素级）、28 种形状、多页、目录缩略图、撤销（最多 60 步）、背景三色（默认 / 黑 / 白） |
| **屏幕批注（macOS）** | 全屏透明批注层、常驻悬浮底栏、画笔 / 橡皮二级面板、手势橡皮与灵敏度、撤销 / 清空、三态停止（停止后高亮落到停止按钮）、液态玻璃底栏 |
| **启动页** | 新建板书 / 屏幕批注 / 打开课件 / 打开文档 / 视频展台 + 最近板书 100 条（无登录） |
| **屏幕** | 视频展台（缩放、平移、双指捏合、冻结、拍照入新页、多摄像头选择）、当前页导出 PNG |
| **文件** | 打开 `.pptx` / `.docx` / `.pdf` / 图片 / `.txt` / `.md`；PPT 与 PDF 可直接圈画（PDF 追加页），Word 分页阅读并可批注，PPT 音视频使用自绘控件播放 |
| **备课** | 页面排版（图形 / 文字 / 图片 / 层级顺序）、放映、导出与打开 `.pnbx` 课件 |
| **课堂工具** | 计时器（关闭即重置）、板中板、随机点名（可选摄像头人脸框）、视频展台 |
| **学科工具** | 汉字、拼音、古诗词（112 篇）、四线三格、音标、英汉字典、听写、几何画板、函数工具、公式编辑、化学方程式（59 条）、3D 星球、思维导图 |
| **创作** | 形状（28 种）、思维导图、钢琴（演奏 / 录音 / 回放 / 导出 WAV / 滑奏 / 键宽可调）、插入图片、网页扩展 |
| **AI（可选）** | 整页总结、圈选提问、多轮对话、看图；兼容任意 OpenAI 格式接口 |

「更多」按 **6 组 23 项**铺满一屏：

| 分组 | 工具 |
| --- | --- |
| 课堂 | 计时器、板中板、随机点名、视频展台、形状 |
| 语文 | 汉字、拼音、古诗词、听写 |
| 数学 | 几何画板、函数工具、公式编辑 |
| 英语 | 四线三格、音标、英汉字典 |
| 理科 | 化学方程式、3D 星球、物理实验、化学实验 |
| 创作 | 思维导图、钢琴、插入图片、网页扩展 |

> **物理实验 / 化学实验** 是第三方外链（NoBook），必须联网；其余工具全部离线可用。

---

## 五、使用手册

### 5.1 界面

| 位置 | 内容 |
| --- | --- |
| 底部中央 | 画笔、橡皮、选择、撤销、更多、AI 总结、批注屏幕（Mac）以及 0–5 个自定义快捷位 |
| 底部中央（展台 / 文件模式） | 视频展台工具（移动 / 缩放 / 复位 / 冻结 / 拍照 / 切换）；放映 PPT 时多一个板中板 |
| 左下角 | 菜单、视频展台；无登录按钮 |
| 右下角 | 加页、上一页、下一页、目录 |
| 右上角 | 时钟、页码 |
| 启动页 | 品牌标题、5 个大按钮、最近板书网格、关闭按钮 |

### 5.2 书写与手势橡皮

- 笔模式下手掌 / 大接触面可直接擦除，抬手恢复书写；设置里可调手势橡皮开关与灵敏度；
- 多指同时落笔会各画各的，第二根手指不会被判成手掌；
- 一块画布不支持账号与云同步，但没有协作同步。

### 5.3 套索与形状

- 套索选中的笔迹、图形、图片保持**元素级**，可整体拖动、缩放、复制、删除，不是截图；
- 形状面板支持 28 种几何形状：矩形 / 正方形 / 圆角矩形 / 圆 / 椭圆 / 三角形 / 直角三角 / 菱形 / 梯形 / 平行四边形 / 五边形 / 六边形 / 七边形 / 八边形 / 十边形 / 四角星 / 五角星 / 六角星 / 八角星 / 上、下、左、右、双向箭头 / 折角 / 十字 / 心形 / 直线；正方形与圆形拖动自动等宽高；
- 右下角加页 / 翻页 / 目录缩略图管理多页。

### 5.4 文件与备课

- 打开 `.pptx` 可放映、圈画、播放内嵌音视频；`.docx` 分页阅读并可批注；`.pdf` 追加到当前白板后可圈画；
- 备课模式可排版图形 / 文字 / 图片并调整层级，导出 `.pnbx` 下次直接打开；
- Word 批注是屏幕墨迹，不会写回 `.docx`；PDF 导入是追加而不是替换。

### 5.5 快捷操作

| 操作 | 效果 |
| --- | --- |
| 长按橡皮 / 撤销约 620ms | 快速清屏（可撤销找回） |
| `⌘Z` | 撤销（黑板与批注模式均支持） |
| `Esc`（批注模式） | 停止批注并保留墨迹（不返回黑板） |
| 点击底栏画笔 / 橡皮（批注模式） | 自动开始批注 / 打开对应二级面板 |

---

## 六、实现原理

### 6.1 网页白板

- **一张主画布 + 静态层缓存**：已经落笔的元素画进缓存 canvas，落笔过程中只重绘正在写的笔迹，降低延迟；
- **墨水笔锋**：每个采样点带压力，按法线方向生成变宽丝带轮廓，起笔渐入、收笔收锋；
- **手势橡皮**：根据接触面积阈值区分手掌与手指，与「橡皮工具」共用 `destination-out` 擦除路径；
- **撤销**：保存每页元素快照栈，撤销时回退指针并整页恢复；
- **多模式**：同一套页面数组支持白板 / 备课 / PPT / Word / PDF 等模式；文件解析全部在浏览器本地完成；
- **离线**：第三方库全部在 `vendor/`，字体、拼音、古诗、化学方程式数据在 `data/` 与各 feature 内；没有 CDN。

### 6.2 macOS 原生壳与屏幕批注

- `main.m`：AppKit 窗口（默认 1280×800，最小 800×600）+ `WKWebView` 加载 `web/index.html`；`en10Screen` messageHandler 接收页面指令，`onActiveChange` 回传状态；
- `ScreenAnnotation.m`：
  - 全屏透明 `NSPanel` 覆盖层 + 常驻悬浮 `NSPanel` 底栏（macOS 26+ 用系统 `NSGlassEffectView`，旧系统 `NSVisualEffectView` + 自绘液态玻璃）；
  - `EN10AnnoCanvasView`：笔迹 / 橡皮丝带绘制、快照栈、圆环光标、统一 pointer 记录与多点输入；
  - `EN10AnnoTouchGestureRecognizer`：只接收 `NSTouchTypeMaskDirect` 的 `NSGestureRecognizer` 子类，处理触控屏 / Sidecar 的多指与手掌聚簇；鼠标 / 数位板保持 mouse / tablet 事件路径；
  - 输入兼容：不直接丢弃 `NSEventSubtypeTouch` 鼠标事件，仅在直接触控活跃或刚结束 0.18s 内去重；`subtype=1/2/3/4/5` 的远程鼠标 / 触控事件统一走同一条 pointer 绘制路径，并处理“合成鼠标事件先到、`NSTouch` 后到”的竞态（撤掉尚未提交的合成笔迹，交给多指直接触控接管）；
  - 手势橡皮控制器：与黑板 JS 同款阈值、基线、宽度公式和持久化开关；
  - 底栏：8 项工具、绿色指示块（双弹簧液态拉伸）、画笔 / 橡皮二级面板（可图钉固定）、三态停止；点击画笔 / 橡皮才进入捕获态，其余时间穿透；
  - 前台与输入稳定性：收起黑板后先让覆盖层成为 key/main window 并多次显式激活应用（避开 macOS 14+ `activateIgnoringOtherApps:` 失效的问题），并禁用系统自动终止，防止全屏 Space 切换或短暂无可见窗口时进程被回收；非激活状态下点底栏 / 二级面板先激活应用，鼠标落笔时自动让覆盖层成为 key window；
  - 全屏联动：进入前若 `NSWindowStyleMaskFullScreen` 为真，先 `toggleFullScreen:` 退出并监听 `NSWindowDidExitFullScreenNotification` 再启动；返回时记录原状态并恢复全屏；网页全屏路径在 `screen-annotate.js` 里先 `document.exitFullscreen()`，返回后尝试 `requestFullscreen()`，被用户手势策略拒绝时发 `restoreFullscreen` 让宿主切回原生全屏兜底；
- `web/index.html` 是 iframe 外壳，负责把 `web/src` 白板页面的 `postMessage` 转发给 WKWebView；`js/features/screen-annotate.js` 兼容 direct / relay 两种桥接方式。

---

## 七、目录结构

```
ParkerEasiNote-mac/
├── index.html                  白板网页入口（与 web/src/index.html 同步）
├── README.md
├── LICENSE / LICENSE-PRPY / NOTICE
├── version.json                版本与更新说明
├── assets/                     标识、头像、字体、钢琴采样
├── css/
│   ├── tokens.css              设计令牌
│   ├── app.css                 主界面布局 + 底栏液态玻璃
│   ├── components.css          组件（弹窗 / 磁贴 / 学科面板 / 深色底栏）
│   └── tools.css               学科工具内部样式
├── data/                       汉字 / 古诗 / 化学方程式等离线数据
├── js/
│   ├── config.js               品牌、仓库、团队、AI 默认值
│   ├── app.js                  内核（画布、笔迹、手势、撤销、文件、模式）
│   └── features/
│       ├── screen-annotate.js  屏幕批注 Web 桥接（Mac）
│       ├── liquid-glass.js     iOS 26 液态玻璃底栏（SVG 位移折射）
│       ├── archive.js          启动页 + 板书存档（IndexedDB，最近 100 条）
│       ├── toolbar.js          底栏快捷位（最多 5 个）
│       ├── tiles.js            「更多」二级分组菜单（6 组 23 项）
│       ├── keypad.js           气泡小键盘
│       ├── timer.js / board-in-board.js / picker.js / video-stage.js
│       ├── subjects-lang.js / subjects-math.js / subjects-sci.js / subjects-dict.js
│       ├── subject-core.js     学科工具框架 / TTS / 画布导出
│       ├── mindmap.js / piano.js / tts.js / ppt-ext.js
│       ├── ai-cfg.js / about.js / update.js / integrity.js / icons.js
├── desktop-build/
│   └── macos/
│       ├── build.sh            编译通用二进制、组装 .app、打 .dmg
│       ├── Info.plist          Bundle 配置（com.parkerstudio.easinote）
│       ├── main.m              AppKit + WKWebView 壳、Web 消息桥
│       ├── ScreenAnnotation.h / ScreenAnnotation.m
│       │                       屏幕批注覆盖层、悬浮底栏、二级面板、多点触控 / 手势橡皮
├── web/
│   ├── index.html              iframe 外壳（Mac 包里加载的入口）
│   └── src/                    白板页面本体（与根目录页面文件同步，构建时打包）
├── vendor/                     JSZip / PDF.js / Three.js / MathJax / Font Awesome / face-api
├── docs/                       PR 流程与技债说明
├── tests/ + prlib/ + pr.py     PR 工具链及其 Python 测试（独立于白板页面）
└── tools/                      飞书问卷同步 / Gitee 发布辅助脚本
```

> **同步约定**：根目录的 `index.html`、`css/`、`js/`、`assets/`、`data/`、`vendor/`、`version.json`、`README.md` 与 `web/src/` 下的同名文件保持一致；macOS 构建脚本打包的是 `web/`，而 `web/index.html` 通过 iframe 加载 `web/src/index.html`。改完页面记得同步，可用 `diff -q` 检查。

---

## 八、二次开发与构建

### 8.1 统一内核 API：`window.EN10`

所有功能模块通过 `window.EN10` 改白板，不要另建画布：

| API | 说明 |
| --- | --- |
| `EN10.S` / `EN10.D` / `EN10.ctx` | 全局状态 / 常用 DOM / 主画布 2D 上下文 |
| `EN10.getElements()` / `setElements(arr)` | 当前页元素数组（按模式自动路由） |
| `EN10.insertImage(src, w, h, opts)` | 插入图片 |
| `EN10.redraw(reuseCache?)` / `EN10.invalidateInk()` | 重绘 / 标记静态缓存失效 |
| `EN10.pushHistory()` / `resetHistory()` | 提交一步撤销 / 清空历史 |
| `EN10.coords(e)` / `EN10.inkScale()` | 事件坐标 / 设备像素比例 |
| `EN10.openModal(opts)` / `closeModal()` / `toast(msg, icon)` | 通用弹窗与轻提示 |
| `EN10.newBoard()` / `loadBoard(pages, name)` | 新建 / 加载白板 |
| `EN10.openFileDialog(kind)` | 打开文件选择框（`ppt` / `doc` / `pdf`） |
| `EN10.openSettings()` / `setTheme(t)` | 打开设置 / 切换背景 |
| `EN10.saveSnapshot()` | 合成当前画面（含背景） |
| `EN10Archive` | `save / list / load / remove / count / touch / flush`，IndexedDB 存档 |
| `EN10Toolbar` / `EN10Keypad` | 底栏快捷位 / 气泡小键盘 |
| `EN10Screen` | `start / stop / toggle / isActive / isAvailable / onNative`，屏幕批注桥接（仅 Mac 宿主可用） |

### 8.2 屏幕批注桥接

- 宿主 → 页面：`window.EN10Screen.onNative({ event:'started' | 'stopped' | 'bridge', available })`；iframe 场景用 `postMessage({source:'en10-native', ...})` 转发；
- 页面 → 宿主：`window.webkit.messageHandlers.en10Screen.postMessage({action:'start' | 'stop' | 'restoreFullscreen' | 'exit'})`；`restoreFullscreen` 用于网页全屏退出后脚本无权重新进入全屏时，由宿主把黑板窗口切回原生全屏；`exit` 让宿主调用 `NSApp terminate:` 完全退出程序；
- `window.__EN10MacNative === true` 表示页面运行在 Mac 壳内。

### 8.3 修改后的自测

```bash
# 1) 原生快速编译检查（单架构，最快）
clang -arch arm64 -mmacosx-version-min=11.0 -fobjc-arc -O0 -Wall \
  -framework Cocoa -framework WebKit -framework QuartzCore -framework CoreGraphics \
  -o /tmp/easynote_check desktop-build/macos/main.m desktop-build/macos/ScreenAnnotation.m

# 2) 完整构建（通用二进制 + .app + .dmg）
bash desktop-build/macos/build.sh

# 3) 同步检查
diff -q css/app.css web/src/css/app.css
diff -q js/app.js web/src/js/app.js
diff -q README.md web/src/README.md
```

仓库当前没有白板页面的自动化 UI 测试；`tests/` 与 `pytest` 针对的是 `prlib` 工具链。白板改动请按对应功能做真机 / 触屏手测，原生批注层可做离屏渲染与合成事件测试后再清掉 `desktop-build/macos/build/`。

### 8.4 代码约定

- Web 侧以 ES5 为主（兼容老 WebView），新 API 先判断存在性；
- 不引入构建工具与运行时框架；新增依赖必须本地化到 `vendor/`；
- 原生层只维护 macOS（`desktop-build/macos/`），不写 Windows 兼容分支。

---

## 九、已知限制

1. **屏幕批注仅 macOS 桌面版可用**，网页版 / 移动端点击入口只会提示不支持；不提供 Windows 版。
2. **macOS 不公开 `NSTouch` 接触面积**：原生批注层用「同一时刻 3 个以上紧邻触点」聚簇估算等效接触面积来模拟手掌橡皮，可能与真实触屏驱动上报的面积判定存在差异；分散的多指按各自书写处理。鼠标永远不触发手势橡皮。
3. **macOS 原生包未签名 / 未公证**：首次打开需要右键 → 打开或在隐私与安全性中放行。
4. **白板主页不做响应式重排**：有效宽度低于 820px 时底栏切紧凑图标模式；极窄 / 竖屏会提示调「界面缩放」，有效宽度 <560px 时画布忽略书写输入以防误触。
5. **PPT 是近似渲染**：母版继承样式、艺术字、3D 与部分切换动画不还原；元素动画支持 fade / fly / zoom / wipe 四类预设。
6. **Word 导入是重排**：只保留段落、标题、列表、表格、图片；页眉页脚、分栏、文本框、脚注会丢失；Word 批注是屏幕墨迹，不写回 `.docx`。
7. **PDF 按页转图片**：不保留文字层，不能选中搜索；打开 PDF 是追加到当前白板末尾，不是替换。
8. **旧格式 `.ppt` / `.doc` 不支持**，请先另存为 `.pptx` / `.docx`。
9. **板书存档在本机 IndexedDB**（库 `easinote10`，最近 100 条）；清站点数据、换浏览器、无痕模式都会丢；要带走请导出图片或 `.pnbx`。
10. **插入白板的公式、导图、3D 截图是位图**，不能二次编辑文字。
11. **AI 需联网并自备 Key**：不配置就不发请求；物理 / 化学实验为第三方外链，离线打不开；朗读依赖系统语音包。
12. **没有账号 / 登录 / 云同步 / 协作**：多人多指可以在同一块画布上同时写，但不同设备之间不会同步。

---

## 十、常见问题

**Q：双击打开的网页版为什么没有屏幕批注？**

屏幕批注需要 macOS 原生宿主（全屏透明覆盖层与系统级悬浮工具栏是浏览器做不到的）。请用 `bash desktop-build/macos/build.sh` 构建并打开 `EasiNote.app`；网页版不会假装可用，只会提示「屏幕批注仅支持 Mac 桌面版」。

**Q：批注模式点一下屏幕没有反应？**

刚进入批注模式默认停在「停止并清屏」穿透态（底栏高亮就在「停止并清屏」上），此时鼠标点击会落到下层应用，这是为了不挡住你切换要讲的内容；**点击底栏的画笔或橡皮会自动开始捕获批注**，高亮回到画笔 / 橡皮。批注中途点底栏「停止并保留」只会暂停捕获并保留墨迹，底栏仍在屏幕上，再点画笔即可继续。若应用被其它窗口切到后台，点击批注底栏时会自动把应用拉回前台再开始批注。

**Q：黑板全屏时点「批注屏幕」会怎样？**

先退出全屏，等窗口回到桌面后再进入屏幕批注；从批注返回黑板时自动恢复到进入前的全屏状态。

**Q：三个停止按钮有什么区别？**

- **停止并保留**：结束这次捕获，墨迹留在屏幕上，不返回黑板（`Esc` 同效）；
- **停止并清屏**：结束捕获并清空墨迹，仍不返回黑板；
- **返回黑板**：停止批注、清屏并切回黑板窗口。

**Q：为什么手掌擦除没反应？**

先确认橡皮面板里「手势橡皮（笔模式可用）」是开的、触发灵敏度不是 0；使用触屏 / 数位板而不是鼠标；并且当前是笔模式、画布上还没有其他手指正在书写（已有活跃触点时第二根落下按多指书写处理）。如果触屏设备只能上报单个触点，可用三指以上紧邻触点模拟手掌，或直接切换橡皮工具。

**Q：点左下角菜单「关闭白板」后程序没有完全退出？**

已修复：菜单「关闭白板」会通过 `en10Screen` 桥发送 `exit`，宿主调用 `NSApp terminate:` 结束进程；关闭主窗口（红点 / `Cmd+W`）同样会退出程序。屏幕批注期间收起黑板使用 `orderOut:` 而不是关闭窗口，因此不会误触发退出，也不会因关闭主窗口而丢掉批注层。

**Q：网页版打开 PPT / 摄像头报错？**

先确认不是 `.ppt` 旧格式；`file://` 下 fetch / CORS 限制可能导致 PDF、摄像头不可用，改用 `python3 -m http.server 8080`；摄像头需要 HTTPS 或 localhost。

**Q：换台电脑打开存档会错位吗？**

同一份内容不会因 DPR / 界面缩放 / 窗口大小变化而错位，但存档保存的是逻辑坐标，换不同尺寸屏幕不会自动等比缩放；跨设备保持版式请用备课模式导出 `.pnbx`。

**Q：有没有登录、云同步或数据上传？**

没有登录与账号体系。默认不上传；仅手动使用 AI、打开物理 / 化学实验外链、启动时更新检查（可关）会发请求。

---

## 十一、致谢与许可

### 团队

| 成员 | 角色 |
| --- | --- |
| ParkerStudio | UP主 |
| Chevrolet7275 | 设计 |
| 苏易云SYYUN_冲1万粉_ | 策划 |
| 数不清的宇宙 | 研发 |
| 8班课代表 | 研发 |
| 我是电脑糕手 | 研发 |
| PythonWsr | 架构师 |
| 波澜polan | 纯血液态玻璃效果开发 |
| 宸逸leoj | 二创版本开发 |
| SYSTEM-OS-qi | 友情参与 |

### 第三方

[JSZip](https://stuk.github.io/jszip/) · [PDF.js](https://mozilla.github.io/pdf.js/) · [Three.js](https://threejs.org/) · [MathJax](https://www.mathjax.org/) · [Font Awesome](https://fontawesome.com/) · [face-api.js](https://github.com/justadudewhohacks/face-api.js) · 汉字数据源自 Unihan 常用字集。

### 许可

本项目以 **MIT License** 开源，完整文本见 [`LICENSE`](LICENSE)。第三方库遵循各自协议（MathJax / PDF.js 为 Apache-2.0，face-api.js / Three.js / JSZip 为 MIT，Font Awesome Free 图标 CC BY 4.0、字体 SIL OFL 1.1、代码 MIT）。

`pr.py`、`prlib/` 目录与 `docs/PR.md` 为 pythonWsr 独立编写的工具与文档，**不在 MIT 协议覆盖范围内**，Copyright (c) 2026 pythonWsr，保留所有权利，详见 `LICENSE-PRPY` 与 `NOTICE`。

---

<p align="center"><sub>把复杂留在代码里，把简单留给讲台。</sub></p>