// 04A 家庭档案与儿童权限：纯判定规则。
//
// 边界：
// - 规则只读传入的不可变快照，不读环境、不写存储、不保存验证结果；
// - 宿主要在 onRequest / onConfirm 内重新读取当前档案并再次调用这些规则，
//   界面禁用只是提示，不能作为唯一防线；
// - 分级缺失（null）与未知入口都按不可见处理，绝不把无数据当成通过。

import 'family_profile_models.dart';

/// 设备下限与成员个人设置逐项取更严的一方。
///
/// 与主工程 `ViewerProfile.effectiveRestriction` 的语义一致：
/// 设备 maxRating 更小、设备关闭搜索/下载时，成员设置不能放宽。
/// 越界分级按区间收敛（小于 0 视为 0，大于 18 视为 18）。
FamilyLimits effectiveFamilyLimits(FamilyMember member, FamilyLimits device) {
  final memberRating = _clamped(member.maxRating);
  final deviceRating = _clamped(device.maxRating);
  return (
    maxRating: memberRating < deviceRating ? memberRating : deviceRating,
    allowSearch: member.allowSearch && device.allowSearch,
    allowDownloads: member.allowDownloads && device.allowDownloads,
  );
}

/// 单条内容在指定入口是否可见。
///
/// [blockedByFilter] 是宿主已经算好的内容过滤结果（关键词 / 分类 / 来源）；
/// [rating] 是可信分级，null 表示缺失或不可信——一律不通过。
/// 搜索与下载还分别受成员与设备取严后的 allowSearch / allowDownloads 限制。
bool familyContentAllowed({
  required FamilyMember member,
  required FamilyLimits device,
  required String surface,
  required bool blockedByFilter,
  required int? rating,
}) {
  if (!_knownSurfaces.contains(surface)) return false;
  if (blockedByFilter) return false;
  if (rating == null) return false;
  if (rating < familyRatingMin || rating > familyRatingMax) return false;
  final limits = effectiveFamilyLimits(member, device);
  if (rating > limits.maxRating) return false;
  switch (surface) {
    case FamilySurface.search:
      return limits.allowSearch;
    case FamilySurface.download:
      return limits.allowDownloads;
    default:
      return true;
  }
}

/// 判断一次档案请求是否需要家长验证。
///
/// [active] 是宿主当前活动档案，[target] 是请求目标（新建时为草稿），
/// [previous] 是编辑前的同一档案快照；新建、切换、导出、导入不需要它。
/// 无活动档案、目标失效、id 冲突或字段越界都返回 [FamilyAccess.deny]，
/// 宿主仍应重新读取当前档案并拒绝已经过期的请求。
FamilyAccess familyAccess({
  required FamilyMember active,
  required FamilyMember target,
  required FamilyAction action,
  required FamilyMember? previous,
}) {
  switch (action) {
    case FamilyAction.switchMember:
      if (target.id.isEmpty) return FamilyAccess.deny;
      if (target.id == active.id) return FamilyAccess.allow;
      if (!_validRating(target.maxRating)) return FamilyAccess.deny;
      if (!active.child) return FamilyAccess.allow;
      // 离开儿童档案（切换到成人档案）一律需要家长验证；
      // 切换到更宽松的儿童档案同样需要验证，更严或相同则直接允许。
      if (!target.child) return FamilyAccess.verify;
      return _isWider(target, active)
          ? FamilyAccess.verify
          : FamilyAccess.allow;

    case FamilyAction.create:
      if (active.child) return FamilyAccess.deny;
      if (target.id.isNotEmpty) return FamilyAccess.deny;
      if (target.isDefault) return FamilyAccess.deny;
      if (target.name.trim().isEmpty) return FamilyAccess.deny;
      if (!_validRating(target.maxRating)) return FamilyAccess.deny;
      // 创建成人档案会新增一个可访问全部内容的身份，需要家长验证；
      // 创建儿童档案只收紧权限，已处于成人档案的管理者可直接完成。
      return target.child ? FamilyAccess.allow : FamilyAccess.verify;

    case FamilyAction.edit:
      if (active.child) return FamilyAccess.deny;
      if (target.id.isEmpty) return FamilyAccess.deny;
      if (target.name.trim().isEmpty) return FamilyAccess.deny;
      if (!_validRating(target.maxRating)) return FamilyAccess.deny;
      if (previous == null || previous.id != target.id) {
        return FamilyAccess.deny;
      }
      // 默认身份只能由宿主迁移逻辑维护，编辑不能翻转。
      if (target.isDefault != previous.isDefault) return FamilyAccess.deny;
      // 放宽任一限制（分级变大、搜索或下载由关变开）需要家长验证。
      if (_isWider(target, previous)) return FamilyAccess.verify;
      // 儿童档案升为成人档案属于放宽访问类别，需要验证。
      if (!target.child && previous.child) return FamilyAccess.verify;
      // 把当前活动成人档案改成儿童档案时，先验证/建立可退出的保护，
      // 避免管理者把自己锁进儿童档案。
      if (target.child && !previous.child && target.id == active.id) {
        return FamilyAccess.verify;
      }
      return FamilyAccess.allow;

    case FamilyAction.exportData:
      if (target.id.isEmpty) return FamilyAccess.deny;
      // 儿童只能导出自己的数据；导出他人档案属于越权读取。
      if (active.child && target.id != active.id) return FamilyAccess.deny;
      return FamilyAccess.allow;

    case FamilyAction.importData:
      if (target.id.isEmpty) return FamilyAccess.deny;
      // 导入会覆盖个人数据，儿童不能触发，成人也必须通过家长验证。
      if (active.child) return FamilyAccess.deny;
      return FamilyAccess.verify;
  }
}

final Set<String> _knownSurfaces = FamilySurface.all.toSet();

int _clamped(int value) {
  if (value < familyRatingMin) return familyRatingMin;
  if (value > familyRatingMax) return familyRatingMax;
  return value;
}

bool _validRating(int value) =>
    value >= familyRatingMin && value <= familyRatingMax;

bool _isWider(FamilyMember a, FamilyMember b) =>
    _clamped(a.maxRating) > _clamped(b.maxRating) ||
    (a.allowSearch && !b.allowSearch) ||
    (a.allowDownloads && !b.allowDownloads);
