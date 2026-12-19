/// Visual evidence captures for wide / narrow / TV / light / dark states.
///
/// Screenshots are only written when `MISA_04B_SHOT_DIR` is set; without it
/// the tests still render and assert the states (zero disk writes).
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';

import 'follow_harness.dart';

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

FollowHost _richHost({
  Brightness brightness = Brightness.dark,
  bool tv = false,
}) {
  final now = DateTime(2026, 12, 18, 10, 0);
  final book = FollowBook.empty()
      .withPreferences(autoArchiveEnded: true, at: 100)
      .createGroup(id: 'g1', name: '周末', at: 110)
      .createGroup(id: 'g2', name: '待补', at: 120)
      .setWorkGroup('w1', 'g1', at: 130)
      .setWorkStatus('w3', FollowStatus.completed, at: 140)
      .updateBaseline('w1', <String>{
        for (var i = 1; i <= 16; i++) 'e$i',
      }, at: 150)
      .recordUpdateEvents(<FollowUpdateEvent>[
        FollowUpdateEvent(
          workId: 'w1',
          episodeId: 'e17',
          detectedAt: DateTime(2026, 12, 17, 9).millisecondsSinceEpoch,
          scheduledAt: DateTime(2026, 12, 18, 20).millisecondsSinceEpoch,
        ),
      ]);
  final works = <FollowWork>[
    followWork(
      id: 'w1',
      title: '长风渡口',
      subtitle: '第一季 · 古装',
      ended: false,
      episodes: <FollowEpisode>[
        ...numberedEpisodes(1, 16, watched: true),
        ep(id: 'e17', order: 17, scheduledAt: DateTime(2026, 12, 18, 20)),
      ],
    ),
    followWork(
      id: 'w2',
      title: '夜航船',
      subtitle: '悬疑 · 12 集',
      ended: false,
      episodes: <FollowEpisode>[
        ep(id: 'n1', order: 1, label: '第1集', watched: true),
        ep(
          id: 'n2',
          order: 2,
          label: '第2集',
          positionMs: 1080000,
          durationMs: 2700000,
          lastPlayedAt: DateTime(2026, 12, 17, 22),
        ),
        ep(
          id: 'n3',
          order: 3,
          label: '第3集',
          available: false,
          estimated: true,
          scheduledAt: DateTime(2026, 12, 18, 21, 30),
        ),
        ...numberedEpisodes(4, 12, prefix: 'n', labelPrefix: '第'),
      ],
    ),
    followWork(
      id: 'w3',
      title: '山海小馆',
      subtitle: '美食 · 已完结',
      ended: true,
      episodes: numberedEpisodes(1, 12, prefix: 'm', watched: true),
    ),
    followWork(
      id: 'w4',
      title: '星际信使',
      subtitle: '科幻 · 信息待确认',
      ended: null,
      episodes: <FollowEpisode>[
        ep(id: 's1', order: 1, trusted: false, label: '第1集'),
        ep(id: 's2', order: 2, trusted: false, label: '第2集'),
      ],
    ),
    followWork(
      id: 'w5',
      title: '冬日列车',
      subtitle: '剧情 · 即将上线',
      ended: null,
      episodes: <FollowEpisode>[
        ep(
          id: 'w5e1',
          order: 1,
          available: false,
          scheduledAt: DateTime(2026, 12, 19, 20),
        ),
      ],
    ),
  ];
  return FollowHost(
    scope: 'member-demo|sub-demo',
    works: works,
    book: book,
    now: now,
    tv: tv,
    brightness: brightness,
  );
}

void main() {
  setUpAll(loadFollowTestFonts);

  testWidgets('wide list light and dark captures', (tester) async {
    for (final brightness in <Brightness>[Brightness.light, Brightness.dark]) {
      final host = _richHost(brightness: brightness);
      await pumpFollowCenter(tester, host, size: const Size(1280, 900));
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('follow-card-w1')),
        findsOneWidget,
      );
      await captureFollowScreenshot(
        tester,
        brightness == Brightness.dark ? 'wide_list_dark' : 'wide_list_light',
      );
    }
  });

  testWidgets('wide calendar light and dark captures', (tester) async {
    for (final brightness in <Brightness>[Brightness.light, Brightness.dark]) {
      final host = _richHost(brightness: brightness);
      await pumpFollowCenter(tester, host, size: const Size(1280, 900));
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-tab-calendar')),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      await captureFollowScreenshot(
        tester,
        brightness == Brightness.dark
            ? 'wide_calendar_dark'
            : 'wide_calendar_light',
      );
    }
  });

  testWidgets(
    'episode drawer, move sheet, preferences and group dialog captures',
    (tester) async {
      final host = _richHost(brightness: Brightness.dark);
      await pumpFollowCenter(tester, host, size: const Size(1280, 900));

      // Episode drawer (right side on wide).
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-episodes-w1')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('follow-panel')),
        findsOneWidget,
      );
      await captureFollowScreenshot(tester, 'wide_episodes_panel_dark');
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-episodes-close')),
      );

      // Move sheet.
      await _tap(tester, find.byKey(const ValueKey<String>('follow-move-w2')));
      await tester.pump();
      await captureFollowScreenshot(tester, 'wide_move_panel_dark');
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-move-close')),
      );

      // Preferences panel.
      await _tap(tester, find.byKey(const ValueKey<String>('follow-prefs')));
      await tester.pump();
      await captureFollowScreenshot(tester, 'wide_prefs_panel_dark');
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-prefs-close')),
      );

      // Group dialog with validation error.
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-new-group')),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-group-confirm')),
      );
      await tester.pump();
      expect(find.text('分组名称不能为空'), findsOneWidget);
      await captureFollowScreenshot(tester, 'wide_group_dialog_error_dark');
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-group-cancel')),
      );

      // Save failure banner (light theme).
      host.brightness = Brightness.light;
      host.saveResult = false;
      await tester.pumpWidget(followTestApp(host));
      await tester.pump();
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-new-group')),
      );
      await tester.pump();
      final input = find.descendant(
        of: find.byKey(const ValueKey<String>('follow-group-input')),
        matching: find.byType(EditableText),
      );
      await tester.enterText(input, '失败分组');
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-group-confirm')),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('保存失败，已恢复原状态'), findsOneWidget);
      await captureFollowScreenshot(tester, 'wide_save_failure_light');
    },
  );

  testWidgets('undo banner capture after marking an episode', (tester) async {
    final host = _richHost(brightness: Brightness.dark);
    await pumpFollowCenter(tester, host, size: const Size(1280, 900));
    await _tap(
      tester,
      find.byKey(const ValueKey<String>('follow-episodes-w1')),
    );
    await tester.pump();
    await _tap(
      tester,
      find.byKey(const ValueKey<String>('follow-episode-toggle-e17')),
    );
    await tester.pump();
    await _tap(
      tester,
      find.byKey(const ValueKey<String>('follow-episodes-close')),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('follow-undo')), findsOneWidget);
    await captureFollowScreenshot(tester, 'wide_undo_banner_dark');
  });

  testWidgets('narrow episode sheet and move sheet captures', (tester) async {
    final host = _richHost(brightness: Brightness.dark);
    await pumpFollowCenter(tester, host, size: const Size(360, 740));
    await _tap(
      tester,
      find.byKey(const ValueKey<String>('follow-episodes-w1')),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    await captureFollowScreenshot(tester, 'narrow_episodes_panel_dark');
    await _tap(
      tester,
      find.byKey(const ValueKey<String>('follow-episodes-close')),
    );

    host.brightness = Brightness.light;
    await tester.pumpWidget(followTestApp(host));
    await tester.pump();
    await _tap(tester, find.byKey(const ValueKey<String>('follow-move-w2')));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await captureFollowScreenshot(tester, 'narrow_move_panel_light');
  });

  testWidgets('TV light list and dark episode drawer captures', (tester) async {
    final host = _richHost(brightness: Brightness.dark, tv: true);
    await pumpFollowCenter(tester, host, size: const Size(1920, 1080));
    expect(tester.takeException(), isNull);
    await captureFollowScreenshot(tester, 'tv_list_dark');

    host.brightness = Brightness.light;
    host.tv = true;
    await tester.pumpWidget(followTestApp(host));
    await tester.pump();
    await captureFollowScreenshot(tester, 'tv_list_light');
  });
}
