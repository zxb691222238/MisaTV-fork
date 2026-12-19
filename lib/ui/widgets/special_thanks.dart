import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_version.dart';
import '../../core/logging/app_log.dart';
import '../../core/net/app_http.dart';
import '../../core/net/github_proxy.dart';

/// 一位 GitHub 贡献者（头像 + 名字 + 主页）。
class GithubContributor {
  const GithubContributor({
    required this.login,
    required this.avatarUrl,
    required this.profileUrl,
  });

  final String login;
  final String avatarUrl;
  final String profileUrl;

  static GithubContributor? fromJson(Object? json) {
    if (json is! Map) return null;
    final login = (json['login'] ?? '').toString().trim();
    if (login.isEmpty) return null;
    final avatar = (json['avatar_url'] ?? '').toString().trim();
    final profile = (json['html_url'] ?? '').toString().trim();
    return GithubContributor(
      login: login,
      avatarUrl: avatar,
      profileUrl: profile.isEmpty ? 'https://github.com/$login' : profile,
    );
  }
}

/// 内置快照：GitHub 接口拿不到（离线 / 被墙）时至少能显示这份名单。
const List<GithubContributor> kBuiltinContributors = [
  GithubContributor(
    login: 'zxb691222238',
    avatarUrl: 'https://avatars.githubusercontent.com/u/165345155?v=4',
    profileUrl: 'https://github.com/zxb691222238',
  ),
  GithubContributor(
    login: 'yagami-hue',
    avatarUrl: 'https://avatars.githubusercontent.com/u/296063919?v=4',
    profileUrl: 'https://github.com/yagami-hue',
  ),
  GithubContributor(
    login: 'tinyhan9',
    avatarUrl: 'https://avatars.githubusercontent.com/u/198709718?v=4',
    profileUrl: 'https://github.com/tinyhan9',
  ),
  GithubContributor(
    login: 'Wowo82',
    avatarUrl: 'https://avatars.githubusercontent.com/u/122849992?v=4',
    profileUrl: 'https://github.com/Wowo82',
  ),
  GithubContributor(
    login: 'cola-prince',
    avatarUrl: 'https://avatars.githubusercontent.com/u/41108397?v=4',
    profileUrl: 'https://github.com/cola-prince',
  ),
  GithubContributor(
    login: 'Yuhaitao-920',
    avatarUrl: 'https://avatars.githubusercontent.com/u/178809214?v=4',
    profileUrl: 'https://github.com/Yuhaitao-920',
  ),
];

/// 仓库拥有者：无论接口返回顺序如何，都固定排在第一位。
const String kRepoOwner = 'yagami-hue';

/// 合并「接口拉到的贡献者」与「内置快照」：按 login 去重取并集。
///
/// 之前是拉到接口结果就**整体替换**内置名单，接口少返回的人（如贡献还没被
/// GitHub 计入、或接口被限流只回一部分）会凭空消失——这就是「莫名其妙少一个人」。
/// 现在取并集：接口有的排前面（顺序跟接口走），接口没有的内置成员补在后面；
/// 仓库拥有者固定排第一。
List<GithubContributor> mergeContributors(
  List<GithubContributor> fetched,
  List<GithubContributor> builtin,
) {
  final seen = <String>{};
  final out = <GithubContributor>[];
  void add(GithubContributor c) {
    final key = c.login.trim().toLowerCase();
    if (key.isEmpty || !seen.add(key)) return;
    out.add(c);
  }

  for (final c in fetched) {
    add(c);
  }
  for (final c in builtin) {
    add(c);
  }
  // 拥有者置顶（其余保持原有相对顺序）。
  final owner = out.indexWhere(
    (c) => c.login.trim().toLowerCase() == kRepoOwner,
  );
  if (owner > 0) {
    final c = out.removeAt(owner);
    out.insert(0, c);
  }
  return out;
}

/// 一位被鸣谢的 AI：随包的二次元萌化头像 + 官网。
class AiCredit {
  const AiCredit({
    required this.name,
    required this.avatarAsset,
    required this.url,
  });

  final String name;

  /// 头像资源路径（`pubspec.yaml` 的 assets 里已声明）。
  final String avatarAsset;

  /// 官网地址。
  final String url;
}

/// 鸣谢的 AI（排名不分先后）：点击打开各自的官网。
const List<AiCredit> kAiCredits = [
  AiCredit(
    name: 'Deepseek',
    avatarAsset: 'assets/images/ai/deepseek.png',
    url: 'https://www.deepseek.com',
  ),
  AiCredit(
    name: 'Claude',
    avatarAsset: 'assets/images/ai/claude.png',
    url: 'https://claude.ai',
  ),
  AiCredit(
    name: 'GPT',
    avatarAsset: 'assets/images/ai/gpt.png',
    url: 'https://chatgpt.com',
  ),
  AiCredit(
    name: 'Gemini',
    avatarAsset: 'assets/images/ai/gemini.png',
    url: 'https://gemini.google.com',
  ),
  AiCredit(
    name: 'MiniMax',
    avatarAsset: 'assets/images/ai/minimax.png',
    url: 'https://www.minimaxi.com',
  ),
  AiCredit(
    name: 'Qwen',
    avatarAsset: 'assets/images/ai/qwen.png',
    url: 'https://tongyi.aliyun.com',
  ),
  AiCredit(
    name: 'GLM',
    avatarAsset: 'assets/images/ai/glm.png',
    url: 'https://chatglm.cn',
  ),
  AiCredit(
    name: 'Kimi',
    avatarAsset: 'assets/images/ai/kimi.png',
    url: 'https://kimi.moonshot.cn',
  ),
];

/// 拉取仓库贡献者；全部线路都失败时返回 null，由调用方保留内置快照。
Future<List<GithubContributor>?> fetchGithubContributors({
  AppHttp? http,
}) async {
  const api =
      'https://api.github.com/repos/$kGithubRepo/contributors?per_page=100&anon=0';
  const headers = {
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'MisaTV-updater',
  };
  final client = http ?? AppHttp();
  for (final candidate in ghProxyCandidates(api)) {
    try {
      final response = await client.getText(
        candidate,
        headers: headers,
        timeout: const Duration(seconds: 8),
      );
      if (response.statusCode != 200) continue;
      final decoded = jsonDecode(response.body);
      if (decoded is! List) continue;
      final list = <GithubContributor>[];
      for (final item in decoded) {
        final contributor = GithubContributor.fromJson(item);
        if (contributor != null) list.add(contributor);
      }
      if (list.isNotEmpty) return list;
    } catch (e) {
      AppLog.w('thanks', '拉取贡献者失败（$candidate）：$e');
    }
  }
  return null;
}

/// 头像候选地址：gh-proxy 优先、直连兜底（国内直连 avatars 经常要等好几秒）。
List<String> githubAvatarCandidates(String rawUrl) {
  final url = rawUrl.trim();
  if (url.isEmpty) return const [];
  final uri = Uri.tryParse(url);
  // 头像按 96px 取就够（界面最大 44 逻辑像素），原图 400+px 只是白等流量。
  final sized = uri == null
      ? url
      : uri
            .replace(queryParameters: {...uri.queryParameters, 's': '96'})
            .toString();
  return ghProxyCandidates(sized);
}

/// 打开贡献者的 GitHub 主页。
Future<void> openGithubProfile(
  BuildContext context,
  GithubContributor contributor,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final ok = await launchUrl(
      Uri.parse(contributor.profileUrl),
      mode: LaunchMode.externalApplication,
    );
    if (!ok) throw '系统没有可用的浏览器';
  } catch (e) {
    AppLog.w('thanks', '打开贡献者主页失败：$e');
    messenger?.showSnackBar(SnackBar(content: Text('打不开链接：$e')));
  }
}

/// 打开 AI 的官网。
Future<void> openAiSite(BuildContext context, AiCredit credit) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final ok = await launchUrl(
      Uri.parse(credit.url),
      mode: LaunchMode.externalApplication,
    );
    if (!ok) throw '系统没有可用的浏览器';
  } catch (e) {
    AppLog.w('thanks', '打开 AI 官网失败：$e');
    messenger?.showSnackBar(SnackBar(content: Text('打不开链接：$e')));
  }
}

/// 圆形头像：线路逐个回退，全挂了就显示名字首字母。
class GithubAvatar extends StatefulWidget {
  const GithubAvatar({super.key, required this.contributor, this.size = 36});

  final GithubContributor contributor;
  final double size;

  @override
  State<GithubAvatar> createState() => _GithubAvatarState();
}

class _GithubAvatarState extends State<GithubAvatar> {
  int _index = 0;

  void _next(int total) {
    if (_index + 1 >= total) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _index++);
    });
  }

  @override
  Widget build(BuildContext context) {
    final candidates = githubAvatarCandidates(widget.contributor.avatarUrl);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return ClipOval(
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: _index < candidates.length
            ? Image.network(
                candidates[_index],
                fit: BoxFit.cover,
                gaplessPlayback: true,
                cacheWidth: (widget.size * ratio).round(),
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) {
                  _next(candidates.length);
                  return _initial(context);
                },
                loadingBuilder: (context, child, progress) =>
                    progress == null ? child : _initial(context),
              )
            : _initial(context),
      ),
    );
  }

  Widget _initial(BuildContext context) {
    final theme = Theme.of(context);
    final login = widget.contributor.login.trim();
    final letter = login.isEmpty ? '?' : login[0].toUpperCase();
    return ColoredBox(
      color: theme.colorScheme.primary.withValues(alpha: 0.18),
      child: Center(
        child: Text(
          letter,
          style: TextStyle(
            fontSize: widget.size * 0.42,
            fontWeight: FontWeight.w700,
            color: theme.colorScheme.primary,
          ),
        ),
      ),
    );
  }
}

/// AI 头像：随包资源，加载不到就退回名字首字母。
class AiAvatar extends StatelessWidget {
  const AiAvatar({super.key, required this.credit, this.size = 36});

  final AiCredit credit;
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final name = credit.name.trim();
    final letter = name.isEmpty ? '?' : name[0].toUpperCase();
    final fallback = ColoredBox(
      color: theme.colorScheme.primary.withValues(alpha: 0.18),
      child: Center(
        child: Text(
          letter,
          style: TextStyle(
            fontSize: size * 0.42,
            fontWeight: FontWeight.w700,
            color: theme.colorScheme.primary,
          ),
        ),
      ),
    );
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: Image.asset(
          credit.avatarAsset,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, _, _) => fallback,
        ),
      ),
    );
  }
}

/// 条目外壳：贡献者与 AI 共用（TV / 大屏用来套可聚焦的焦点环）。
typedef ThanksItemWrapper = Widget Function(
  BuildContext context,
  VoidCallback onTap,
  Widget child,
);

/// 「特别鸣谢」区块：标题 + 说明 + 贡献者头像墙 + 鸣谢 AI 一行。
///
/// 默认每个条目是桌面端的水波纹按钮；大屏 / TV 通过 [itemWrapper] 换成
/// 可聚焦外壳（焦点环由调用方画）。
class SpecialThanksSection extends StatefulWidget {
  const SpecialThanksSection({
    super.key,
    this.avatarSize = 36,
    this.itemWrapper,
  });

  final double avatarSize;

  final ThanksItemWrapper? itemWrapper;

  @override
  State<SpecialThanksSection> createState() => _SpecialThanksSectionState();
}

class _SpecialThanksSectionState extends State<SpecialThanksSection> {
  /// 同一进程内只拉一次：设置页来回切分类不该反复打 GitHub 接口。
  static List<GithubContributor>? _cache;

  List<GithubContributor> _items = mergeContributors(
    _cache ?? const <GithubContributor>[],
    kBuiltinContributors,
  );

  @override
  void initState() {
    super.initState();
    if (_cache != null) return;
    fetchGithubContributors().then((list) {
      if (list == null) return;
      _cache = list;
      if (mounted) {
        // 合并而不是替换：接口少返回的人不能凭空消失。
        setState(() => _items = mergeContributors(list, kBuiltinContributors));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.favorite_outline_rounded,
              size: 18,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Text(
              '特别鸣谢',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'GitHub 上本项目的贡献者 · 排名不分先后',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.70),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final contributor in _items) _tile(context, contributor),
          ],
        ),
        const SizedBox(height: 18),
        Divider(
          height: 1,
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Icon(
              Icons.auto_awesome_rounded,
              size: 18,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Text(
              '鸣谢 AI',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '开发过程中提供了大量帮助的 AI · 排名不分先后',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.70),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [for (final credit in kAiCredits) _aiTile(context, credit)],
        ),
      ],
    );
  }

  Widget _tile(BuildContext context, GithubContributor contributor) {
    void onTap() => openGithubProfile(context, contributor);
    final chip = _ContributorChip(
      contributor: contributor,
      avatarSize: widget.avatarSize,
    );
    return _wrap(context, onTap, chip);
  }

  Widget _aiTile(BuildContext context, AiCredit credit) {
    void onTap() => openAiSite(context, credit);
    final chip = _AiChip(credit: credit, avatarSize: widget.avatarSize);
    return _wrap(context, onTap, chip);
  }

  Widget _wrap(BuildContext context, VoidCallback onTap, Widget chip) {
    final wrapper = widget.itemWrapper;
    if (wrapper != null) return wrapper(context, onTap, chip);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: chip,
      ),
    );
  }
}

class _ContributorChip extends StatelessWidget {
  const _ContributorChip({required this.contributor, required this.avatarSize});

  final GithubContributor contributor;
  final double avatarSize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 6, 14, 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GithubAvatar(contributor: contributor, size: avatarSize),
          const SizedBox(width: 8),
          Text(
            contributor.login,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _AiChip extends StatelessWidget {
  const _AiChip({required this.credit, required this.avatarSize});

  final AiCredit credit;
  final double avatarSize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 6, 14, 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AiAvatar(credit: credit, size: avatarSize),
          const SizedBox(width: 8),
          Text(
            credit.name,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
