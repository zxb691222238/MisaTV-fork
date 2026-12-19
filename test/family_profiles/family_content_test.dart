// 内容门禁：分级、缺失分级、设备与成员限制、入口类别。
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/family_profiles/family_profiles.dart';

import 'family_test_support.dart';

void main() {
  final device = familyLimits();

  group('familyContentAllowed 分级', () {
    test('已知分级在成员上限内允许', () {
      expect(
        familyContentAllowed(
          member: familyMember(maxRating: 12),
          device: device,
          surface: FamilySurface.recommend,
          blockedByFilter: false,
          rating: 12,
        ),
        isTrue,
      );
    });

    test('超过成员或设备上限时拒绝', () {
      expect(
        familyContentAllowed(
          member: familyMember(maxRating: 12),
          device: device,
          surface: FamilySurface.recommend,
          blockedByFilter: false,
          rating: 16,
        ),
        isFalse,
      );
      expect(
        familyContentAllowed(
          member: familyMember(),
          device: familyLimits(maxRating: 6),
          surface: FamilySurface.history,
          blockedByFilter: false,
          rating: 12,
        ),
        isFalse,
      );
    });

    test('缺失分级绝不当作通过', () {
      for (final surface in FamilySurface.all) {
        expect(
          familyContentAllowed(
            member: familyMember(),
            device: device,
            surface: surface,
            blockedByFilter: false,
            rating: null,
          ),
          isFalse,
          reason: 'surface=$surface',
        );
      }
    });

    test('越界分级与未知入口都不通过', () {
      expect(
        familyContentAllowed(
          member: familyMember(),
          device: device,
          surface: FamilySurface.favorite,
          blockedByFilter: false,
          rating: 19,
        ),
        isFalse,
      );
      expect(
        familyContentAllowed(
          member: familyMember(),
          device: device,
          surface: FamilySurface.favorite,
          blockedByFilter: false,
          rating: -1,
        ),
        isFalse,
      );
      expect(
        familyContentAllowed(
          member: familyMember(),
          device: device,
          surface: 'player',
          blockedByFilter: false,
          rating: 0,
        ),
        isFalse,
      );
    });

    test('宿主过滤命中时一票否决', () {
      for (final surface in FamilySurface.all) {
        expect(
          familyContentAllowed(
            member: familyMember(),
            device: device,
            surface: surface,
            blockedByFilter: true,
            rating: 0,
          ),
          isFalse,
          reason: 'surface=$surface',
        );
      }
    });
  });

  group('familyContentAllowed 入口与权限', () {
    test('搜索与下载分别受成员开关限制', () {
      final restricted = familyMember(
        allowSearch: false,
        allowDownloads: false,
      );
      expect(
        familyContentAllowed(
          member: restricted,
          device: device,
          surface: FamilySurface.search,
          blockedByFilter: false,
          rating: 0,
        ),
        isFalse,
      );
      expect(
        familyContentAllowed(
          member: restricted,
          device: device,
          surface: FamilySurface.download,
          blockedByFilter: false,
          rating: 0,
        ),
        isFalse,
      );
      // 同一内容在推荐、历史、收藏等入口仍可正常展示。
      for (final surface in <String>[
        FamilySurface.recommend,
        FamilySurface.history,
        FamilySurface.favorite,
        FamilySurface.follow,
        FamilySurface.reminder,
        FamilySurface.push,
      ]) {
        expect(
          familyContentAllowed(
            member: restricted,
            device: device,
            surface: surface,
            blockedByFilter: false,
            rating: 0,
          ),
          isTrue,
          reason: 'surface=$surface',
        );
      }
    });

    test('设备关闭搜索或下载时成员设置不能放宽', () {
      final member = familyMember(allowSearch: true, allowDownloads: true);
      final strictDevice = familyLimits(
        allowSearch: false,
        allowDownloads: false,
      );
      expect(
        familyContentAllowed(
          member: member,
          device: strictDevice,
          surface: FamilySurface.search,
          blockedByFilter: false,
          rating: 6,
        ),
        isFalse,
      );
      expect(
        familyContentAllowed(
          member: member,
          device: strictDevice,
          surface: FamilySurface.download,
          blockedByFilter: false,
          rating: 6,
        ),
        isFalse,
      );
    });

    test('儿童标识本身不额外放宽或收紧，仍按限制执行', () {
      final child = familyMember(child: true);
      expect(
        familyContentAllowed(
          member: child,
          device: device,
          surface: FamilySurface.search,
          blockedByFilter: false,
          rating: 18,
        ),
        isTrue,
      );
      expect(
        familyContentAllowed(
          member: child,
          device: device,
          surface: FamilySurface.search,
          blockedByFilter: false,
          rating: null,
        ),
        isFalse,
      );
    });
  });
}
