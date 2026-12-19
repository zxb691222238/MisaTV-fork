/// Widget tests: default visibility, categories, search, groups, multi-select
/// move, preferences, save states, rollback, scope reset and late results.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';

import 'follow_harness.dart';

Future<void> _enterField(WidgetTester tester, String key, String text) async {
  final field = find.descendant(
    of: find.byKey(ValueKey<String>(key)),
    matching: find.byType(EditableText),
  );
  await tester.tap(field);
  await tester.pump();
  await tester.enterText(field, text);
  await tester.pump();
}

Finder _inCard(String workId, Finder matching) {
  return find.descendant(
    of: find.byKey(ValueKey<String>('follow-card-$workId')),
    matching: matching,
  );
}

FollowWork _twoEpisodeWork({
  String id = 'w1',
  String title = '连载剧',
  bool? ended = false,
  bool e1Watched = true,
  bool e2Watched = false,
  bool e2HasProgress = false,
}) {
  return followWork(
    id: id,
    title: title,
    ended: ended,
    episodes: <FollowEpisode>[
      ep(id: '${id}_e1', order: 1, watched: e1Watched),
      ep(
        id: '${id}_e2',
        order: 2,
        watched: e2Watched ? true : null,
        positionMs: e2HasProgress ? 120000 : 0,
        durationMs: e2HasProgress ? 600000 : 0,
        lastPlayedAt: e2HasProgress ? DateTime(2026, 12, 18, 9) : null,
      ),
    ],
  );
}

void main() {
  setUpAll(loadFollowTestFonts);

  group('default list, categories and search', () {
    testWidgets(
      'old favorites are visible by default with derived categories',
      (tester) async {
        final host = FollowHost(
          scope: 'm1|s1',
          brightness: Brightness.dark,
          works: <FollowWork>[
            _twoEpisodeWork(),
            followWork(
              id: 'w2',
              title: '想看剧',
              ended: null,
              episodes: <FollowEpisode>[ep(id: 'w2_e1', order: 1)],
            ),
          ],
        );
        await pumpFollowCenter(tester, host);
        await captureFollowScreenshot(tester, 'wide_list_dark');

        expect(find.text('追剧中心'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-w2')),
          findsOneWidget,
        );
        // Chips carry derived counts.
        expect(find.text('全部 2'), findsOneWidget);
        expect(find.text('正在追 1'), findsOneWidget);
        expect(find.text('想看 1'), findsOneWidget);
        expect(find.text('已看完 0'), findsOneWidget);

        // w1: e1 watched, e2 next -> continue e2, last seen e1, available up to 2.
        expect(_inCard('w1', find.text('上次看到')), findsOneWidget);
        expect(_inCard('w1', find.text('第1集')), findsOneWidget);
        expect(_inCard('w1', find.text('可看至')), findsOneWidget);
        expect(_inCard('w1', find.text('第2集')), findsOneWidget);
        expect(_inCard('w1', find.text('未看')), findsOneWidget);
        expect(_inCard('w1', find.text('1 集')), findsOneWidget);
        expect(_inCard('w1', find.text('继续观看 第2集')), findsOneWidget);
        expect(_inCard('w1', find.text('正在追')), findsOneWidget);

        // w2: nothing watched -> derived want to watch, next is e1.
        expect(_inCard('w2', find.text('想看')), findsOneWidget);
        expect(_inCard('w2', find.text('尚未观看')), findsOneWidget);
        expect(_inCard('w2', find.text('继续观看 第1集')), findsOneWidget);

        // Switch categories.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-category-status-want')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-w2')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const ValueKey<String>('follow-category-status-watching')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-w2')),
          findsNothing,
        );

        await tester.tap(
          find.byKey(
            const ValueKey<String>('follow-category-status-completed'),
          ),
        );
        await tester.pump();
        expect(find.text('这个分类下还没有作品'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey<String>('follow-category-all')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-w2')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'search filters by title and subtitle; scope change resets it',
      (tester) async {
        final host = FollowHost(
          scope: 'scope-A',
          works: <FollowWork>[
            followWork(
              id: 'w1',
              title: '星际迷航',
              subtitle: '第二季',
              episodes: <FollowEpisode>[ep(id: 'a1', order: 1)],
            ),
            followWork(
              id: 'w2',
              title: '厨房故事',
              subtitle: '美食篇',
              episodes: <FollowEpisode>[ep(id: 'b1', order: 1)],
            ),
          ],
        );
        await pumpFollowCenter(tester, host);
        await _enterField(tester, 'follow-search-field', '星际');
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-w2')),
          findsNothing,
        );

        await _enterField(tester, 'follow-search-field', '第二季');
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-w2')),
          findsNothing,
        );

        await _enterField(tester, 'follow-search-field', '不存在');
        expect(find.text('没有找到匹配的作品'), findsOneWidget);

        // Switch category and open the calendar before changing scope.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-category-status-want')),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-tab-calendar')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-week-prev')),
          findsOneWidget,
        );

        // Scope change discards page, category, search text and query.
        host.scope = 'scope-B';
        host.works = <FollowWork>[
          followWork(
            id: 'b1',
            title: 'B档案剧',
            episodes: <FollowEpisode>[ep(id: 'be1', order: 1)],
          ),
        ];
        host.book = FollowBook.empty();
        host.notify();
        await tester.pump();

        expect(
          find.byKey(const ValueKey<String>('follow-card-b1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-week-prev')),
          findsNothing,
        );
        expect(find.text('全部 1'), findsOneWidget);
        final editable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const ValueKey<String>('follow-search-field')),
            matching: find.byType(EditableText),
          ),
        );
        expect(editable.controller.text, isEmpty);
      },
    );

    testWidgets('empty favorites show an empty state', (tester) async {
      final host = FollowHost(scope: 's', works: const <FollowWork>[]);
      await pumpFollowCenter(tester, host);
      expect(find.text('还没有收藏作品'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-tab-calendar')),
      );
      await tester.pump();
      expect(find.text('暂无排期'), findsOneWidget);
    });

    testWidgets(
      'light and dark palettes render; narrow layout has no overflow',
      (tester) async {
        for (final brightness in <Brightness>[
          Brightness.dark,
          Brightness.light,
        ]) {
          final host = FollowHost(
            scope: 's-$brightness',
            works: <FollowWork>[_twoEpisodeWork()],
            brightness: brightness,
          );
          await pumpFollowCenter(tester, host, size: const Size(360, 740));
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const ValueKey<String>('follow-card-w1')),
            findsOneWidget,
          );
          expect(find.text('继续观看 第2集'), findsOneWidget);
          await captureFollowScreenshot(
            tester,
            brightness == Brightness.dark ? 'narrow_dark' : 'narrow_light',
          );
        }
      },
    );
  });

  group('groups, validation and save rollback', () {
    testWidgets(
      'create group validates empty and duplicate names; failure rolls back; retry succeeds',
      (tester) async {
        final host = FollowHost(
          scope: 's',
          works: <FollowWork>[_twoEpisodeWork()],
        );
        await pumpFollowCenter(tester, host);

        // Open dialog and submit empty name.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-new-group')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-group-input')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-confirm')),
        );
        await tester.pump();
        expect(find.text('分组名称不能为空'), findsOneWidget);
        expect(host.saveCalls, isEmpty);

        // Whitespace only is still empty.
        await _enterField(tester, 'follow-group-input', '   ');
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-confirm')),
        );
        await tester.pump();
        expect(find.text('分组名称不能为空'), findsOneWidget);
        expect(host.saveCalls, isEmpty);

        // Too long.
        await _enterField(tester, 'follow-group-input', 'a' * 25);
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-confirm')),
        );
        await tester.pump();
        expect(find.text('分组名称最多 24 个字'), findsOneWidget);
        expect(host.saveCalls, isEmpty);

        // Valid create with whitespace collapsed.
        await _enterField(tester, 'follow-group-input', '  周末   追 ');
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-confirm')),
        );
        await tester.pump();
        await tester.pump();
        expect(host.saveCalls, hasLength(1));
        expect(host.book.groups.single.name, '周末 追');
        expect(
          find.byKey(const ValueKey<String>('follow-group-input')),
          findsNothing,
        );
        expect(find.text('周末 追 0'), findsOneWidget);
        expect(find.text('已保存'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('follow-save-status')),
          findsOneWidget,
        );

        // Duplicate (trimmed/case) is rejected without saving.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-new-group')),
        );
        await tester.pump();
        await _enterField(tester, 'follow-group-input', ' 周末  追 ');
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-confirm')),
        );
        await tester.pump();
        expect(find.text('已有同名分组'), findsOneWidget);
        expect(host.saveCalls, hasLength(1));

        // Failure: optimistic group is rolled back and never shown as saved.
        host.saveResult = false;
        await _enterField(tester, 'follow-group-input', '待看');
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-confirm')),
        );
        await tester.pump();
        await tester.pump();
        expect(host.saveCalls, hasLength(2));
        expect(find.text('保存失败，已恢复原状态'), findsOneWidget);
        expect(find.text('保存失败，已恢复'), findsOneWidget);
        expect(find.text('已保存'), findsNothing);
        expect(find.text('待看 0'), findsNothing);
        expect(host.book.groups, hasLength(1));

        // Retry succeeds and persists.
        host.saveResult = true;
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-new-group')),
        );
        await tester.pump();
        await _enterField(tester, 'follow-group-input', '待看');
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-confirm')),
        );
        await tester.pump();
        await tester.pump();
        expect(host.book.groups.map((g) => g.name).toSet(), <String>{
          '周末 追',
          '待看',
        });
        expect(find.text('待看 0'), findsOneWidget);
        expect(find.text('已保存'), findsOneWidget);
        expect(find.text('保存失败，已恢复原状态'), findsNothing);
      },
    );

    testWidgets(
      'rename, delete group, fallback selection and restart persistence',
      (tester) async {
        final group = FollowBook.empty().createGroup(
          id: 'g1',
          name: '周末',
          at: 100,
        );
        final host = FollowHost(
          scope: 's',
          works: <FollowWork>[_twoEpisodeWork()],
          book: group.setWorkGroup('w1', 'g1', at: 110),
        );
        await pumpFollowCenter(tester, host);
        expect(find.text('周末 1'), findsOneWidget);

        // Select the group, rename it.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-category-group-g1')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-rename')),
        );
        await tester.pump();
        final editable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const ValueKey<String>('follow-group-input')),
            matching: find.byType(EditableText),
          ),
        );
        expect(editable.controller.text, '周末');
        await _enterField(tester, 'follow-group-input', '周末追');
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-confirm')),
        );
        await tester.pump();
        await tester.pump();
        expect(host.book.groupById('g1')?.name, '周末追');
        expect(find.text('周末追 1'), findsOneWidget);
        expect(find.text('周末 1'), findsNothing);

        // Rename to an existing name is rejected.
        final twoGroups = host.book.createGroup(id: 'g2', name: '待看', at: 200);
        host.book = twoGroups;
        host.notify();
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-rename')),
        );
        await tester.pump();
        await _enterField(tester, 'follow-group-input', '待看');
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-confirm')),
        );
        await tester.pump();
        expect(find.text('已有同名分组'), findsOneWidget);
        final savesBeforeCancel = host.saveCalls.length;
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-cancel')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-group-input')),
          findsNothing,
        );
        expect(host.saveCalls, hasLength(savesBeforeCancel));

        // Delete confirmation: cancel keeps the group.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-delete')),
        );
        await tester.pump();
        expect(find.text('确定删除分组「周末追」吗？'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-delete-cancel')),
        );
        await tester.pump();
        expect(host.book.groupById('g1'), isNotNull);

        // Confirm delete: group removed, works/progress kept, falls back to all.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-delete')),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-delete-confirm')),
        );
        await tester.pump();
        await tester.pump();
        expect(host.book.groupById('g1'), isNull);
        expect(host.book.groupIdFor('w1'), isNull);
        expect(host.book.updateEvents, isEmpty);
        expect(find.text('周末追 1'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsOneWidget,
        );
        expect(find.text('继续观看 第2集'), findsOneWidget);
        // Deletion is tombstoned; merging a stale snapshot does not resurrect it.
        final stale = FollowBook.empty()
            .createGroup(id: 'g1', name: '周末', at: 100)
            .setWorkGroup('w1', 'g1', at: 110);
        expect(host.book.merge(stale).groupById('g1'), isNull);
        expect(host.book.merge(stale).groupIdFor('w1'), isNull);

        // Restart: re-create from JSON round-trip with a fresh host.
        final persisted = FollowBook.fromJson(
          Map<String, dynamic>.from(
            jsonDecode(jsonEncode(host.book.toJson())) as Map,
          ),
        );
        final restarted = FollowHost(
          scope: 's',
          works: host.works,
          book: persisted,
        );
        await tester.pumpWidget(followTestApp(restarted));
        await tester.pump();
        expect(find.text('待看 0'), findsOneWidget);
        expect(find.text('周末追 1'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsOneWidget,
        );
      },
    );

    testWidgets('throwing save/mark callbacks roll back and never show saved', (
      tester,
    ) async {
      final host = FollowHost(
        scope: 's',
        works: <FollowWork>[_twoEpisodeWork()],
      );
      await pumpFollowCenter(tester, host);
      host.saveThrows = true;
      await tester.tap(find.byKey(const ValueKey<String>('follow-new-group')));
      await tester.pump();
      await _enterField(tester, 'follow-group-input', '抛错组');
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-group-confirm')),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('保存失败，已恢复原状态'), findsOneWidget);
      expect(find.text('已保存'), findsNothing);
      expect(find.text('抛错组 0'), findsNothing);
      expect(host.book.groups, isEmpty);
      host.saveThrows = false;

      host.markThrows = true;
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-episodes-w1')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-episode-toggle-w1_e1')),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('保存失败，已恢复原状态'), findsOneWidget);
      expect(find.text('已保存'), findsNothing);
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(
                  const ValueKey<String>('follow-episode-toggle-w1_e1'),
                ),
                matching: find.byType(Text),
              ),
            )
            .data,
        '已看',
      );
      host.markThrows = false;
    });

    testWidgets('double submit only calls onSave once while saving', (
      tester,
    ) async {
      final host = FollowHost(
        scope: 's',
        works: <FollowWork>[_twoEpisodeWork()],
      );
      final gate = Completer<bool>();
      host.saveGate = gate;
      await pumpFollowCenter(tester, host);
      await tester.tap(find.byKey(const ValueKey<String>('follow-new-group')));
      await tester.pump();
      await _enterField(tester, 'follow-group-input', '周末');
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-group-confirm')),
      );
      await tester.pump();
      expect(host.saveCalls, hasLength(1));
      expect(find.text('保存中…'), findsOneWidget);
      // Dialog is already closed; sending Enter again cannot submit twice.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(host.saveCalls, hasLength(1));
      gate.complete(true);
      await tester.pump();
      await tester.pump();
      expect(find.text('已保存'), findsOneWidget);
      expect(host.book.groups.single.name, '周末');
    });
  });

  group('multi-select move and rollback', () {
    testWidgets(
      'multi-select moves works to a status and to a group; failure rolls back',
      (tester) async {
        final book = FollowBook.empty()
            .createGroup(id: 'g1', name: '周末', at: 100)
            .createGroup(id: 'g2', name: '待看', at: 200)
            .setWorkGroup('w1', 'g1', at: 110);
        final host = FollowHost(
          scope: 's',
          works: <FollowWork>[
            _twoEpisodeWork(id: 'w1', title: '甲剧'),
            _twoEpisodeWork(id: 'w2', title: '乙剧'),
            _twoEpisodeWork(id: 'w3', title: '丙剧'),
          ],
          book: book,
        );
        await pumpFollowCenter(tester, host);
        expect(find.text('周末 1'), findsOneWidget);

        // Enter multi-select and select w1 + w2 by tapping cards.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-multiselect-toggle')),
        );
        await tester.pump();
        expect(find.text('已选 0 项'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey<String>('follow-card-w1')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey<String>('follow-card-w2')));
        await tester.pump();
        expect(find.text('已选 2 项'), findsOneWidget);

        // Move to status "completed".
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-batch-move')),
        );
        await tester.pump();
        expect(find.text('已选 2 部作品'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-move-status-completed')),
        );
        await tester.pump();
        await tester.pump();
        expect(host.saveCalls, hasLength(1));
        expect(host.book.explicitStatusFor('w1'), FollowStatus.completed);
        expect(host.book.explicitStatusFor('w2'), FollowStatus.completed);
        expect(host.book.groupIdFor('w1'), 'g1'); // group kept
        expect(find.text('已选 2 项'), findsNothing); // multi-select exits
        await tester.tap(
          find.byKey(
            const ValueKey<String>('follow-category-status-completed'),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-w2')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-w3')),
          findsNothing,
        );

        // Back to all; move w1 + w3 into g2 (w1 leaves g1, w3 joins g2).
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-category-all')),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-multiselect-toggle')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey<String>('follow-card-w1')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey<String>('follow-card-w3')));
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-batch-move')),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-move-group-g2')),
        );
        await tester.pump();
        await tester.pump();
        expect(host.book.groupIdFor('w1'), 'g2');
        expect(host.book.groupIdFor('w3'), 'g2');
        expect(find.text('待看 2'), findsOneWidget);
        expect(find.text('周末 0'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-category-group-g2')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-w3')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-w2')),
          findsNothing,
        );

        // Failure rollback: move w2 to dropped fails, state reverts, no "已保存".
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-category-all')),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-multiselect-toggle')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey<String>('follow-card-w2')));
        await tester.pump();
        host.saveResult = false;
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-batch-move')),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-move-status-dropped')),
        );
        await tester.pump();
        await tester.pump();
        expect(host.book.explicitStatusFor('w2'), FollowStatus.completed);
        expect(find.text('保存失败，已恢复原状态'), findsOneWidget);
        expect(find.text('已保存'), findsNothing);
        expect(find.text('已选 1 项'), findsOneWidget); // still selected for retry
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-batch-done')),
        );
        await tester.pump();
      },
    );

    testWidgets('single move sheet moves one work and supports new group', (
      tester,
    ) async {
      final host = FollowHost(
        scope: 's',
        works: <FollowWork>[_twoEpisodeWork(id: 'w1', title: '甲剧')],
      );
      await pumpFollowCenter(tester, host);
      await tester.tap(find.byKey(const ValueKey<String>('follow-move-w1')));
      await tester.pump();
      expect(find.text('移动到'), findsOneWidget);
      expect(find.text('甲剧'), findsWidgets);
      // Create a group from inside the move sheet; work is moved into it.
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-move-new-group')),
      );
      await tester.pump();
      await _enterField(tester, 'follow-group-input', '新分组');
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-group-confirm')),
      );
      await tester.pump();
      await tester.pump();
      expect(host.book.groups.single.name, '新分组');
      final groupId = host.book.groups.single.id;
      expect(host.book.groupIdFor('w1'), groupId);
      expect(find.text('新分组 1'), findsOneWidget);

      // Single move to status keeps group.
      await tester.tap(find.byKey(const ValueKey<String>('follow-move-w1')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-move-status-dropped')),
      );
      await tester.pump();
      await tester.pump();
      expect(host.book.explicitStatusFor('w1'), FollowStatus.dropped);
      expect(host.book.groupIdFor('w1'), groupId);
      // Removing from group keeps status.
      await tester.tap(find.byKey(const ValueKey<String>('follow-move-w1')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-move-group-none')),
      );
      await tester.pump();
      await tester.pump();
      expect(host.book.groupIdFor('w1'), isNull);
      expect(host.book.explicitStatusFor('w1'), FollowStatus.dropped);
      expect(find.text('新分组 0'), findsOneWidget);
    });
  });

  group('preferences', () {
    testWidgets('toggles save and roll back; failure never shows saved', (
      tester,
    ) async {
      final host = FollowHost(
        scope: 's',
        works: <FollowWork>[_twoEpisodeWork()],
      );
      await pumpFollowCenter(tester, host);
      await tester.tap(find.byKey(const ValueKey<String>('follow-prefs')));
      await tester.pump();
      expect(find.text('追剧偏好'), findsOneWidget);

      // Toggle auto mark watched off.
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-pref-automark')),
      );
      await tester.pump();
      await tester.pump();
      expect(host.saveCalls, hasLength(1));
      expect(host.book.autoMarkWatched, isFalse);
      expect(host.book.autoArchiveEnded, isFalse);
      expect(find.text('已保存'), findsOneWidget);

      // Toggle auto archive on.
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-pref-autoarchive')),
      );
      await tester.pump();
      await tester.pump();
      expect(host.book.autoArchiveEnded, isTrue);
      expect(host.book.autoMarkWatched, isFalse);

      // Failure rolls back and shows the error.
      host.saveResult = false;
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-pref-autoarchive')),
      );
      await tester.pump();
      await tester.pump();
      expect(host.book.autoArchiveEnded, isTrue);
      expect(find.text('保存失败，已恢复原状态'), findsOneWidget);
      expect(find.text('保存失败，已恢复'), findsOneWidget);
      expect(find.text('已保存'), findsNothing);

      // Duplicate taps while saving are ignored.
      host.saveResult = true;
      final gate = Completer<bool>();
      host.saveGate = gate;
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-pref-automark')),
      );
      await tester.pump();
      final callsWhileSaving = host.saveCalls.length;
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-pref-automark')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-pref-autoarchive')),
      );
      await tester.pump();
      expect(host.saveCalls, hasLength(callsWhileSaving));
      expect(find.text('保存中…'), findsWidgets);
      gate.complete(true);
      await tester.pump();
      await tester.pump();
      expect(host.book.autoMarkWatched, isTrue);
      expect(host.book.autoArchiveEnded, isTrue);
      expect(find.text('已保存'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('follow-prefs-close')),
      );
      await tester.pump();
      expect(find.text('追剧偏好'), findsNothing);
    });

    testWidgets('ended + all watched archives only when preference allows', (
      tester,
    ) async {
      final host = FollowHost(
        scope: 's',
        works: <FollowWork>[sampleSixteen(watched: true, ended: true)],
      );
      await pumpFollowCenter(tester, host);
      expect(_inCard('w1', find.text('正在追')), findsOneWidget);
      expect(_inCard('w1', find.text('已完结')), findsWidgets);
      expect(_inCard('w1', find.text('已追平')), findsNothing);
      expect(_inCard('w1', find.text('自动归档')), findsNothing);
      expect(find.text('正在追 1'), findsOneWidget);
      expect(find.text('已看完 0'), findsOneWidget);

      // Toggle archive preference on: moves to completed with badge.
      await tester.tap(find.byKey(const ValueKey<String>('follow-prefs')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-pref-autoarchive')),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-prefs-close')),
      );
      await tester.pump();
      expect(_inCard('w1', find.text('已看完')), findsOneWidget);
      expect(_inCard('w1', find.text('自动归档')), findsOneWidget);
      expect(find.text('已看完 1'), findsOneWidget);
      expect(find.text('正在追 0'), findsOneWidget);

      // Toggle off: returns to watching.
      await tester.tap(find.byKey(const ValueKey<String>('follow-prefs')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-pref-autoarchive')),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-prefs-close')),
      );
      await tester.pump();
      expect(_inCard('w1', find.text('正在追')), findsOneWidget);
      expect(_inCard('w1', find.text('自动归档')), findsNothing);
      expect(find.text('正在追 1'), findsOneWidget);
    });
  });

  group('scope change and late results', () {
    testWidgets(
      'open dialog and pending refresh are discarded on scope change',
      (tester) async {
        final host = FollowHost(
          scope: 'A',
          works: <FollowWork>[_twoEpisodeWork()],
        );
        final refreshGate = Completer<void>();
        host.refreshGate = refreshGate;
        await pumpFollowCenter(tester, host);

        // Start a refresh that will complete late.
        await tester.tap(find.byKey(const ValueKey<String>('follow-refresh')));
        await tester.pump();
        expect(host.refreshCalls, 1);
        expect(find.text('刷新中…'), findsOneWidget);

        // Open a group dialog and type into it while refresh is pending.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-new-group')),
        );
        await tester.pump();
        await _enterField(tester, 'follow-group-input', '未提交');
        expect(
          find.byKey(const ValueKey<String>('follow-group-input')),
          findsOneWidget,
        );

        // Change scope: dialog closed, input gone, refresh state reset.
        host.scope = 'B';
        host.works = <FollowWork>[
          followWork(
            id: 'b1',
            title: 'B剧',
            episodes: <FollowEpisode>[ep(id: 'be1', order: 1)],
          ),
        ];
        host.book = FollowBook.empty();
        host.notify();
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-group-input')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-b1')),
          findsOneWidget,
        );

        // Late refresh completion from scope A must not touch scope B.
        refreshGate.complete();
        await tester.pump();
        await tester.pump();
        expect(find.text('刷新中…'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('follow-notice')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-b1')),
          findsOneWidget,
        );
        expect(find.text('已保存'), findsNothing);
      },
    );

    testWidgets(
      'late save and late mark results are ignored after scope change',
      (tester) async {
        final host = FollowHost(
          scope: 'A',
          works: <FollowWork>[_twoEpisodeWork()],
        );
        final saveGate = Completer<bool>();
        final markGate = Completer<bool>();
        host.saveGate = saveGate;
        host.persistBookOnSave = false;
        await pumpFollowCenter(tester, host);

        // Start a save in scope A.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-new-group')),
        );
        await tester.pump();
        await _enterField(tester, 'follow-group-input', 'A组');
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-confirm')),
        );
        await tester.pump();
        expect(host.saveCalls, hasLength(1));

        // Switch to scope B while save is pending.
        host.scope = 'B';
        host.works = <FollowWork>[
          followWork(
            id: 'b1',
            title: 'B剧',
            episodes: <FollowEpisode>[ep(id: 'be1', order: 1)],
          ),
        ];
        host.book = FollowBook.empty();
        host.saveGate = null;
        host.notify();
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-card-b1')),
          findsOneWidget,
        );

        // Late save resolves true: scope B must not show saved or A's group.
        saveGate.complete(true);
        await tester.pump();
        await tester.pump();
        expect(find.text('已保存'), findsNothing);
        expect(find.text('A组 0'), findsNothing);
        expect(find.text('全部 1'), findsOneWidget);

        // Now start a mark in scope B and switch to scope C before it resolves.
        host.markGate = markGate;
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-episodes-b1')),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-episode-toggle-be1')),
        );
        await tester.pump();
        expect(host.markCalls, hasLength(1));
        expect(host.markCalls.single.changes, <String, bool?>{'be1': true});

        host.scope = 'C';
        host.works = <FollowWork>[
          followWork(
            id: 'c1',
            title: 'C剧',
            episodes: <FollowEpisode>[ep(id: 'ce1', order: 1)],
          ),
        ];
        host.book = FollowBook.empty();
        host.markGate = null;
        host.notify();
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-card-c1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-b1')),
          findsNothing,
        );

        markGate.complete(true);
        await tester.pump();
        await tester.pump();
        expect(find.text('已保存'), findsNothing);
        expect(find.byKey(const ValueKey<String>('follow-undo')), findsNothing);
        expect(find.text('继续观看 第1集'), findsOneWidget);
      },
    );
  });
}
