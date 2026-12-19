// 契约测试：只导入对外唯一入口，验证 A 可以按 api.txt 直接调用。
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/family_profiles/family_profiles.dart';

void main() {
  test('唯一入口导出数据形状、枚举与规则函数', () {
    final member = (
      id: 'a',
      name: '爸爸',
      avatarKey: familyDefaultAvatarKey,
      child: false,
      isDefault: true,
      maxRating: 18,
      allowSearch: true,
      allowDownloads: true,
    );
    final device = (maxRating: 18, allowSearch: true, allowDownloads: true);

    expect(member.id, 'a');
    expect(member.child, isFalse);
    expect(familyDefaultAvatarKey, 'avatar_builtin_default');
    expect(familyProfileAvatarKeys, contains(familyDefaultAvatarKey));
    expect(familyRatingChoices, <int>[0, 6, 12, 16, 18]);

    expect(FamilyAction.values, <FamilyAction>[
      FamilyAction.create,
      FamilyAction.edit,
      FamilyAction.switchMember,
      FamilyAction.exportData,
      FamilyAction.importData,
    ]);
    expect(FamilyAccess.values, <FamilyAccess>[
      FamilyAccess.allow,
      FamilyAccess.verify,
      FamilyAccess.deny,
    ]);
    expect(FamilySurface.all, <String>[
      'search',
      'recommend',
      'history',
      'favorite',
      'follow',
      'download',
      'reminder',
      'push',
    ]);

    final FamilyLimits effective = effectiveFamilyLimits(member, device);
    expect(effective, (maxRating: 18, allowSearch: true, allowDownloads: true));

    final access = familyAccess(
      active: member,
      target: member,
      action: FamilyAction.switchMember,
      previous: null,
    );
    expect(access, FamilyAccess.allow);

    final allowed = familyContentAllowed(
      member: member,
      device: device,
      surface: FamilySurface.search,
      blockedByFilter: false,
      rating: 12,
    );
    expect(allowed, isTrue);
  });

  test('面板与备份选择器的构造签名可直接使用', () {
    final member = (
      id: 'a',
      name: '爸爸',
      avatarKey: familyDefaultAvatarKey,
      child: false,
      isDefault: true,
      maxRating: 18,
      allowSearch: true,
      allowDownloads: true,
    );
    final device = (maxRating: 18, allowSearch: true, allowDownloads: true);
    final panel = FamilyProfilesPanel(
      members: <FamilyMember>[member],
      activeId: 'a',
      deviceLimits: device,
      hasGuardianPassword: false,
      tv: false,
      onRequest: (action, target) async => true,
    );
    final picker = FamilyBackupPicker(
      members: <FamilyMember>[member],
      importing: true,
      sourceMemberId: 'a',
      legacy: false,
      tv: true,
      onConfirm: (memberId) async => true,
    );
    expect(panel.activeId, 'a');
    expect(panel.members.single.id, 'a');
    expect(picker.importing, isTrue);
    expect(picker.legacy, isFalse);
  });
}
