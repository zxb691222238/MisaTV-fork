<div align=center>

<h1>MisaTV</h1>

<img src="docs/icon/misatv-icon-1024.png" alt="" width="180"></img>

<p>轻量、本地优先的 TVBox 客户端：导入你自备的站源与直播源，即可在电脑上浏览、搜索与播放。
Flutter 重写，单进程、无账号、无遥测，数据只保存在本机。
内置 fvp（libmdk / FFmpeg）播放内核，支持 QuickJS、Python、JAR/DEX 与 Node CatVod 蜘蛛、
网盘取流、磁力 BT、弹幕、外挂字幕、直播 EPG 与设备流转。</p>

</div>

注：

- 本仓库是 Electron 版 [Win-box](https://github.com/yagami-hue/Win-box) 的 Flutter 重写（原名 Kniephos，包名与本地存储键沿用旧标识，旧版设置备份可直接导入）。
- 交流 / 反馈请加入 Telegram 频道：[点此加入](https://t.me/MisaTV1)
- 本项目**不内置任何影视源、解析接口或直播源**，全部由你自己导入。

## 支持平台

- Windows 10 及以上（x64，主目标平台）
- macOS（Apple Silicon / arm64；Intel Mac 需另行构建 x64 包）
- Android 10 及以上（arm64；分为全功能版与 TV 精简版，可并存安装）
- Web（仅界面预览，播放能力受浏览器编解码与跨域策略限制）

Linux 目前没有 Flutter runner 或发布包；更新器只会选择明确标注 Linux 的资产，不会下载其他平台的包。

## 屏幕截图

<table>
  <tr>
    <td><img alt="home" src="docs/screenshots/home-dark.png" width="520"></td>
    <td><img alt="immersive-spotlight" src="docs/screenshots/immersive-spotlight.png" width="520"></td>
  </tr>
  <tr>
    <td align="center">首页 · 分类与海报流</td>
    <td align="center">沉浸观影 · 首页聚光卡</td>
  </tr>
  <tr>
    <td><img alt="immersive-library" src="docs/screenshots/immersive-library.png" width="520"></td>
    <td><img alt="immersive-detail" src="docs/screenshots/immersive-detail.png" width="520"></td>
  </tr>
  <tr>
    <td align="center">沉浸观影 · 横图分行</td>
    <td align="center">沉浸观影 · 详情与选集</td>
  </tr>
  <tr>
    <td><img alt="detail" src="docs/screenshots/detail-dark.png" width="520"></td>
    <td><img alt="player" src="docs/screenshots/player.png" width="520"></td>
  </tr>
  <tr>
    <td align="center">详情页 · 剧集与演职员</td>
    <td align="center">播放器 · 弹幕与详情悬浮层</td>
  </tr>
  <tr>
    <td><img alt="history" src="docs/screenshots/history.png" width="520"></td>
    <td></td>
  </tr>
  <tr>
    <td align="center">观看历史 · 断点续看</td>
    <td></td>
  </tr>
</table>

> 截图里的影片信息与站点名称来自截图时导入的第三方源，仅用于演示界面；本项目不提供、不推荐、也不内置任何源。

## 功能 / 开发计划

- [X] 订阅导入：TVBox JSON（URL / 粘贴 / 本地 `.json` / 本地 `.py` 蜘蛛 / 本地包目录与 ZIP），多仓自动识别合并
- [X] 订阅维护：启动后台静默回源、手动刷新、墓碑（删掉的源不复活）、本地新增源保留、批量删除、体检后一键删失败源、站点字段编辑
- [X] 本地包改写：`clan://localhost`、`assets://`、`pkg://`、相对 `./` 与 `ext` 内文件
- [X] 点播：CMS type 0（XML）/ type 1、4（JSON），分类、筛选、详情、线路与选集、分页
- [X] 蜘蛛运行时：`.js`（QuickJS，内置 ESM→CJS、`pdfh` / cheerio / CryptoJS）、`.py`（Windows 随包 Python 3.11；macOS 加载与准备脚本已接入，发布 CI 未启用；Android 随 APK 内置 CPython 3.12）、`jar` / DEX（Windows 随包 JRE 17 + dex2jar；macOS 发布 CI 未启用；Android 走 ART / DexClassLoader）、Node CatVod（Windows 随包 Node.js 22；macOS 发布 CI 未启用；普通 Android 版使用 APK 内置 arm64 运行时，TV 版不包含）
- [X] 加固壳源（Guard / DexNative）：首次用 unidbg ARM 桥解包并缓存，之后走纯 Java shell-shim 快路径
- [X] 聚合搜索：多源并发流式返回，CMS / JS / PY / JAR 各自独立并发，按名称 + 年份去重并标注来源
- [X] 发现与详情：豆瓣元数据补全（封面 / 简介 / 评分 / 演职员 / 相关推荐 / 影评），封面兜底与本地 `/img` 中继
- [X] 播放：进度记忆、自动连播、倍速、全屏、多音轨、6 种画面比例、跳过片头片尾、长按临时倍速、桌面小窗
- [X] 独立播放器窗口：内置播放器可弹到软件主界面之外的独立窗口播放，主界面保持可见（沉浸观影模式下自动不生效）
- [X] 播放增强：弹幕（28 个内置接口 + 自定义）、外挂字幕（SubtitleCat / assrt / 自定义 API）、设备流转、外部播放器（PotPlayer / VLC / mpv / MPC-HC / 自定义 exe）
- [X] 本地中继 `127.0.0.1:9978`：UA / Referer / Cookie 注入、m3u8 分片与密钥递归改写、可选去广告、网盘直链、WebDAV Basic、BT Range 取流
- [X] 网盘：夸克 / UC / 百度网页扫码登录（WebView2），115 / 哔哩手动粘贴 Cookie，Cookie 注入 jar 系蜘蛛，夸克 `/member` 会话刷新；哔哩 Cookie 为可选增强，不配也能播 360P / 480P
- [X] 网盘免登录直链（功能页开关，默认关）：没绑夸克 / UC 账号时用游客身份解析分享并播放，只读分享、不转存；限速更狠且接口无保障，按需开启
- [X] 磁力（BT）：内置 aria2c sidecar，边下边播、按体积与集名选片、`/bt` piece 门控
- [X] 直播：TXT / M3U / JSON 订阅与 type=3 直播蜘蛛，分组与多线路、EPG（节目单 / 当前下一档 / 直播回看）、导出 TXT / M3U
- [X] TVBus P2P 直播（Android）：按直播源 `core.so` 下载 Go 引擎并播放 `tvbus://` 频道；Java 包装随 APK，Go 引擎不随包
- [X] 自定义直播 UA：可设全局默认，也可只对某个直播接口生效（按地址片段 / 正则匹配），列表与频道流都带上
- [X] WebDAV 只读直连（OpenList / AList / Nextcloud / 群晖 / 坚果云）
- [X] 一起看：接入 Syncplay 公共服务器，跨网同步播放进度，不需要内网穿透；房主播放后会把本集地址一起发到房间，**没有订阅也能直接看**（网盘地址有时效，失效后房主重播一次即可）；支持加密邀请码一键加入，房主也可改用自建服务器
- [X] 「功能」页：内容过滤（R18 屏蔽，关闭需密码）、一起看房间、接收设备流转
- [X] 备份导出 / 导入、收藏 / 历史 / 搜索历史
- [X] 外观：浅色 / 深色 / 跟随系统、5 种主题色、响应式布局、沉浸观影模式
- [X] 桌面细节：自绘无边框标题栏、老板键 / 托盘、播放时阻止休眠、鼠标静止自动隐藏光标与控制栏
- [ ] 音频源码直通（SPDIF / HDMI 比特流）、超分辨率 —— libmdk 未提供对应接口，不做假开关

## 下载

通过本页面 [Releases](https://github.com/yagami-hue/MisaTV/releases/latest) 选项卡下载：

<a href="https://github.com/yagami-hue/MisaTV/releases">
  <img src="https://img.shields.io/badge/Download-Latest_Release-2E9629?style=for-the-badge&logo=github" alt="Get it on Github" height="40"/>
</a>

### Windows

- 解压即用（绿色版）：订阅、历史与运行时会放在软件目录下的 `userdata`，复制整个文件夹即可连数据一起带走；网盘 / 迅雷 / WebDAV 凭据受 Windows DPAPI 保护，换电脑或换用户后需重新登录。
- 安装目录不可写（如 Program Files）时自动回落到 `%APPDATA%\com.kniephos\MisaTV`。
- 首次运行请先阅读并同意使用声明，再到「设置」页导入你自己的站源 / 直播源。

### macOS

- 当前发行包为 Apple Silicon / arm64 的 `.app` 压缩包，解压后即可运行。
- 源码已接入 macOS 运行时加载路径和 `tool/prepare_macos_runtimes.sh`，但发布 CI 尚未把 `runtime/` 复制进 `.app`；因此正式包目前不保证 JRE、Python、Node.js、dex2jar、unidbg 与 aria2 随包。
- 首次运行仍需阅读并同意使用声明，再到「设置」页导入你自己的站源 / 直播源。

## Q&A

<details>
<summary>使用者 Q&A</summary>

#### Q: 为什么内存占用比别的播放器高？

A: Flutter 桌面端默认走 Impeller，本项目的圆角 / 渐变 / 光晕界面在该后端下会保留大量整窗尺寸的离屏缓冲，空载提交内存实测 600MB 以上。仓库里的 `windows/runner/main.cpp` 已关闭 Impeller 回退 Skia，同一界面空载约 140MB、详情页约 150MB、播放（含 JVM 取流）约 240MB；图片缓存也已收敛（48MB / 220 张，海报按卡片尺寸解码）。

#### Q: 为什么有的源打不开 / 搜不出结果？

A: 多数是源站自身问题：站点失效、需要 `ext` 配置、需要登录或对接口做了加密。设置 → 订阅里对该源点「体检」可查看结果；少数源依赖站点专有加密，属于无解源，换一个源通常即可正常使用。删掉的源会记入墓碑，刷新订阅也不会复活。

#### Q: 第一次进 JAR / 加固壳源为什么要等几分钟？

A: Windows 正式包已随包携带 JRE 17、dex2jar、Python、Node.js 与加固壳支持；安装目录可写时直连随包运行时（不往 userdata 写副本），安装目录只读时首次使用只做本地复制，不再下载运行时；macOS 已接入对应加载路径和准备脚本，但发布 CI 尚未启用随包打包，可能仍走下载或系统运行时兜底。之后还要做 `jar → dex` 转换，加固壳源可能再用 ARM 桥解包一次（约 20–30 秒）。等待期间首页会显示转换 / 解压提示而不是只剩骨架屏，中断的产物下次启动会直接复用，不会重复跑。

#### Q: 为什么网盘播放要求先登录？

A: 夸克 / UC / 百度需要 Cookie 或扫码授权才能取到直链。登录入口在「设置 → 网盘」，走官方网页扫码（内置 WebView2）。凭据只保存在你本机。

#### Q: 为什么弹幕搜不到，或者匹配到了别的集？

A: 弹幕接口普遍较慢且有抖动。程序会优先试同集，未命中时扩大搜索并换候选重试；能识别出集号时只使用该集弹幕，不会静默显示别集。

#### Q: 少数影片里有广告？

A: 本项目未插入任何广告。广告来自你导入的视频源或网盘里的文件本身。设置 → 播放里的「m3u8 去广告」只对点播清单做启发式清洗（默认关闭，删太多或清洗后不可播会自动回退原文）。

#### Q: Yaozhi MPV 有新版本会强制更新吗？

A: 不会。设置 → 运行时组件里的 Yaozhi MPV 项会静默检查仓库最新 release；只有远端版本更高时才显示「更新」按钮，不弹窗、不强制，点一下才会重新下载整合包。下载/解压失败会保留旧版本。

#### Q: 支持库和软件更新走什么下载线路？

A: Windows 正式包的 JRE/dex2jar、Python、Node.js 与加固壳支持在构建期准备并随包分发，正常使用不再联网下载；macOS 已接入准备脚本和加载路径，但发布 CI 尚未启用随包。GitHub 上的可选支持库资产（Yaozhi MPV、沉浸标题字体）与软件更新统一优先走 `https://gh-proxy.com/` 加速，直连只作兜底；非 GitHub 镜像（华为云、清华、PyPI、Maven）保持原样。

#### Q: 一起看怎么邀请朋友？邀请码怎么用？

A: 邀请码把「服务器地址 + 房间名」加密打包，只有 MisaTV 能读取，省去双方手动对齐这两项配置。

**房主创建：**

1. 打开「功能 → 一起看 → 创建房间」。
2. 服务器默认是官方 `syncplay.pl:8996`；如果自己部署了更近的 Syncplay 服务端，在这一步填 `IP:端口`。
3. 创建成功后，房间面板会显示「邀请码」，点右侧复制按钮，把整段 `MISAPARTY1.…` 发给朋友。播放器里打开「一起看」面板也能看到并复制同一个邀请码。

**观众加入：**

1. 打开「功能 → 一起看 → 加入房间」。
2. 把邀请码粘贴到最上面的「邀请码（可选）」输入框，服务器和房间名会自动填好（也可以不粘贴，手动填写）。
3. 填一个自己的昵称（方便房主在成员列表里认出你），点「加入」。
4. 房主开始播放后，观众的播放器会自动打开并跟随进度；观众的暂停 / 拖动会同步给房主，继续播放和退出播放不会。

**注意：**

- 邀请码不是密码。房间本身没有密码，拿到邀请码的人都能加入，不要发到公开群组或论坛。
- 邀请码被改动任意一位都会校验失败，界面会提示「邀请码无效或已损坏」，重新向房主要一份即可。
- 邀请码与当次房间绑定：房主退出后重新创建房间、或更换服务器，邀请码会变，需要重新复制。
- 官方服务器在欧洲，大陆用户操作延迟约 140ms 起；CDN 无法加速 Syncplay 的原始 TCP 连接，延迟敏感时可在房主建房、观众加入时填同一个自建服务器地址。
- 旧版本 MisaTV 不识别邀请码，仍可在加入时手动填写服务器和房间名。

</details>

<details>
<summary>开发者 Q&A</summary>

#### Q: 为什么克隆下来直接编译跑不起来？

A: 仓库包含源码与大部分资源，但以下两项因体积或版权原因**不随仓库分发**（见下方「运行前准备」）：Windows 的 `assets/aria2/aria2c.exe` 与 `assets/jvm/shell-real/*.jar`。macOS 的 aria2 准备脚本已提供，但发布 CI 尚未接入；缺少 shell-real jar 时，两个内置壳源首次调用改走原生解包，功能不失效只是变慢。

#### Q: 想改点东西，从哪看起？

A: `lib/core` 是基础设施，`lib/models` 是数据模型，`lib/services` 是业务引擎（CMS、QuickJS、Python、JAR/DEX、Node 猫源、中继、播放解析都在这里），`lib/state/app_state.dart` 是唯一的全局状态，`lib/ui` 是页面与组件。单测在 `test/`，各平台随包脚本在 `tool/`。开发约定与踩坑记录见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)。

#### Q: 为什么不引入状态管理框架 / 数据库？

A: 这个项目的状态只有一份（`AppState : ChangeNotifier` + `InheritedNotifier`），持久化只有 `shared_preferences`。少一层抽象就少一层排查成本，体积与启动也更好控制。

</details>

## 开发

要求 Flutter 3.47+（Dart 3.13+）。

```bash
flutter pub get
flutter analyze
flutter test                 # 逻辑与 widget 单测，不依赖真实源站
flutter run -d windows       # 需要 Visual Studio 的 C++ 桌面开发工具链
flutter run -d macos         # Apple Silicon；正式随包运行时由 tool/prepare_macos_runtimes.sh 准备
flutter run -d android       # 64 位设备 / 模拟器；构建机需要 Python 3.12（Chaquopy）
flutter run -d chrome
```

打包：

```bash
# Windows：先准备随包运行时，再构建
powershell -ExecutionPolicy Bypass -File tool/prepare_windows_runtimes.ps1
flutter build windows

# macOS：只允许 Apple Silicon / arm64
./tool/prepare_macos_runtimes.sh
flutter build macos --release

flutter build apk
flutter build web
```

重新生成图标（源图 `docs/icon/misatv-icon-1024.png` → 各平台尺寸）：

```powershell
powershell -ExecutionPolicy Bypass -File tool/make_icons.ps1
```

## 运行前准备

克隆后直接编译即可运行，但下面两项第三方内容不入库，需要你自己补齐：

| 缺失项 | 影响 | 补齐方式 |
| --- | --- | --- |
| `assets/aria2/aria2c.exe`（仅 Windows） | Windows 磁力 / BT 播放提示引擎缺失 | 见 [assets/aria2/README.md](assets/aria2/README.md) |
| `assets/jvm/shell-real/*.jar` | 两个内置加固壳源改走原生解包（首次慢 20–30 秒） | 见 [assets/jvm/shell-real/README.md](assets/jvm/shell-real/README.md) |

macOS 不使用 Windows 的 `aria2c.exe`。`tool/prepare_macos_runtimes.sh` 已支持在 arm64 上准备 aria2 及其动态库，但当前发布 CI 尚未执行该脚本，也尚未把 `runtime/` 复制进 `.app`。

另外 `mdk-sdk/`（libmdk 上游 SDK 转储）与 `build/`、`.dart_tool/` 已在 `.gitignore` 中排除。

## 目录结构

```text
lib/
  core/       网络（含 DoH、本机代理桥）、GBK 解码、宽容 JSON、日志、主题、桌面窗口
  models/     配置、影片、直播、用户数据模型
  services/   配置解析、CMS、聚合搜索、直播与 EPG、播放解析、JS / PY / JAR / Node 蜘蛛、
              本地中继、网盘登录、WebDAV、磁力、字幕、弹幕、豆瓣元数据
  state/      AppState（ChangeNotifier）
  ui/         页面（含追片 / 功能页）、沉浸页、组件、底部悬浮导航
assets/       JS 支持库、Python 运行时桥、JVM shims 与源码、字体、图标
tool/         各平台随包运行时准备、TV 字体裁剪、图标与发布辅助脚本
test/         纯逻辑与 widget 单测（配置解析、影片解析、中继、去广告、字幕、弹幕、磁力…）
```

数据存储键、Windows 渲染与关窗退出、底部导航与「功能」页、设置页折叠规范等开发约定见 [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)。

## 随包运行时与平台隔离

| 平台 / 变体 | 随包运行时 | 明确不随包 |
| --- | --- | --- |
| Windows x64 | JRE 17、dex2jar、Maven 宿主库、Python 3.11、Node.js 22、unidbg；aria2 使用 Windows 专用 `aria2c.exe` | Android `.so`、macOS 动态库 |
| macOS arm64 | 已接入 JRE 17、dex2jar、Maven 宿主库、Python 3.11、Node.js 22、unidbg、aria2 的准备脚本与加载路径；发布 CI 尚未启用随包 | Windows `.exe`、Android Node `.so`、Windows CA |
| Android 全功能 arm64 | Chaquopy Python 3.12、ART/DexClassLoader、Node arm64 启动器与 `.so` | 桌面 JRE、aria2、Windows/macOS 二进制 |
| Android TV arm64 | Chaquopy Python 3.12、ART/DexClassLoader、QuickJS | Node 猫源运行时、桌面 JRE、aria2 |
| Web | 无原生蜘蛛运行时 | 所有桌面 / Android 原生运行时 |

运行时准备脚本只在目标平台执行。macOS 脚本已包含 arm64、ELF/PE 与 Homebrew 路径断言，但这些断言尚未接入发布 CI；正式包当前只经过 Flutter 构建与压缩。

## 说明

- Fork 二改请注明 GitHub 此项目；参考源码重新开发请标注上游仓库。
- 本仓库只包含本项目源码与自建资源；不含任何第三方私有蜘蛛 jar、JVM 运行时、逆向壳或专有产物。
- 本项目是**个人学习 / 研究性质的开源实现**，与安卓版 TVBox、CatVod 及任何第三方站点、平台无隶属关系。

## 图标

应用图标是同人作品，**不随 GPL-3.0 授权**：

- 原型：抖音「山有井水无月」的**夜神月**Q 版；
- 本版本的**弥海砂**版本由作者使用 GPT 自制；
- 仅用于本项目的应用图标与仓库展示，不改作他用、不用于商业用途。

如权利人对使用方式有异议，请通过 [Issues](https://github.com/yagami-hue/MisaTV/issues) 联系，会及时更换。

## 特别感谢

感谢 [TVBox / CatVod 上游](https://github.com/q215613905/TVBoxOS) —— 本项目的站源协议、蜘蛛接口与解析规则都对齐安卓版。

感谢 [Kazumi](https://github.com/Predidit/Kazumi) —— 界面视觉（浅绿玻璃拟态与海报流）的参考，并支持导入 Kazumi 规则源。

感谢 [QuantumTV](https://github.com/Geon97/QuantumTV) —— 体量与功能边界的参考，成人源判定与过滤思路来自它。

感谢 [fvp](https://pub.dev/packages/fvp) / [mdk-sdk](https://github.com/wang-bin/mdk-sdk)（播放内核）、[mpv-Yaozhi](https://github.com/Yaozhil/mpv-Yaozhi)（可选外部播放器）、[aria2](https://github.com/aria2/aria2)（磁力 BT）、[dex2jar](https://github.com/pxb1988/dex2jar)（jar 蜘蛛运行时转换）、[unidbg](https://github.com/zhkl0228/unidbg)（加固壳 ARM 桥）、[FongMi/TV](https://github.com/FongMi/TV)（TVBus Go P2P 直播的 Java 包装与独立运行时思路）。

感谢豆瓣（元数据与封面）、[SubtitleCat](https://www.subtitlecat.com/) 与 assrt（字幕）、[Hitokoto](https://hitokoto.cn/)（影视台词）等公开服务。

特别感谢 DeepSeek、GLM、GPT、Claude 等 —— 纯 Vibe coding 项目：作者 0 代码基础，包括开源与发布流程均由 AI 协助完成。

## 免责声明（请务必阅读）

1. **软件性质**：MisaTV 是开源学习项目，本质上只是一个**通用影片播放工具**（播放器外壳）；不含任何盈利行为，不提供服务、**不存储、不推送任何影视资源与内容**。
2. **不提供内容**：本项目**不内置任何资源索引、不运营任何内容服务器**。你自行配置 / 导入的播放源、直播源、解析接口、弹幕与字幕接口、网盘凭据与内容，全部来自**第三方**，与本软件及作者无关；软件内的本地中继（`127.0.0.1`）仅用于你自己设备上的本机播放转发。
3. **无隶属关系**：与任何影视平台、内容站点、网盘服务、TVBox / CatVod 及其发行方**均无隶属、合作、代理或授权关系**；相关名称与商标归各自权利人所有。
4. **使用者责任**：请确保你导入的第三方源与使用行为**符合所在地法律法规**，不得用于传播、观看任何违法或侵权内容；因使用第三方来源引发的一切后果（含版权、侵权、内容合法性）由用户与第三方自行承担，作者免责。
5. **权利通知**：本软件不对任何第三方内容主张权利，也未从第三方内容中获利。若权利人认为本项目某项行为可能侵权，请通过 [Issues](https://github.com/yagami-hue/MisaTV/issues) 联系，作者将及时核实并配合处理。
6. **无担保**：软件按**「现状」**提供，不附带任何明示或默示担保；作者不对使用或无法使用本软件造成的任何直接或间接损失负责。不接受上述约定请立即停止使用并删除本软件。

> 应用内「设置 → 关于」提供同一份声明的完整版；首次启动需同意后才进入主界面。

## 隐私政策

本项目不收集任何用户数据，不使用任何遥测组件。所有配置、历史、凭据与缓存都只保存在你本机（软件目录 `userdata` 或 `%APPDATA%`）。

## 许可

代码采用 **GNU General Public License v3.0**（见 [LICENSE](LICENSE)）。

第三方组件、随包资源与运行期按需下载的内容各自遵循其原许可，详见 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)；应用图标不适用 GPL，见上文「图标」。

## Star History

<a href="https://www.star-history.com/?repos=yagami-hue%2FMisaTV&type=date&legend=top-left">
 <picture>
   <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/chart?repos=yagami-hue/MisaTV&type=date&theme=dark&legend=top-left" />
   <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/chart?repos=yagami-hue/MisaTV&type=date&legend=top-left" />
   <img alt="Star History Chart" src="https://api.star-history.com/chart?repos=yagami-hue/MisaTV&type=date&legend=top-left" />
 </picture>
</a>
