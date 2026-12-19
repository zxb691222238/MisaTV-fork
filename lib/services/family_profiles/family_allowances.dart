// 04A/04-02 儿童明确许可：家长为指定档案、订阅与稳定作品放行未知分级内容。
//
// 边界：
// - 许可只覆盖未知分级；不能越过设备/成员分级上限、关键词过滤、
//   禁止搜索或禁止下载；
// - 许可按 memberId + profileId(订阅) + workId 三元组生效，不按片名，
//   同名的不同站点/版本不会继承；
// - 本模块不持久化，A 负责存储与在共享门禁里调用这里的判定。

import 'family_profile_models.dart';
import 'family_profile_rules.dart';

/// 单条家长许可。workId 必须是宿主给出的稳定、不含链接的标识。
typedef FamilyAllowance = ({
  String memberId,
  String profileId,
  String workId,
  int grantedAtMs,
});

/// 内容判定结果：既区分「允许」，也区分拒绝原因，便于宿主展示与测试。
enum FamilyContentVerdict {
  allowed,
  guardianApproved,
  unknownRating,
  invalidRating,
  blockedByFilter,
  deviceLimit,
  memberLimit,
  searchDisabled,
  downloadDisabled,
  unknownSurface,
}

/// 许可数据集合。只保存三元组，不保存播放地址、标题或凭据。
class FamilyAllowanceBook {
  const FamilyAllowanceBook._(this.entries);

  factory FamilyAllowanceBook.empty() =>
      const FamilyAllowanceBook._(<FamilyAllowance>[]);

  /// 宽容解析：结构损坏或包含未知字段时返回 null，绝不静默当成空集合。
  static FamilyAllowanceBook? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final version = map['version'];
    if (version is! int || version < 1 || version > currentVersion) return null;
    final list = map['entries'];
    if (list is! List) return null;
    final entries = <FamilyAllowance>[];
    for (final item in list) {
      if (item is! Map) return null;
      final entry = Map<String, dynamic>.from(item);
      final memberId = entry['memberId'];
      final profileId = entry['profileId'];
      final workId = entry['workId'];
      final grantedAtMs = entry['grantedAtMs'];
      if (memberId is! String || memberId.isEmpty) return null;
      if (profileId is! String || profileId.isEmpty) return null;
      if (workId is! String || workId.isEmpty) return null;
      if (grantedAtMs is! int) return null;
      // 只接受已知键，防止把地址/凭据字段混进许可集合。
      if (entry.keys.any(
        (key) => !const {
          'memberId',
          'profileId',
          'workId',
          'grantedAtMs',
        }.contains(key),
      )) {
        return null;
      }
      entries.add((
        memberId: memberId,
        profileId: profileId,
        workId: workId,
        grantedAtMs: grantedAtMs,
      ));
    }
    return FamilyAllowanceBook._(_dedupe(entries));
  }

  static const int currentVersion = 1;

  final List<FamilyAllowance> entries;

  bool get isEmpty => entries.isEmpty;

  Map<String, dynamic> toJson() => {
    'version': currentVersion,
    'entries': [
      for (final entry in entries)
        {
          'memberId': entry.memberId,
          'profileId': entry.profileId,
          'workId': entry.workId,
          'grantedAtMs': entry.grantedAtMs,
        },
    ],
  };

  bool allows({
    required String memberId,
    required String profileId,
    required String workId,
  }) {
    if (memberId.isEmpty || profileId.isEmpty || workId.isEmpty) return false;
    for (final entry in entries) {
      if (entry.memberId == memberId &&
          entry.profileId == profileId &&
          entry.workId == workId &&
          entry.workId.isNotEmpty) {
        return true;
      }
    }
    return false;
  }

  /// 同一三元组只保留最早一条；再次许可返回原集合（幂等）。
  FamilyAllowanceBook grant(FamilyAllowance entry) {
    if (entry.memberId.isEmpty ||
        entry.profileId.isEmpty ||
        entry.workId.isEmpty) {
      return this;
    }
    if (allows(
      memberId: entry.memberId,
      profileId: entry.profileId,
      workId: entry.workId,
    )) {
      return this;
    }
    return FamilyAllowanceBook._(_dedupe([...entries, entry]));
  }

  FamilyAllowanceBook revoke({
    required String memberId,
    required String profileId,
    required String workId,
  }) {
    return FamilyAllowanceBook._([
      for (final entry in entries)
        if (entry.memberId != memberId ||
            entry.profileId != profileId ||
            entry.workId != workId)
          entry,
    ]);
  }

  /// 删除某档案的全部许可（删除成员时由 A 调用）。
  FamilyAllowanceBook revokeMember(String memberId) => FamilyAllowanceBook._([
    for (final entry in entries)
      if (entry.memberId != memberId) entry,
  ]);

  static List<FamilyAllowance> _dedupe(List<FamilyAllowance> raw) {
    final seen = <String>{};
    final out = <FamilyAllowance>[];
    for (final entry in raw) {
      final key =
          '${entry.memberId}\u0000${entry.profileId}\u0000${entry.workId}';
      if (!seen.add(key)) continue;
      out.add(entry);
    }
    return List<FamilyAllowance>.unmodifiable(out);
  }

  @override
  bool operator ==(Object other) =>
      other is FamilyAllowanceBook &&
      other.entries.length == entries.length &&
      other.entries.every(entries.contains);

  @override
  int get hashCode => Object.hashAll([
    for (final entry in entries)
      Object.hash(
        entry.memberId,
        entry.profileId,
        entry.workId,
        entry.grantedAtMs,
      ),
  ]);
}

/// 带家长许可的内容判定。
///
/// [guardianApproved] 只放宽“没有可信分级”的情况；已知分级超过上限、
/// 关键词命中、搜索/下载被禁用时，许可无效。
FamilyContentVerdict familyContentVerdict({
  required FamilyMember member,
  required FamilyLimits device,
  required String surface,
  required bool blockedByFilter,
  required int? rating,
  bool guardianApproved = false,
}) {
  if (!FamilySurface.all.contains(surface)) {
    return FamilyContentVerdict.unknownSurface;
  }
  if (blockedByFilter) return FamilyContentVerdict.blockedByFilter;
  final limits = effectiveFamilyLimits(member, device);
  if (surface == FamilySurface.search && !limits.allowSearch) {
    return FamilyContentVerdict.searchDisabled;
  }
  if (surface == FamilySurface.download && !limits.allowDownloads) {
    return FamilyContentVerdict.downloadDisabled;
  }
  if (rating != null) {
    if (rating < familyRatingMin || rating > familyRatingMax) {
      return FamilyContentVerdict.invalidRating;
    }
    if (rating > limits.maxRating) {
      return device.maxRating <= member.maxRating
          ? FamilyContentVerdict.deviceLimit
          : FamilyContentVerdict.memberLimit;
    }
    return FamilyContentVerdict.allowed;
  }
  // 未知分级：没有家长明确许可时默认不开放。
  return guardianApproved
      ? FamilyContentVerdict.guardianApproved
      : FamilyContentVerdict.unknownRating;
}

/// 便捷布尔版本；只有明确允许（含家长许可）才为 true。
bool familyContentAllowedByProfile({
  required FamilyMember member,
  required FamilyLimits device,
  required String surface,
  required bool blockedByFilter,
  required int? rating,
  bool guardianApproved = false,
}) {
  final verdict = familyContentVerdict(
    member: member,
    device: device,
    surface: surface,
    blockedByFilter: blockedByFilter,
    rating: rating,
    guardianApproved: guardianApproved,
  );
  return verdict == FamilyContentVerdict.allowed ||
      verdict == FamilyContentVerdict.guardianApproved;
}
