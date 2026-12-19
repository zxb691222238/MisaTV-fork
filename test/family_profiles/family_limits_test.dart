// 生效限制：设备下限与成员设置逐项取严。
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/family_profiles/family_profiles.dart';

import 'family_test_support.dart';

void main() {
  group('effectiveFamilyLimits', () {
    test('设备与成员都宽松时保持不限', () {
      final result = effectiveFamilyLimits(familyMember(), familyLimits());
      expect(result, (maxRating: 18, allowSearch: true, allowDownloads: true));
    });

    test('设备更严时逐项取设备值', () {
      final result = effectiveFamilyLimits(
        familyMember(),
        familyLimits(maxRating: 12, allowSearch: false),
      );
      expect(result, (maxRating: 12, allowSearch: false, allowDownloads: true));
    });

    test('成员更严时逐项取成员值', () {
      final result = effectiveFamilyLimits(
        familyMember(maxRating: 6, allowSearch: false, allowDownloads: false),
        familyLimits(),
      );
      expect(result, (maxRating: 6, allowSearch: false, allowDownloads: false));
    });

    test('不同维度各自取更严的一方', () {
      final result = effectiveFamilyLimits(
        familyMember(maxRating: 16, allowSearch: true, allowDownloads: false),
        familyLimits(maxRating: 12, allowSearch: false, allowDownloads: true),
      );
      expect(result, (
        maxRating: 12,
        allowSearch: false,
        allowDownloads: false,
      ));
    });

    test('越界分级按区间收敛，不把损坏值当放宽', () {
      expect(
        effectiveFamilyLimits(
          familyMember(maxRating: 99),
          familyLimits(),
        ).maxRating,
        18,
      );
      expect(
        effectiveFamilyLimits(
          familyMember(maxRating: -5),
          familyLimits(),
        ).maxRating,
        0,
      );
      expect(
        effectiveFamilyLimits(
          familyMember(),
          familyLimits(maxRating: -1),
        ).maxRating,
        0,
      );
    });
  });
}
