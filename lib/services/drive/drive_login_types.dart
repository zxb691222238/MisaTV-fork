/// 网盘登录的公共常量（不依赖 dart:io，Web 版也可引用）。
///
/// 键名同时是蜘蛛 `ext` 里的注入键（对齐 TVBox 生态：provider 名即 ext 键名）。
const driveProviderNames = <String, String>{
  'quark': '夸克网盘',
  'uc': 'UC 网盘',
  'baidu': '百度网盘',
  '115': '115 网盘',
  'bili': '哔哩哔哩',
  'thunder': '迅雷云盘',
  'guangya': '光鸭云盘',
  // wex 系配置中心（PanConfig）还有这些网盘：面板里补上才能手动粘贴 Cookie，
  // 凭据经 SpiderEnv 写进 wex 读取的 `NewWexFnw_preferences`（见 spider_env.dart）。
  'pan189': '天翼云盘',
  'pan123': '123 云盘',
  'pan139': '移动云盘',
  'pan1me': '一号盘',
  'panlian': '盘链',
  'guanying': '挂载直链',
  'woniu': '蜗牛 4K',
};

/// 源首页分类名 → provider 键（用于「订阅配置中心没有的网盘不展示」）。
///
/// wex / aowu 配置中心的首页分类就是它支持的网盘列表（如「夸克网盘」「移动网盘」）；
/// 面板据此只列该源真正提供的网盘，避免展示一堆用不上的。
const driveProviderOfClassName = <String, String>{
  '夸克': 'quark',
  '夸克网盘': 'quark',
  '优汐': 'uc',
  '优视': 'uc',
  'UC': 'uc',
  'UC网盘': 'uc',
  '百度': 'baidu',
  '百度网盘': 'baidu',
  '115': '115',
  '115网盘': '115',
  '哔哩': 'bili',
  '哔哩设置': 'bili',
  '迅雷': 'thunder',
  '迅雷网盘': 'thunder',
  '光鸭': 'guangya',
  '光鸭网盘': 'guangya',
  '天翼': 'pan189',
  '天翼网盘': 'pan189',
  '123': 'pan123',
  '123盘': 'pan123',
  '123云盘': 'pan123',
  '移动': 'pan139',
  '移动网盘': 'pan139',
  '139': 'pan139',
  '和彩云': 'pan139',
  '一号盘': 'pan1me',
  '盘链': 'panlian',
  '挂载': 'guanying',
  '直链': 'guanying',
  '蜗牛': 'woniu',
};

/// 按分类名（源首页分类）挑出该源实际提供的 provider 键。
///
/// [classNames] 为空（源首页没加载出分类）时返回 null，调用方应回退到「全部展示」。
Set<String>? driveProvidersOfClasses(Iterable<String> classNames) {
  final out = <String>{};
  for (final raw in classNames) {
    final name = raw.trim();
    if (name.isEmpty) continue;
    final hit = driveProviderOfClassName[name];
    if (hit != null) {
      out.add(hit);
      continue;
    }
    // 分类名常带后缀 / 前缀（如「夸克网盘」「移动云盘」）：按包含关系兜底匹配。
    for (final entry in driveProviderOfClassName.entries) {
      if (name.contains(entry.key)) {
        out.add(entry.value);
        break;
      }
    }
  }
  return out.isEmpty ? null : out;
}

/// 内置了网页扫码登录的网盘（其余只能手动粘贴 Cookie）。
///
/// 哔哩哔哩与 115 的登录页要么需要短信验证、要么与站点风控强绑定，桌面端只提供
/// 「手动粘贴 Cookie」；哔哩的 Cookie 是**可选增强**：没有它也能播 360P / 480P，
/// 配上之后才能拿到更高画质。
const driveWebLoginProviders = <String>{
  'quark',
  'uc',
  'baidu',
  '115',
  'bili',
  'thunder',
  'guangya',
};

/// 该网盘是否能在应用内扫码登录。
bool driveSupportsWebLogin(String provider) =>
    driveWebLoginProviders.contains(provider);
