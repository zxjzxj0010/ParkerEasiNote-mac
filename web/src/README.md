<p align="center">
  <img src="assets/img/logo.png" width="96" alt="ParkerEasiNote10">
</p>

<h1 align="center">ParkerEasiNote10 · 快捷白板</h1>

<p align="center"><b>让板书成为画面里唯一的主角</b></p>

<p align="center">
  <img alt="version" src="https://img.shields.io/badge/version-10.4.0-2DC360">
  <img alt="license" src="https://img.shields.io/badge/license-MIT-2C6BE0">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-11%2B%20native-000000">
</p>

ParkerEasiNote10（快捷白板10）是一个**离线优先的课堂白板**：网页部分用纯 HTML / CSS / JavaScript 写成，没有构建步骤、没有后端、没有 CDN 依赖；macOS 版额外提供原生 AppKit + WKWebView 外壳，以及**全屏屏幕批注模式**——既可以在黑板窗口里写字，也可以把整块屏幕当成黑板，直接在 PPT、Word、PDF、视频或任意应用上圈画。

本仓库是 macOS 屏幕批注版，只维护 macOS 桌面端与网页版，不关注 Windows 兼容性。

---

## 新版本亮点（10.4.0）

- **屏幕批注模式（macOS）**：从欢迎页「屏幕批注」或黑板底栏「批注屏幕」进入；点画笔 / 橡皮自动开始批注，首次进入默认停在「停止并清屏」。
- **常驻批注底栏**：画笔、橡皮、撤销、清空、停止并保留、停止并清屏、返回黑板；批注中和暂停时底栏都留在屏幕上。
- **三态停止**：
  - **停止并保留**：停止批注、保留墨迹，不返回黑板（`Esc` 同效）；
  - **停止并清屏**：停止批注并清空墨迹，不返回黑板；
  - **返回黑板**：停止批注、清屏并回到黑板窗口。
- **与黑板一致的书写体验**：默认红色 4px 画笔、笔锋 / 速度压力 / 原生压感、撤销（`⌘Z`）、清空；画笔与橡皮设置放在二级面板；支持多点触控并行书写、手掌 / 大接触面手势橡皮与触发灵敏度。
- **iOS 26 液态玻璃底栏**：黑板底栏与批注底栏均采用液态玻璃；原生批注底栏在 macOS 26+ 使用系统 `NSGlassEffectView`，旧系统使用 `NSVisualEffectView` 自绘；带双弹簧指示块、果冻按压与入场动画。
- **全屏联动**：黑板处于全屏时点击屏幕批注，会先退出全屏再进入批注；返回黑板后自动恢复全屏。
- **真实输入修复**：真实鼠标、触控屏、远程触控与压感笔均可正常批注；后台点击底栏会自动激活应用，不再出现“脚本能画、真实鼠标和触屏没反应”。
- **彻底退出**：左下角菜单「关闭白板」、关闭主窗口（红点 / `⌘W`）都会完全退出程序；批注期间收起黑板不会误退出。
- **无登录、无账号、无云同步**：数据全部留在本机；首页保留新建板书、屏幕批注、打开课件、打开文档、视频展台 5 个入口。

## 原有的完整白板能力

- **板书**：低延迟手写、套索元素化编辑、28 种形状、多页、目录缩略图、撤销（最多 60 步）、三种背景、长按橡皮 / 撤销快速清屏。
- **文件**：打开并批注 `.pptx` / `.docx` / `.pdf` / 图片 / `.txt` / `.md`；备课排版、放映、导出与打开 `.pnbx` 课件。
- **课堂**：计时器、板中板、随机点名、视频展台（缩放 / 冻结 / 拍照入页 / 多摄像头）、当前页导出 PNG。
- **学科与创作**：汉字、拼音、古诗词、四线三格、音标、英汉字典、听写、几何画板、函数、公式、化学方程式、3D 星球、思维导图、钢琴、插入图片等。
- **AI（可选）**：接入任意 OpenAI 兼容接口，做整页总结或圈选提问。

## 下载与使用

### macOS 版

到 [Releases](https://github.com/zxjzxj0010/ParkerEasiNote-mac/releases) 下载 `ParkerEasiNote-10.4.0.dmg`，拖进「应用程序」即可。

- 要求 macOS 11 及以上，通用二进制（Apple Silicon / Intel）。
- 安装包未签名 / 未公证；首次打开若被系统拦截，请到「系统设置 → 隐私与安全性」放行。

也可以自行构建：

```bash
bash desktop-build/macos/build.sh
# 产物：desktop-build/macos/build/EasiNote.app 与 EasiNote.dmg
```

### 网页版

双击根目录 `index.html`，或启动一个本地静态服务器：

```bash
python3 -m http.server 8080
# 打开 http://localhost:8080
```

网页版没有屏幕批注（需要 macOS 原生覆盖层），其余白板功能一致。

### 屏幕批注怎么用

1. 在首页点「屏幕批注」，或在黑板底栏点「批注屏幕」；
2. 点底栏的画笔或橡皮开始批注；首次进入默认停在「停止并清屏」穿透态，鼠标会落到下层应用；
3. 想暂停圈画：点「停止并保留」或「停止并清屏」；要继续写，再点一下画笔或橡皮；
4. 点「返回黑板」回到黑板窗口并清屏；进入前黑板是全屏的话会自动恢复全屏。

> 手势橡皮：笔模式下用大接触面 / 手掌擦除，抬手自动回到笔；灵敏度在橡皮二级面板里调整。

## 项目结构

```text
index.html / css / js / vendor / assets   网页版源码（无构建步骤）
web/                                      在线版发布目录（web/src 为根目录同步副本）
desktop-build/macos/                      macOS 原生壳与屏幕批注（main.m / ScreenAnnotation.m / build.sh）
version.json                              版本信息
```

## 致谢

特别感谢三个开源项目：

- **[ParkerEasiNote](https://github.com/pythonWsr/ParkerEasiNote)** — 快捷白板10 原版项目（原作者 ParkerStudio，pythonWsr 受委托上传与维护）。本仓库的 macOS 屏幕批注版是在它基础上扩展而来，感谢原作者和团队做出的优秀白板。
- **[MacPen](https://github.com/XiangXiaoYuan5254/MacPen)** — 原生 macOS 屏幕批注 App。本项目的全屏透明覆盖层、常驻悬浮工具栏与屏幕批注交互参考了它的方案。
- **[liquid-glass-web](https://github.com/xiaofangstudio/liquid-glass-web)** — iOS 26 液态玻璃的 Web 折射效果方案。本项目黑板底栏与原生批注底栏的液态玻璃效果参考了它的实现思路。

同时感谢项目内置的开源库：[JSZip](https://stuk.github.io/jszip/)、[PDF.js](https://mozilla.github.io/pdf.js/)、[Three.js](https://threejs.org/)、[MathJax](https://www.mathjax.org/)、[Font Awesome](https://fontawesome.com/)、[face-api.js](https://github.com/justadudewhohacks/face-api.js)。

## 许可

本项目以 **MIT License** 开源，完整文本见 [`LICENSE`](LICENSE)。第三方库与组件遵循各自协议。