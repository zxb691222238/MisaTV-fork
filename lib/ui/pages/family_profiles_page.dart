// 04A A 侧适配页：把主工程 ViewerMemberRuntime / ViewerProfile 接到 C 的
// FamilyProfilesPanel，不另建档案库；真实切换、编辑、备份与权限判定都在这里。
import 'dart:convert';

import 'package:file_selector/file_selector.dart' show XTypeGroup;
import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../core/app_variant.dart';
import '../../models/viewer_identity.dart';
import '../../services/file_dialog_service.dart';
import '../../services/viewer/member_runtime.dart';
import '../../services/viewer/member_backup_service.dart';
import '../../services/viewer/progress_merge.dart';
import '../../services/viewer/progress_service.dart';
import '../../state/app_state.dart';
import '../widgets/content_filter_panel.dart';

import 'package:kniephos/ui/widgets/family_profiles/family_profiles.dart';

/// 儿童明确许可的本地键。A 接入共享门禁时可迁到 AppState/LocalStore 的
/// 正式字段，但格式与三元组（档案 + 订阅 + 稳定作品）保持不变。
const String kFamilyAllowanceStoreKey = 'kniephos.family.allowances.v1';

Future<void> openFamilyProfilesPage(BuildContext context) {
  return Navigator.of(
    context,
  ).push<void>(MaterialPageRoute(builder: (_) => const FamilyProfilesPage()));
}

class FamilyProfilesPage extends StatefulWidget {
  const FamilyProfilesPage({super.key});

  @override
  State<FamilyProfilesPage> createState() => _FamilyProfilesPageState();
}

class _FamilyProfilesPageState extends State<FamilyProfilesPage> {
  /// 许可写入后本地刷新：AppState 的 notifyListeners 是受保护成员，
  /// 页面用独立计数器重建许可区，不触碰 A 的共享层。
  final ValueNotifier<int> _allowanceRevision = ValueNotifier<int>(0);

  @override
  void dispose() {
    _allowanceRevision.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('家庭档案')),
      body: SafeArea(
        child: AnimatedBuilder(
          animation: app,
          builder: (context, _) {
            final runtime = app.viewerRuntime;
            if (runtime == null) {
              return const Center(child: Text('档案运行时尚未就绪'));
            }
            final members = runtime.members
                .map(_toFamilyMember)
                .toList(growable: false);
            final active = runtime.memberById(runtime.activeId);
            if (active == null) {
              return const Center(child: Text('当前档案无效'));
            }
            final hasChild = members.any((member) => member.child);
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 860),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      FamilyProfilesPanel(
                        members: members,
                        activeId: active.id.value,
                        deviceLimits: _deviceLimits,
                        hasGuardianPassword: app.contentFilter.hasPassword,
                        tv: kMisaTv,
                        onRequest: (action, target) =>
                            _handleRequest(context, app, action, target),
                      ),
                      if (hasChild) ...[
                        const SizedBox(height: 16),
                        ValueListenableBuilder<int>(
                          valueListenable: _allowanceRevision,
                          builder: (context, _, _) {
                            final allowanceBook = _tryReadAllowanceBook(app);
                            if (allowanceBook == null) {
                              return Card(
                                key: const Key('family-allow-corrupt'),
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Text(
                                    '儿童许可数据损坏，已停用许可管理；'
                                    '为避免覆盖原数据，请先由管理员修复或清除该记录。',
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  ),
                                ),
                              );
                            }
                            return FamilyAllowedWorksPanel(
                              members: members,
                              activeId: active.id.value,
                              profileId: app.activeProfileId ?? '',
                              book: allowanceBook,
                              candidates: _allowanceCandidates(app),
                              tv: kMisaTv,
                              onGrant: (entry) async {
                                if (!await _confirmAllowance(context, app)) {
                                  return false;
                                }
                                final ok = await _grantAllowance(app, entry);
                                if (ok) {
                                  app.refreshFamilyVisibility();
                                  _allowanceRevision.value++;
                                }
                                return ok;
                              },
                              onRevoke: (entry) async {
                                if (!await _confirmAllowance(context, app)) {
                                  return false;
                                }
                                final ok = await _revokeAllowance(app, entry);
                                if (ok) {
                                  app.refreshFamilyVisibility();
                                  _allowanceRevision.value++;
                                }
                                return ok;
                              },
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 设备下限：当前产品没有单独的分级设备字段，默认不额外收紧；
/// 成员设置只能在此基础上更严（见 effectiveFamilyLimits）。
const FamilyLimits _deviceLimits = (
  maxRating: 18,
  allowSearch: true,
  allowDownloads: true,
);

FamilyMember _toFamilyMember(ViewerMemberRecord r) => (
  id: r.id.value,
  name: r.displayName,
  avatarKey: r.avatarAssetKey,
  child: r.kind == ViewerKind.child,
  isDefault: r.isDefault,
  maxRating: r.maxRating,
  allowSearch: r.allowSearch,
  allowDownloads: r.allowDownloads,
);

Future<bool> _handleRequest(
  BuildContext context,
  AppState app,
  FamilyAction action,
  FamilyMember target,
) async {
  final runtime = app.viewerRuntime;
  if (runtime == null) return false;
  // 不信任界面传来的 activeId：以运行时当前快照重新计算权限。
  final activeRecord = runtime.memberById(runtime.activeId);
  if (activeRecord == null) return false;
  final active = _toFamilyMember(activeRecord);
  final previousRecord = action == FamilyAction.edit
      ? runtime.memberById(ViewerId(target.id))
      : null;
  final access = familyAccess(
    active: active,
    target: target,
    action: action,
    previous: previousRecord == null ? null : _toFamilyMember(previousRecord),
  );
  if (access == FamilyAccess.deny) {
    _toast(context, '当前档案无权执行该操作');
    return false;
  }
  final touchesChild =
      target.child &&
      (action == FamilyAction.create ||
          action == FamilyAction.switchMember ||
          action == FamilyAction.edit);
  if (touchesChild && !app.contentFilter.hasPassword) {
    await _explainGuardianPassword(context);
    return false;
  }
  if (access == FamilyAccess.verify) {
    if (!app.contentFilter.hasPassword) {
      await _explainGuardianPassword(context);
      return false;
    }
    final ok = await verifyGuardianPassword(
      context,
      app,
      title: '家庭档案',
      message: '切换或放宽档案限制需要输入内容过滤关闭密码。',
      confirmLabel: '继续',
    );
    if (!ok || !context.mounted) return false;
  }
  switch (action) {
    case FamilyAction.switchMember:
      final switched = await app.switchViewerMember(ViewerId(target.id));
      if (!switched && context.mounted) _toast(context, '切换档案失败');
      return switched;
    case FamilyAction.create:
      if (target.id.isNotEmpty) return false;
      final id = 'viewer-${DateTime.now().microsecondsSinceEpoch}';
      final created = await app.createViewerMember(
        id: id,
        displayName: target.name,
        kind: target.child ? ViewerKind.child : ViewerKind.standard,
        avatarAssetKey: target.avatarKey,
        maxRating: target.maxRating,
        allowSearch: target.allowSearch,
        allowDownloads: target.allowDownloads,
      );
      if (created == null) {
        if (context.mounted) _toast(context, '创建档案失败');
        return false;
      }
      return true;
    case FamilyAction.edit:
      if (target.id.isEmpty) return false;
      final previous = previousRecord;
      if (previous == null) return false;
      if (target.isDefault != previous.isDefault) return false;
      final updated = ViewerMemberRecord(
        id: previous.id,
        displayName: target.name,
        kind: target.child ? ViewerKind.child : ViewerKind.standard,
        createdAtMs: previous.createdAtMs,
        avatarAssetKey: target.avatarKey,
        maxRating: target.maxRating,
        allowSearch: target.allowSearch,
        allowDownloads: target.allowDownloads,
      );
      final ok = await app.updateViewerMember(updated);
      if (!ok && context.mounted) _toast(context, '保存档案失败');
      return ok;
    case FamilyAction.exportData:
      return _exportMember(context, app, target.id);
    case FamilyAction.importData:
      return _importMember(context, app);
  }
}

FamilyAllowanceBook? _tryReadAllowanceBook(AppState app) {
  final raw = app.store.readRawMeta(kFamilyAllowanceStoreKey);
  if (raw == null || raw.trim().isEmpty) return FamilyAllowanceBook.empty();
  try {
    return FamilyAllowanceBook.tryFromJson(jsonDecode(raw));
  } catch (_) {
    return null;
  }
}

List<FamilyAllowedWorkCandidate> _allowanceCandidates(AppState app) => [
  for (final item in app.favorites)
    (
      workId: '${item.sourceKey}|${item.vodId}',
      title: item.name,
      subtitle: item.sourceName.isEmpty ? '稳定作品标识' : item.sourceName,
    ),
];

/// 许可放宽儿童可见范围，必须走与切换档案相同的家长验证。
Future<bool> _confirmAllowance(BuildContext context, AppState app) async {
  if (!app.contentFilter.hasPassword) {
    await _explainGuardianPassword(context);
    return false;
  }
  return verifyGuardianPassword(
    context,
    app,
    title: '儿童许可',
    message: '允许或撤回儿童可看作品需要输入内容过滤关闭密码。',
    confirmLabel: '继续',
  );
}

bool _allowanceContextValid(AppState app, FamilyAllowance entry) {
  // 写入前重新读取当前档案、目标成员与订阅，避免验证后切档的旧请求落盘。
  final active = app.activeViewerMember;
  if (active == null || active.kind == ViewerKind.child) return false;
  if (entry.profileId.isEmpty) return false;
  if ((app.activeProfileId ?? '') != entry.profileId) return false;
  final target = app.viewerRuntime?.memberById(ViewerId(entry.memberId));
  return target != null && target.kind == ViewerKind.child;
}

Future<bool> _grantAllowance(AppState app, FamilyAllowance entry) async {
  if (!_allowanceContextValid(app, entry)) return false;
  final current = _tryReadAllowanceBook(app);
  if (current == null) return false;
  final next = current.grant(entry);
  if (identical(next, current)) return true; // 幂等：已允许
  final ok = await app.store.writeRawMeta(
    kFamilyAllowanceStoreKey,
    jsonEncode(next.toJson()),
  );
  return ok;
}

Future<bool> _revokeAllowance(AppState app, FamilyAllowance entry) async {
  if (!_allowanceContextValid(app, entry)) return false;
  final current = _tryReadAllowanceBook(app);
  if (current == null) return false;
  final next = current.revoke(
    memberId: entry.memberId,
    profileId: entry.profileId,
    workId: entry.workId,
  );
  final ok = await app.store.writeRawMeta(
    kFamilyAllowanceStoreKey,
    jsonEncode(next.toJson()),
  );
  return ok;
}

Future<void> _explainGuardianPassword(BuildContext context) async {
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('先设置家长密码'),
      content: const Text(
        '启用或切换到儿童档案前，请先在「设置 → 内容过滤」设置关闭密码，'
        '以确保之后可以验证退出；取消不会改变当前档案。',
      ),
      actions: [
        FilledButton(
          key: const Key('family-password-explain-ok'),
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}

void _toast(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

Future<bool> _exportMember(
  BuildContext context,
  AppState app,
  String memberId,
) async {
  final runtime = app.viewerRuntime;
  final record = runtime?.memberById(ViewerId(memberId));
  if (runtime == null || record == null) return false;
  // 完整个人备份：收藏/历史/删除记录/逐集状态/书签/追剧/观看事件；
  // 不含密码、账号、凭据、播放地址与请求头。
  final document = MemberBackupService(
    app.store,
    subscriptionId: app.activeProfileId ?? '',
  ).build(record.id);
  final approved = await showDialog<bool>(
    context: context,
    builder: (ctx) => Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FamilyMemberBackupPreviewPanel(
                preview: document.preview(),
                importing: false,
                legacyProgressBundle: false,
                tv: kMisaTv,
                onConfirm: () async {
                  final path = await FileDialogService.saveText(
                    suggestedName:
                        'MisaTV-个人备份-${record.displayName}-${DateTime.now().millisecondsSinceEpoch}.json',
                    text: const JsonEncoder.withIndent('  ')
                        .convert(document.toJson()),
                    type: const XTypeGroup(label: 'JSON', extensions: ['json']),
                  );
                  if (path == null) return false;
                  if (ctx.mounted) Navigator.of(ctx).pop(true);
                  return true;
                },
              ),
            ],
          ),
        ),
      ),
    ),
  );
  if (approved == true) {
    if (context.mounted) {
      _toast(context, '完整个人备份已导出（不含密码/账号/播放地址）');
    }
    return true;
  }
  return false;
}

Future<bool> _importMember(BuildContext context, AppState app) async {
  final path = await FileDialogService.pickFile(
    types: const [
      XTypeGroup(label: 'JSON', extensions: ['json']),
    ],
  );
  if (path == null) return false;
  Map<String, dynamic> raw;
  try {
    final decoded = jsonDecode(await FileDialogService.readText(path));
    if (decoded is! Map) throw const FormatException('不是对象');
    raw = Map<String, dynamic>.from(decoded);
  } catch (_) {
    if (context.mounted) _toast(context, '备份文件损坏，未导入任何数据');
    return false;
  }
  final active = app.activeViewerMember;
  if (active == null || !context.mounted) return false;
  final allowed = active.kind == ViewerKind.child
      ? [_toFamilyMember(active)]
      : app.viewerMembers.map(_toFamilyMember).toList(growable: false);
  if (raw['format'] == kMemberBackupFormat) {
    return _importFullMemberBackup(context, app, raw, allowed);
  }
  return _importProgressBundle(context, app, raw, allowed);
}

Future<bool> _importFullMemberBackup(
  BuildContext context,
  AppState app,
  Map<String, dynamic> raw,
  List<FamilyMember> allowed,
) async {
  final source = (raw['memberId'] ?? '').toString();
  final target = await showDialog<String>(
    context: context,
    builder: (ctx) => Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FamilyBackupPicker(
            members: allowed,
            importing: true,
            sourceMemberId: source.isEmpty ? null : source,
            legacy: false,
            tv: kMisaTv,
            onConfirm: (memberId) async {
              if (ctx.mounted) Navigator.of(ctx).pop(memberId);
              return true;
            },
          ),
        ),
      ),
    ),
  );
  if (target == null || !context.mounted) return false;
  final parsed = MemberBackupDocument.parse(raw, expectedMemberId: target);
  if (!parsed.ok || parsed.document == null) {
    if (context.mounted) {
      _toast(context, '无法恢复：${parsed.reason ?? '备份与所选成员不匹配'}');
    }
    return false;
  }
  final document = parsed.document!;
  MemberBackupRestoreResult? restored;
  final approved = await showDialog<bool>(
    context: context,
    builder: (ctx) => Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FamilyMemberBackupPreviewPanel(
            preview: document.preview(),
            importing: true,
            legacyProgressBundle: false,
            tv: kMisaTv,
            onConfirm: () async {
              final result = await MemberBackupService(
                app.store,
                subscriptionId: app.activeProfileId ?? '',
              ).restore(document, target: ViewerId(target));
              restored = result;
              if (!result.ok) {
                if (ctx.mounted) {
                  _toast(
                    ctx,
                    result.reason.isEmpty ? '恢复失败，已回滚' : result.reason,
                  );
                }
                return false;
              }
              if (ctx.mounted) Navigator.of(ctx).pop(true);
              return true;
            },
          ),
        ),
      ),
    ),
  );
  if (approved == true) {
    await app.reloadUserDataFromStore();
    app.refreshFamilyVisibility();
    if (context.mounted) {
      final result = restored;
      final notes = <String>[
        if (result?.followSkipped ?? false) '追剧分组缺少原订阅归属，已跳过',
        if ((result?.deletionsSkipped ?? 0) > 0)
          '${result!.deletionsSkipped} 条旧删除缺少版本，已跳过',
        if (result?.historyClearApplied ?? false) '已应用整库清空版本',
      ];
      _toast(
        context,
        notes.isEmpty ? '已恢复所选成员的完整个人备份' : '已恢复所选成员的完整个人备份；${notes.join('；')}',
      );
    }
    return true;
  }
  return false;
}

Future<bool> _importProgressBundle(
  BuildContext context,
  AppState app,
  Map<String, dynamic> raw,
  List<FamilyMember> allowed,
) async {
  final bundle = ViewerSyncBundle.tryFromJson(raw);
  if (bundle == null) {
    if (context.mounted) _toast(context, '无法识别备份中的成员标识，已阻止静默导入');
    return false;
  }
  if (!context.mounted) return false;
  final approved = await showDialog<String>(
    context: context,
    builder: (ctx) => Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FamilyBackupPicker(
            members: allowed,
            importing: true,
            sourceMemberId: bundle.viewerId.value,
            legacy: false,
            tv: kMisaTv,
            onConfirm: (memberId) async {
              final outcome = await app.importViewerSyncBundle(
                bundle: bundle,
                localViewerId: ViewerId(memberId),
                pairedExplicitly: true,
                channel: BundleImportChannel.localRestore,
              );
              final ok = outcome?.applied == true;
              if (ok && ctx.mounted) Navigator.of(ctx).pop(memberId);
              return ok;
            },
          ),
        ),
      ),
    ),
  );
  if (approved != null) {
    if (context.mounted) _toast(context, '已恢复进度包（不含收藏/追剧等完整数据）');
    return true;
  }
  return false;
}
