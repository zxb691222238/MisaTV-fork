// 儿童明确许可：三元组范围、书集去重/撤回/损坏解析、判定边界与管理面板。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/family_profiles/family_profiles.dart';

import 'family_test_support.dart';

void main() {
  final adultA = familyMember(id: 'a', name: '爸爸', isDefault: true);
  final childC = familyMember(
    id: 'c',
    name: '小童',
    child: true,
    maxRating: 10,
    allowSearch: false,
    allowDownloads: false,
  );

  FamilyAllowance allowance({
    String memberId = 'c',
    String profileId = 'p1',
    String workId = 'w1',
    int grantedAtMs = 100,
  }) => (
    memberId: memberId,
    profileId: profileId,
    workId: workId,
    grantedAtMs: grantedAtMs,
  );

  group('FamilyAllowanceBook', () {
    test('只对档案 + 订阅 + 稳定作品三元组生效', () {
      final book = FamilyAllowanceBook.empty().grant(allowance());
      expect(book.allows(memberId: 'c', profileId: 'p1', workId: 'w1'), isTrue);
      expect(
        book.allows(memberId: 'a', profileId: 'p1', workId: 'w1'),
        isFalse,
      );
      expect(
        book.allows(memberId: 'c', profileId: 'p2', workId: 'w1'),
        isFalse,
      );
      expect(
        book.allows(memberId: 'c', profileId: 'p1', workId: 'w2'),
        isFalse,
      );
      // 同名不同站点/版本是不同的 workId，不继承。
      final otherSite = FamilyAllowanceBook.empty().grant(
        allowance(workId: 'siteB|w1'),
      );
      expect(
        otherSite.allows(memberId: 'c', profileId: 'p1', workId: 'w1'),
        isFalse,
      );
    });

    test('重复授权幂等，撤回只删除指定条目', () {
      final once = FamilyAllowanceBook.empty().grant(allowance());
      final twice = once.grant(allowance(grantedAtMs: 999));
      expect(twice.entries, hasLength(1));
      expect(identical(twice, once), isTrue);
      final two = twice.grant(allowance(workId: 'w2'));
      expect(two.entries, hasLength(2));
      final revoked = two.revoke(memberId: 'c', profileId: 'p1', workId: 'w1');
      expect(revoked.entries, hasLength(1));
      expect(revoked.entries.single.workId, 'w2');
      expect(revoked.revokeMember('c').isEmpty, isTrue);
    });

    test('JSON 往返与损坏数据拒绝', () {
      final book = FamilyAllowanceBook.empty()
          .grant(allowance())
          .grant(allowance(workId: 'w2', grantedAtMs: 200));
      final parsed = FamilyAllowanceBook.tryFromJson(book.toJson());
      expect(parsed, isNotNull);
      expect(parsed!.entries, hasLength(2));
      expect(parsed.toJson(), book.toJson());

      expect(FamilyAllowanceBook.tryFromJson(null), isNull);
      expect(
        FamilyAllowanceBook.tryFromJson({'version': 99, 'entries': const []}),
        isNull,
      );
      expect(
        FamilyAllowanceBook.tryFromJson({
          'version': 1,
          'entries': [
            {
              'memberId': 'c',
              'profileId': 'p1',
              'workId': 'w1',
              'grantedAtMs': 1,
              'token': 'x',
            },
          ],
        }),
        isNull,
      );
    });
  });

  group('familyContentVerdict', () {
    final device = familyLimits();

    test('未知分级默认不开放，家长许可只放宽未知分级', () {
      expect(
        familyContentVerdict(
          member: childC,
          device: device,
          surface: FamilySurface.favorite,
          blockedByFilter: false,
          rating: null,
        ),
        FamilyContentVerdict.unknownRating,
      );
      final approved = familyContentVerdict(
        member: childC,
        device: device,
        surface: FamilySurface.favorite,
        blockedByFilter: false,
        rating: null,
        guardianApproved: true,
      );
      expect(approved, FamilyContentVerdict.guardianApproved);
      expect(
        familyContentAllowedByProfile(
          member: childC,
          device: device,
          surface: FamilySurface.favorite,
          blockedByFilter: false,
          rating: null,
          guardianApproved: true,
        ),
        isTrue,
      );
    });

    test('已知分级超过上限时许可无效', () {
      expect(
        familyContentVerdict(
          member: childC,
          device: device,
          surface: FamilySurface.favorite,
          blockedByFilter: false,
          rating: 12,
          guardianApproved: true,
        ),
        FamilyContentVerdict.memberLimit,
      );
      expect(
        familyContentVerdict(
          member: familyMember(),
          device: familyLimits(maxRating: 6),
          surface: FamilySurface.favorite,
          blockedByFilter: false,
          rating: 12,
          guardianApproved: true,
        ),
        FamilyContentVerdict.deviceLimit,
      );
    });

    test('关键词屏蔽、禁止搜索/下载时许可无效', () {
      expect(
        familyContentVerdict(
          member: childC,
          device: device,
          surface: FamilySurface.favorite,
          blockedByFilter: true,
          rating: null,
          guardianApproved: true,
        ),
        FamilyContentVerdict.blockedByFilter,
      );
      expect(
        familyContentVerdict(
          member: childC,
          device: device,
          surface: FamilySurface.search,
          blockedByFilter: false,
          rating: null,
          guardianApproved: true,
        ),
        FamilyContentVerdict.searchDisabled,
      );
      expect(
        familyContentVerdict(
          member: childC,
          device: device,
          surface: FamilySurface.download,
          blockedByFilter: false,
          rating: null,
          guardianApproved: true,
        ),
        FamilyContentVerdict.downloadDisabled,
      );
      // 只禁用搜索的成人档案不应丢失其他入口的可看内容。
      final adultNoSearch = familyMember(allowSearch: false);
      expect(
        familyContentAllowedByProfile(
          member: adultNoSearch,
          device: device,
          surface: FamilySurface.recommend,
          blockedByFilter: false,
          rating: 12,
        ),
        isTrue,
      );
      expect(
        familyContentAllowedByProfile(
          member: adultNoSearch,
          device: device,
          surface: FamilySurface.search,
          blockedByFilter: false,
          rating: 12,
        ),
        isFalse,
      );
    });

    test('未知入口与非法分级拒绝', () {
      expect(
        familyContentVerdict(
          member: childC,
          device: device,
          surface: 'player',
          blockedByFilter: false,
          rating: 0,
        ),
        FamilyContentVerdict.unknownSurface,
      );
      expect(
        familyContentVerdict(
          member: childC,
          device: device,
          surface: FamilySurface.favorite,
          blockedByFilter: false,
          rating: 99,
        ),
        FamilyContentVerdict.invalidRating,
      );
    });
  });

  group('FamilyAllowedWorksPanel', () {
    Widget panel({
      required FamilyAllowanceBook book,
      required Future<bool> Function(FamilyAllowance) onGrant,
      required Future<bool> Function(FamilyAllowance) onRevoke,
      String activeId = 'a',
    }) => FamilyAllowedWorksPanel(
      members: <FamilyMember>[adultA, childC],
      activeId: activeId,
      profileId: 'p1',
      book: book,
      candidates: const [
        (workId: 'w1', title: '作品一', subtitle: '甲源'),
        (workId: 'w2', title: '作品二', subtitle: '乙源'),
      ],
      tv: false,
      nowMs: 1234,
      onGrant: onGrant,
      onRevoke: onRevoke,
    );

    testWidgets('家长可授予与撤回指定儿童作品', (tester) async {
      useScreen(tester, const Size(1280, 800));
      final grants = <FamilyAllowance>[];
      final revokes = <FamilyAllowance>[];
      var book = FamilyAllowanceBook.empty();
      Future<void> pump() async {
        await tester.pumpWidget(
          familyHost(
            StatefulBuilder(
              builder: (context, setState) => panel(
                book: book,
                onGrant: (entry) async {
                  grants.add(entry);
                  setState(() => book = book.grant(entry));
                  return true;
                },
                onRevoke: (entry) async {
                  revokes.add(entry);
                  setState(() {
                    book = book.revoke(
                      memberId: entry.memberId,
                      profileId: entry.profileId,
                      workId: entry.workId,
                    );
                  });
                  return true;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await pump();
      expect(
        find.byKey(const Key('family-allow-candidate-w1')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('family-allow-grant-w1')));
      await tester.pumpAndSettle();
      expect(grants.single.memberId, 'c');
      expect(grants.single.profileId, 'p1');
      expect(grants.single.workId, 'w1');
      expect(grants.single.grantedAtMs, 1234);
      expect(find.byKey(const Key('family-allow-entry-w1')), findsOneWidget);
      expect(find.byKey(const Key('family-allow-candidate-w1')), findsNothing);

      await tester.tap(find.byKey(const Key('family-allow-revoke-w1')));
      await tester.pumpAndSettle();
      expect(revokes.single.workId, 'w1');
      expect(find.byKey(const Key('family-allow-entry-w1')), findsNothing);
      expect(
        find.byKey(const Key('family-allow-candidate-w1')),
        findsOneWidget,
      );
    });

    testWidgets('儿童档案不能管理许可', (tester) async {
      useScreen(tester, const Size(1280, 800));
      await tester.pumpWidget(
        familyHost(
          panel(
            activeId: 'c',
            book: FamilyAllowanceBook.empty(),
            onGrant: (entry) async => true,
            onRevoke: (entry) async => true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('儿童档案不能管理许可'), findsOneWidget);
      expect(find.byKey(const Key('family-allow-candidate-w1')), findsNothing);
    });
  });
}
