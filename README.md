<div align="center">

<img src="docs/icon/misatv-icon-1024.png" width="104" alt="MisaTV 应用图标">

# MisaTV

**把订阅、直播和自己的媒体库放在一起，坐到电视前也能用手机选片。**

一款基于 Flutter 的开源 TVBox 客户端 · 无需注册 · 数据默认保存在本机

[![最新版本](https://img.shields.io/github/v/release/yagami-hue/MisaTV?style=flat-square&color=147d70&label=Release)](https://github.com/yagami-hue/MisaTV/releases/latest)
[![下载次数](https://img.shields.io/github/downloads/yagami-hue/MisaTV/total?style=flat-square&color=147d70&label=Downloads)](https://github.com/yagami-hue/MisaTV/releases)
[![更新通知](https://img.shields.io/badge/Telegram-更新通知-2787c4?style=flat-square&logo=telegram)](https://t.me/MisaTV1)

[**下载安装**](#下载安装)　·　[**快速上手**](#快速上手)　·　[**1.7.0 新功能**](#170-新功能)　·　[**常见问题**](#常见问题)　·　[**反馈问题**](https://github.com/yagami-hue/MisaTV/issues)

<img src="docs/screenshots/immersive-spotlight.png" width="96%" alt="MisaTV 沉浸观影首页，聚光卡片与海报列表">

</div>

## 下载安装

下表提供 **v1.7.0** 的直接下载。其他版本和更新记录见 [全部发行版](https://github.com/yagami-hue/MisaTV/releases)。

| 设备 | 安装包 | 怎么用 |
| :-- | :-- | :-- |
| Windows 10 及以上 · x64 | [**便携版 ZIP**][windows] | 完整解压到可写目录，运行 `MisaTV.exe` |
| Mac · Apple Silicon | [**macOS ZIP**][macos] | macOS 12 及以上，解压后打开应用。部分运行时需另行准备 |
| Android 手机、平板 · arm64 | [**全功能 APK**][android] | 建议 Android 10 及以上，保留完整界面和 Node.js 运行时 |
| Android TV、电视盒子 · arm64 | [**电视版 APK**][tv] | 遥控器操作，直接进入沉浸模式。可与全功能版并存 |

[windows]: https://github.com/yagami-hue/MisaTV/releases/download/v1.7.0/MisaTV-1.7.0-windows-x64.zip
[macos]: https://github.com/yagami-hue/MisaTV/releases/download/v1.7.0/MisaTV-1.7.0-macos-arm64.zip
[android]: https://github.com/yagami-hue/MisaTV/releases/download/v1.7.0/MisaTV-1.7.0-android-arm64.apk
[tv]: https://github.com/yagami-hue/MisaTV/releases/download/v1.7.0/MisaTV-1.7.0-TV-arm64.apk

> [!TIP]
> **从旧版升级**　先在设置中导出备份。Windows 用户请退出程序，保留原目录里的 `userdata`，再解压覆盖程序文件。Android 请沿用之前的包类型，全功能版和电视版各自保存数据。

## 快速上手

MisaTV 不内置影视源、直播源或解析接口。首次启动阅读使用声明后，选择你有权使用的内容。

1. **已有订阅**　进入「设置 → 订阅配置 → 导入订阅」，粘贴地址或选择本地配置。切换站点后，可以在点播页只搜当前站点。
2. **自有影片**　在媒体库添加本地目录或配置 Emby、Jellyfin、WebDAV。手头只有一条视频直链时，也可以用「功能 → 推送播放」。
3. **在电视上输入**　让手机和电视连到同一个可信局域网。在电视的「设置 → 订阅配置 → 手机协助」开启会话，用手机浏览器扫码配对。提交订阅、字幕或播放地址后，在电视上核对并确认。

## 1.7.0 新功能

### 换条线路，接着刚才的进度看

按画质偏好和近期播放表现选源，也能手动屏蔽不合适的线路。切换来源时会核对作品、季集和版本，匹配后再恢复进度。遇到黑屏或卡顿，打开「本次播放诊断」查看失败环节。

### 长按加速，画面中间不再盖一条黑框

在「设置 → 播放行为 → 长按快进倍率」选 **1.25×、1.5×、1.75×、2×、2.5× 或 3×**，也可以关闭。默认 1.5×，长按时顶部显示小提示，松手恢复原速。控制栏重新分组，进度条独立显示，常用按钮和快捷键可以自己调整。

| 想做什么 | 这一版可以怎么做 |
| :-- | :-- |
| 家人分开追剧 | 切换本地成员或儿童档案，各自保存历史和收藏。用分组、追剧日历、更新提醒和逐集标记管理进度，还能查看年度报告 |
| 找回一个镜头 | 添加视频书签、按剧记住倍速、调整字幕时间或保存当前画面。支持的内核可显示时间轴预览、选择内嵌字幕或开启音量标准化 |
| 提前缓存下一集 | 批量选集、暂停续传、将缓存转为离线文件。连播预取可以关闭，下载列表也能接着上次的位置播放 |
| 管理自己的片库 | 增量扫描目录，识别电影和季集，读取 NFO、海报与字幕。Jellyfin 可按条目同步播放进度，服务端提供章节和 Trickplay 时可用来定位片段 |
| 少用遥控器打字 | 用手机搜索、选片和遥控，也能发送直播源、EPG 节目单和字幕。电视确认后生效，可随时结束会话 |
| 少找一次源 | 跨订阅收藏站点，直播按频道记住上次线路。支持直接导入苹果 CMS JSON 接口、选择性同步 WebDAV 订阅链接 |

[查看 1.7.0 完整更新记录](https://github.com/yagami-hue/MisaTV/releases/tag/v1.7.0) · [与 1.6.0 对比](https://github.com/yagami-hue/MisaTV/compare/v1.6.0...v1.7.0)

## 界面预览

<table>
  <tr>
    <td width="50%"><img src="docs/screenshots/home-dark.png" alt="桌面首页的分类和海报"></td>
    <td width="50%"><img src="docs/screenshots/immersive-detail.png" alt="电视上的详情页和选集列表"></td>
  </tr>
  <tr>
    <td align="center">桌面 · 浏览分类</td>
    <td align="center">电视 · 查看详情与选集</td>
  </tr>
</table>

<details>
<summary>更多界面 · 媒体库、影片详情、播放器和观看历史</summary>

| 沉浸模式的媒体库 | 剧集详情 |
| --- | --- |
| ![媒体库](docs/screenshots/immersive-library.png) | ![详情](docs/screenshots/detail-dark.png) |
| **播放器** | **观看历史** |
| ![播放画面](docs/screenshots/player.png) | ![历史](docs/screenshots/history.png) |

</details>

截图来自既有版本，部分控件布局已更新。演示内容来自用户导入的第三方源。

<details>
<summary>展开更多功能 · 订阅格式、弹幕字幕、网盘、直播、一起看</summary>

### 订阅、搜索与影片发现

- 支持 TVBox JSON（链接、粘贴、本地文件、目录、ZIP、多仓）、CMS XML / JSON 接口、部分 Kazumi 规则源、本地 Python 蜘蛛及兼容的 CatVod 在线接口。
- 支持 JavaScript（QuickJS）、Python、JAR / DEX 和 Node CatVod 蜘蛛。平台运行时有所区别，详见[随包运行时](#随包运行时与平台隔离)。
- 支持订阅刷新、批量管理、站点检测、字段编辑、适配本地包路径和删除记录保护。
- 多源并发聚合搜索、结果流式返回、搜索当前指定站点、线路与来源标识。
- 影片分类、筛选、剧集详情、豆瓣元数据补全、海报兜底、收藏和历史记录。

### 播放器与观影体验

- 进度记忆、自动连播、播放倍速、长按临时加速、多个画面比例、多音轨、跳过片头片尾和全屏。
- 弹幕匹配与显示、外挂字幕与字幕搜索，支持自定义接口。
- 桌面小窗、独立播放器窗口、可选外部播放器（PotPlayer、VLC、mpv、MPC-HC 或自定义程序）。
- 本地播放中继，按播放地址处理 UA、Referer、Cookie、HLS 分片与密钥，可选启发式去广告。
- 浅色、深色、跟随系统、主题色、沉浸观影模式、响应式布局、桌面托盘与老板键。

### 直播、网盘与下载

- TXT / M3U / JSON 直播订阅，支持部分 type=3 直播蜘蛛、分组与多线路、EPG 节目单、部分频道回看、自定义直播 UA 及列表导出。
- Android 的 TVBus 频道可按源配置获取 Go 引擎，兼容性取决于直播源。
- 夸克、UC、百度网盘的扫码授权，以及 115、哔哩哔哩等受支持的凭据与取流能力。部分网盘支持通过分享链接推送播放。
- HLS / MP4 等受支持的线路可离线下载，也支持边播边缓存、下载任务管理。
- 磁力 BT 边下边播、按集名与体积选片；Windows 需要 aria2c，详见[运行前准备](#运行前准备)。

### 私人媒体库与多端协作

- 浏览本地视频目录、Emby / Jellyfin 媒体服务器及支持的 WebDAV 文件服务。媒体内容由用户自行管理。
- 收藏、历史、搜索记录、设置备份导入与导出，并支持 WebDAV 同步。
- 局域网设备流转，便于将当前播放交给另一台设备。
- 基于 Syncplay 的一起看，可使用公共或自建服务器，支持分享邀请码、房间聊天及同步播放，并受片源和网络可用性影响。
- 本地内容过滤、成人内容屏蔽与密码保护。

</details>

## 常见问题

<details>
<summary>Windows 升级后，原来的订阅和观看记录在哪？</summary>

先检查原程序目录旁的 `userdata`。如果程序所在位置不可写，数据可能保存在 `%APPDATA%\com.kniephos\MisaTV`。更换电脑或系统用户后，受 Windows DPAPI 保护的凭据可能需要重新登录。

</details>

<details>
<summary>电视版和全功能版该怎么选？</summary>

只用遥控器看电视，优先选电视版。需要一起看、普通界面或依赖 Node.js 的猫源时，选全功能版。两者都需要 arm64 系统。Web 仅用于界面预览，暂无 Linux 或 Intel Mac 官方包。

</details>

<details>
<summary>为什么有的源打不开，或者无法搜索？</summary>

源站接口、登录状态、网络、`ext` 配置和蜘蛛兼容性都可能影响播放。先检查订阅地址和账号状态，在「设置」的订阅管理中使用站点体检。也可以从播放器打开「本次播放诊断」查看故障环节。

</details>

<details>
<summary>为什么第一次打开 JAR / 加固壳源比较慢？</summary>

Windows 发行版会随包准备 JRE、dex2jar、Python、Node.js 和加固壳支持库。某些 JAR 源需要转换或借助 unidbg ARM 桥解包，首次使用耗时随源站、缓存和设备而变。macOS 的相关运行时可能需要自行准备或通过现有运行时入口获取。

</details>

<details>
<summary>为什么网盘要求登录？</summary>

部分服务需要 Cookie 或扫码授权才能取得播放地址。可以在「设置 → 网盘账户」管理凭据。对部分夸克、UC 分享提供可选游客取链，默认关闭，实际速度和可用性由服务端决定。

</details>

<details>
<summary>为什么影片包含广告，或者弹幕、字幕匹配不准？</summary>

影片广告通常来自第三方内容。点播的 HLS 去广告开关默认关闭，启用后按规则尝试清洗清单。弹幕与字幕搜索结果取决于第三方接口及剧集匹配情况，可手动换候选或关闭对应显示。

</details>

<details>
<summary>为什么有些播放功能在不同设备上表现不同？</summary>

桌面端主要使用 fvp（libmdk / FFmpeg），Android 支持官方播放器及可选 fvp 路径，Web 受浏览器能力限制。截图、内嵌字幕、字幕偏移、预览图及部分倍速存在内核、媒体格式和设备差异。Windows 渲染已采用 Skia 并对图片缓存做了限制，实际内存占用随界面、播放分辨率、蜘蛛运行时及缓存变化。

</details>

<details>
<summary>更新和可选运行时从哪里下载？</summary>

程序通过 Release 检查软件版本。可选 GitHub 资源可能使用 GitHub 下载加速线路，下载失败时请检查网络和代理。外部播放器整合包、运行时和字体等可选资源按需获取。

</details>

<details>
<summary>一起看怎么邀请朋友？</summary>

房主在「功能 → 一起看 → 创建房间」中选择服务器，复制房间面板里的 `MISAPARTY1.…` 邀请码，私发给朋友。朋友打开「功能 → 一起看 → 加入房间」，粘贴邀请码、填写昵称后加入。房主开始播放，观众的播放器会跟随进度。

默认服务器为 `syncplay.pl:8996`，也可填写自建 Syncplay 服务的地址和端口。拿到邀请码的人都能加入，请勿公开分享。重建房间或切换服务器后，需要重新发送邀请码。

</details>

## 反馈问题

遇到问题请先搜索 [已有 Issue](https://github.com/yagami-hue/MisaTV/issues)。Windows 偶发闪退仍在 [#70](https://github.com/yagami-hue/MisaTV/issues/70) 跟进。新问题请附上版本、设备、包类型、操作步骤和实际表现，播放问题也请注明内核和媒体类型。

**发截图或日志前，请遮住订阅地址、配对码、Cookie、Token、API Key 和个人信息。**

## 开发与构建

MisaTV 是 [Win-box](https://github.com/yagami-hue/Win-box) 的 Flutter 重写版，原名 Kniephos。代码结构和开发约定见 [开发文档](docs/DEVELOPMENT.md)。当前 CI 使用 Flutter 3.47.9 和 Dart 3.13.7。

<details>
<summary>从源码运行 · Windows、macOS、Android、TV、Web</summary>

```bash
flutter pub get
dart format --output=none --set-exit-if-changed lib test tool
flutter analyze
flutter test --concurrency=1
flutter test --dart-define=MISA_TV=true --concurrency=1
```

普通模式与 TV 参数模式的测试各自独立。下载等自动化用例包含本仓库的合成视频和本机模拟服务，部分可选环境测试需要额外样本或服务器。

### 本地运行与构建

**Windows**（Visual Studio C++ 桌面开发工具链）

```powershell
flutter run -d windows
powershell -ExecutionPolicy Bypass -File tool/prepare_windows_runtimes.ps1
flutter build windows --release
```

正式 Windows 包包含 Release 目录、必要的 VC++ DLL 和准备好的 `runtime/`，排除本地 `userdata`。完整流程见 [Windows CI](.github/workflows/build.yml)。

**macOS**（Apple Silicon、Xcode）

```bash
flutter run -d macos
# 如需准备随包运行时，执行目标平台脚本
./tool/prepare_macos_runtimes.sh
flutter build macos --release
```

macOS 正式 CI 当前构建并压缩 `.app`，尚未接入上述运行时准备及复制流程。参见 [macOS CI](.github/workflows/build-macos.yml)。

**Android 全功能版**（Android SDK、JDK 17、Python 3.12）

```bash
python3 tool/prepare_android_node_runtime.py
flutter run --flavor full
flutter build apk --release --flavor full --target-platform android-arm64
```

**Android TV 精简版**

```bash
flutter build apk --release --flavor tv --target lib/main_tv.dart \
  --target-platform android-arm64 --dart-define=MISA_TV=true
```

正式 TV 包还会裁剪字体和桌面资源，完整流程见 [TV CI](.github/workflows/build-android-tv.yml)。请在专门的构建工作副本执行裁剪脚本，因为它们会修改资源配置。APK 正式签名使用固定 keystore，签名配置见 [Android CI](.github/workflows/build-android.yml)，不要提交私钥或密码。

**Web 界面预览**

```bash
flutter run -d chrome
flutter build web
```

重新生成各平台图标可运行 `powershell -ExecutionPolicy Bypass -File tool/make_icons.ps1`。

</details>

<details>
<summary>可选依赖、目录结构及各平台运行时</summary>

### 运行前准备

以下可选第三方文件不随源码仓库分发，对应功能按需补齐。

| 资源 | 影响与说明 |
| --- | --- |
| `assets/aria2/aria2c.exe` | Windows 磁力 / BT 需要该引擎或系统 PATH 中的 aria2c。详见 [aria2 说明](assets/aria2/README.md)。 |
| `assets/jvm/shell-real/*.jar` | 特定加固壳源的 Java 快路径实现。缺失时可尝试原生解包路径。详见 [JAR 说明](assets/jvm/shell-real/README.md)。 |

macOS 的 aria2 及相关动态库通过目标平台的运行时脚本准备。普通影视播放和订阅功能由实际导入的源及平台支持情况决定。

### 目录结构

```text
lib/
  core/        网络、平台桥接、渲染及窗口、日志与主题
  models/      订阅、媒体、家庭成员、播放与设备协作数据
  services/    蜘蛛运行时、搜索、播放解析、中继、直播、字幕、弹幕及网盘
               播放诊断、跨源匹配、家庭档案、追剧、下载、媒体库与手机协助
  state/       AppState（ChangeNotifier）
  ui/          普通界面、沉浸观影界面、播放器及其他组件
assets/        JS、Python、JVM 桥接资源、字体、图标和手机协助网页
android/       Android 全功能版及 TV 变体
windows/       Windows runner 与原生桥接
macos/         macOS runner
tool/          运行时准备、TV 资源裁剪、图标生成与发布辅助
test/          单元、组件、集成回归及合成样本
docs/          开发约定、文档及界面截图
```

数据存储、源兼容、Windows 渲染、导航和各平台开发细节见 [开发文档](docs/DEVELOPMENT.md)。

### 随包运行时与平台隔离

| 平台 / 变体 | 运行时与主要差异 |
| --- | --- |
| Windows x64 | JRE 17、dex2jar、Maven 宿主库、Python 3.11、Node.js 22、unidbg；aria2c 为可选组件。 |
| macOS arm64 | 已提供 JRE、Python、Node.js、dex2jar、unidbg、aria2 等准备脚本和加载路径，正式包目前尚无完整随包运行时。 |
| Android 全功能 arm64 | Chaquopy Python 3.12、ART / DexClassLoader、QuickJS、Node arm64 运行时。 |
| Android TV arm64 | Chaquopy Python 3.12、ART / DexClassLoader、QuickJS；精简版裁剪 Node 猫源运行时、桌面 JRE、aria2 等资源。 |
| Web | 浏览器预览，原生蜘蛛及桌面运行时不可用。 |

</details>

## 项目与许可

- Fork 或参考源码重新开发请注明本项目及上游仓库，遵守相应开源许可证。
- 本项目为个人学习与研究性质的开源实现，与 TVBox、CatVod 及第三方内容平台无隶属关系。
- 第三方组件、工具与资源的使用条件见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。

<details>
<summary>应用图标与特别感谢</summary>

### 图标

应用图标是同人作品，**不随 GPL-3.0 授权**：

- 原型：抖音「山有井水无月」的**夜神月**Q 版；
- 本版本的**弥海砂**版本由作者使用 GPT 自制；
- 仅用于本项目的应用图标与仓库展示，不改作他用、不用于商业用途。

如权利人对使用方式有异议，请通过 [Issues](https://github.com/yagami-hue/MisaTV/issues) 联系，会及时更换。

### 特别感谢

感谢 [TVBox / CatVod 上游](https://github.com/q215613905/TVBoxOS) —— 本项目的站源协议、蜘蛛接口与解析规则都对齐安卓版。

感谢 [Kazumi](https://github.com/Predidit/Kazumi) —— 界面视觉（浅绿玻璃拟态与海报流）的参考，并支持导入 Kazumi 规则源。

感谢 [QuantumTV](https://github.com/Geon97/QuantumTV) —— 体量与功能边界的参考，成人源判定与过滤思路来自它。

感谢 [fvp](https://pub.dev/packages/fvp) / [mdk-sdk](https://github.com/wang-bin/mdk-sdk)（播放内核）、[mpv-Yaozhi](https://github.com/Yaozhil/mpv-Yaozhi)（可选外部播放器）、[aria2](https://github.com/aria2/aria2)（磁力 BT）、[dex2jar](https://github.com/pxb1988/dex2jar)（jar 蜘蛛运行时转换）、[unidbg](https://github.com/zhkl0228/unidbg)（加固壳 ARM 桥）、[FongMi/TV](https://github.com/FongMi/TV)（TVBus Go P2P 直播的 Java 包装与独立运行时思路）。

感谢豆瓣（元数据与封面）、[SubtitleCat](https://www.subtitlecat.com/) 与 assrt（字幕）、[Hitokoto](https://hitokoto.cn/)（影视台词）等公开服务。

感谢 [cola-prince](https://github.com/cola-prince)、[Sept-06](https://github.com/Sept-06) 以及其他贡献者提交的兼容性改进、播放器功能与修复。

特别感谢 DeepSeek、GLM、GPT、Claude 等 —— 纯 Vibe coding 项目：作者 0 代码基础，包括开源与发布流程均由 AI 协助完成。

</details>

## 免责声明（请务必阅读）

1. **软件性质**：MisaTV 是开源学习项目，本质上只是一个**通用影片播放工具**（播放器外壳）；不含任何盈利行为，不提供服务、**不运营影视内容服务**，用户可在自己设备上下载、缓存和流转获授权的媒体。
2. **不提供内容**：本项目**不内置任何资源索引、不运营任何内容服务器**。你自行配置 / 导入的播放源、直播源、解析接口、弹幕与字幕接口、网盘凭据与内容，全部来自**第三方**，与本软件及作者无关；软件内的本地中继主要负责播放转发，局域网流转等协作能力由用户使用对应功能触发。
3. **无隶属关系**：与任何影视平台、内容站点、网盘服务、TVBox / CatVod 及其发行方**均无隶属、合作、代理或授权关系**；相关名称与商标归各自权利人所有。
4. **使用者责任**：请确保你导入的第三方源与使用行为**符合所在地法律法规**，不得用于传播、观看任何违法或侵权内容；因使用第三方来源引发的一切后果（含版权、侵权、内容合法性）由用户与第三方自行承担，作者免责。
5. **权利通知**：本软件不对任何第三方内容主张权利，也未从第三方内容中获利。若权利人认为本项目某项行为可能侵权，请通过 [Issues](https://github.com/yagami-hue/MisaTV/issues) 联系，作者将及时核实并配合处理。
6. **无担保**：软件按**「现状」**提供，不附带任何明示或默示担保；作者不对使用或无法使用本软件造成的任何直接或间接损失负责。不接受上述约定请立即停止使用并删除本软件。

> 应用内「设置 → 关于」提供同一份声明的完整版；首次启动需同意后才进入主界面。

## 隐私政策

本项目不收集任何用户数据，不使用任何遥测组件。配置、历史、凭据、下载与缓存默认保存在设备的应用数据目录中。用户主动使用订阅、网盘、第三方搜索、字幕、弹幕、媒体服务器、WebDAV 同步、一起看及设备协作时，相关网络请求会发送至所使用的服务或设备。

手机协助功能由用户主动开启局域网会话，经本机确认后允许限定操作，并支持撤销或超时失效。它使用本地 HTTP 服务，请在可信局域网使用。手动备份文件及选择同步的订阅地址可能包含敏感信息，请妥善保管。

## 许可

代码采用 **GNU General Public License v3.0**（见 [LICENSE](LICENSE)）。

第三方组件、随包资源与运行期按需下载的内容各自遵循其原许可，详见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)；应用图标不适用 GPL，见上文「应用图标与特别感谢」。

<details>
<summary>Star History</summary>

<a href="https://www.star-history.com/?repos=yagami-hue%2FMisaTV&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=yagami-hue/MisaTV&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=yagami-hue/MisaTV&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=yagami-hue/MisaTV&type=date&legend=top-left" />
 </picture>
</a>

</details>
