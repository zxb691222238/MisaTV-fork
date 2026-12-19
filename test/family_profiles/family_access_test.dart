// 权限矩阵：单人默认、成人甲乙、同名成员、儿童、更严/更宽设置与各入口。
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/family_profiles/family_profiles.dart';

import 'family_test_support.dart';

void main() {
  final adultA = familyMember(id: 'a', name: '爸爸', isDefault: true);
  final adultB = familyMember(id: 'b', name: '妈妈');
  final child12 = familyMember(
    id: 'c',
    name: '小明',
    child: true,
    maxRating: 12,
    allowSearch: false,
    allowDownloads: false,
  );
  final child12Twin = familyMember(
    id: 'd',
    name: '小明',
    child: true,
    maxRating: 12,
    allowSearch: false,
    allowDownloads: false,
  );
  final child16 = familyMember(
    id: 'e',
    name: '小红',
    child: true,
    maxRating: 16,
    allowSearch: true,
    allowDownloads: false,
  );
  final child6 = familyMember(
    id: 'f',
    name: '小刚',
    child: true,
    maxRating: 6,
    allowSearch: false,
    allowDownloads: false,
  );

  FamilyAccess access(
    FamilyMember active,
    FamilyMember target,
    FamilyAction action, {
    FamilyMember? previous,
  }) => familyAccess(
    active: active,
    target: target,
    action: action,
    previous: previous,
  );

  group('切换档案', () {
    test('单人默认档案切换到自己直接允许', () {
      expect(
        access(adultA, adultA, FamilyAction.switchMember),
        FamilyAccess.allow,
      );
    });

    test('成人之间、成人到儿童直接允许', () {
      expect(
        access(adultA, adultB, FamilyAction.switchMember),
        FamilyAccess.allow,
      );
      expect(
        access(adultB, child12, FamilyAction.switchMember),
        FamilyAccess.allow,
      );
    });

    test('儿童切到成人必须验证', () {
      expect(
        access(child12, adultA, FamilyAction.switchMember),
        FamilyAccess.verify,
      );
    });

    test('儿童切到更严或同级的儿童档案直接允许，更宽需要验证', () {
      expect(
        access(child12, child6, FamilyAction.switchMember),
        FamilyAccess.allow,
      );
      expect(
        access(child12, child12Twin, FamilyAction.switchMember),
        FamilyAccess.allow,
      );
      expect(
        access(child12, child16, FamilyAction.switchMember),
        FamilyAccess.verify,
      );
    });

    test('同名成员按 id 判定，不按名字合并', () {
      // 两档案同名「小明」，id 不同；更严方向允许、更宽方向验证。
      expect(
        access(child12, child12Twin, FamilyAction.switchMember),
        FamilyAccess.allow,
      );
      expect(
        access(child12, child6, FamilyAction.switchMember),
        FamilyAccess.allow,
      );
      expect(child12.name, child12Twin.name);
      expect(child12.id, isNot(child12Twin.id));
    });

    test('空标识或越界分级的目标一律拒绝', () {
      final emptyId = familyMember(id: '', name: '无标识');
      final corrupt = familyMember(id: 'z', name: '损坏', maxRating: 42);
      expect(
        access(adultA, emptyId, FamilyAction.switchMember),
        FamilyAccess.deny,
      );
      expect(
        access(adultA, corrupt, FamilyAction.switchMember),
        FamilyAccess.deny,
      );
    });
  });

  group('创建档案', () {
    test('成人创建儿童档案直接允许', () {
      final draft = familyMember(
        id: '',
        name: '宝宝',
        child: true,
        maxRating: 6,
        allowSearch: false,
        allowDownloads: false,
      );
      expect(access(adultA, draft, FamilyAction.create), FamilyAccess.allow);
    });

    test('创建成人档案需要家长验证', () {
      final draft = familyMember(id: '', name: '新成人');
      expect(access(adultA, draft, FamilyAction.create), FamilyAccess.verify);
    });

    test('儿童不能通过创建入口绕过', () {
      final draft = familyMember(id: '', name: '新档案');
      expect(access(child12, draft, FamilyAction.create), FamilyAccess.deny);
    });

    test('新建必须无 id、非默认、名字有效、分级合法', () {
      final withId = familyMember(id: 'x', name: '新档案');
      final asDefault = familyMember(id: '', name: '新档案', isDefault: true);
      final emptyName = familyMember(id: '', name: '   ');
      final corrupt = familyMember(id: '', name: '新档案', maxRating: -1);
      expect(access(adultA, withId, FamilyAction.create), FamilyAccess.deny);
      expect(access(adultA, asDefault, FamilyAction.create), FamilyAccess.deny);
      expect(access(adultA, emptyName, FamilyAction.create), FamilyAccess.deny);
      expect(access(adultA, corrupt, FamilyAction.create), FamilyAccess.deny);
    });
  });

  group('编辑档案', () {
    test('改名与换头像保留身份，直接允许', () {
      final renamed = familyMember(
        id: adultA.id,
        name: '爸爸（新）',
        avatarKey: 'avatar_builtin_star',
        isDefault: true,
      );
      expect(
        access(adultA, renamed, FamilyAction.edit, previous: adultA),
        FamilyAccess.allow,
      );
    });

    test('儿童档案收紧限制直接允许，放宽需要验证', () {
      final tighter = familyMember(
        id: child12.id,
        name: child12.name,
        child: true,
        maxRating: 6,
        allowSearch: false,
        allowDownloads: false,
      );
      final widerRating = familyMember(
        id: child12.id,
        name: child12.name,
        child: true,
        maxRating: 16,
        allowSearch: false,
        allowDownloads: false,
      );
      final openedSearch = familyMember(
        id: child12.id,
        name: child12.name,
        child: true,
        maxRating: 12,
        allowSearch: true,
        allowDownloads: false,
      );
      expect(
        access(adultA, tighter, FamilyAction.edit, previous: child12),
        FamilyAccess.allow,
      );
      expect(
        access(adultA, widerRating, FamilyAction.edit, previous: child12),
        FamilyAccess.verify,
      );
      expect(
        access(adultA, openedSearch, FamilyAction.edit, previous: child12),
        FamilyAccess.verify,
      );
    });

    test('儿童升为成人需要验证，成人转儿童时仅活动本人需要验证', () {
      final promoted = familyMember(
        id: child12.id,
        name: child12.name,
        maxRating: 12,
        allowSearch: false,
        allowDownloads: false,
      );
      expect(
        access(adultA, promoted, FamilyAction.edit, previous: child12),
        FamilyAccess.verify,
      );

      final selfLock = familyMember(
        id: adultA.id,
        name: adultA.name,
        isDefault: true,
        child: true,
      );
      expect(
        access(adultA, selfLock, FamilyAction.edit, previous: adultA),
        FamilyAccess.verify,
      );

      final otherLock = familyMember(
        id: adultA.id,
        name: adultA.name,
        isDefault: true,
        child: true,
      );
      expect(
        access(adultB, otherLock, FamilyAction.edit, previous: adultA),
        FamilyAccess.allow,
      );
    });

    test('默认身份不能由编辑翻转', () {
      final dropDefault = familyMember(id: adultA.id, name: adultA.name);
      final addDefault = familyMember(
        id: adultB.id,
        name: adultB.name,
        isDefault: true,
      );
      expect(
        access(adultA, dropDefault, FamilyAction.edit, previous: adultA),
        FamilyAccess.deny,
      );
      expect(
        access(adultA, addDefault, FamilyAction.edit, previous: adultB),
        FamilyAccess.deny,
      );
    });

    test('儿童不能编辑任何档案', () {
      final renamed = familyMember(id: adultA.id, name: '改名', isDefault: true);
      expect(
        access(child12, renamed, FamilyAction.edit, previous: adultA),
        FamilyAccess.deny,
      );
    });

    test('缺少基线、目标错位、名字或分级无效都拒绝', () {
      expect(access(adultA, adultA, FamilyAction.edit), FamilyAccess.deny);
      final other = familyMember(id: adultB.id, name: adultB.name);
      expect(
        access(adultA, other, FamilyAction.edit, previous: adultA),
        FamilyAccess.deny,
      );
      final emptyName = familyMember(id: adultA.id, name: ' ', isDefault: true);
      expect(
        access(adultA, emptyName, FamilyAction.edit, previous: adultA),
        FamilyAccess.deny,
      );
      final corrupt = familyMember(
        id: adultA.id,
        name: adultA.name,
        isDefault: true,
        maxRating: 19,
      );
      expect(
        access(adultA, corrupt, FamilyAction.edit, previous: adultA),
        FamilyAccess.deny,
      );
    });
  });

  group('备份入口', () {
    test('儿童只能导出自己，成人可导出任意档案', () {
      expect(
        access(child12, child12, FamilyAction.exportData),
        FamilyAccess.allow,
      );
      expect(
        access(child12, adultA, FamilyAction.exportData),
        FamilyAccess.deny,
      );
      expect(
        access(adultA, adultB, FamilyAction.exportData),
        FamilyAccess.allow,
      );
    });

    test('导入一律需要验证，儿童不能导入', () {
      expect(
        access(adultA, adultA, FamilyAction.importData),
        FamilyAccess.verify,
      );
      expect(
        access(child12, child12, FamilyAction.importData),
        FamilyAccess.deny,
      );
    });

    test('备份目标缺少标识时拒绝', () {
      final noId = familyMember(id: '', name: '无标识');
      expect(access(adultA, noId, FamilyAction.exportData), FamilyAccess.deny);
      expect(access(adultA, noId, FamilyAction.importData), FamilyAccess.deny);
    });
  });
}
