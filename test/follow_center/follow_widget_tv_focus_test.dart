/// Keyboard, remote, focus, back handling and IME composition tests.
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';

import 'follow_harness.dart';

bool _focusIsInside(String key) {
  final primary = FocusManager.instance.primaryFocus;
  if (primary == null || primary.context == null) return false;
  var found = false;
  primary.context!.visitAncestorElements((element) {
    if (element.widget.key == ValueKey<String>(key)) {
      found = true;
      return false;
    }
    return true;
  });
  return found;
}

String? _focusedKey() {
  final primary = FocusManager.instance.primaryFocus;
  if (primary == null || primary.context == null) return null;
  String? found;
  primary.context!.visitAncestorElements((element) {
    final key = element.widget.key;
    if (key is ValueKey<String>) {
      found = key.value;
      return false;
    }
    return true;
  });
  return found;
}

FollowWork _work({String id = 'w1', String title = '剧一', bool? ended = false}) {
  return followWork(
    id: id,
    title: title,
    ended: ended,
    episodes: <FollowEpisode>[
      ep(id: '${id}_e1', order: 1, watched: true),
      ep(id: '${id}_e2', order: 2),
    ],
  );
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

void main() {
  setUpAll(loadFollowTestFonts);

  group('keyboard and focus', () {
    testWidgets('initial focus, Space activation and Tab traversal', (
      tester,
    ) async {
      final host = FollowHost(
        scope: 's',
        works: <FollowWork>[
          _work(),
          _work(id: 'w2', title: '剧二'),
        ],
      );
      await pumpFollowCenter(tester, host);
      await tester.pump();
      expect(_focusIsInside('follow-continue-w1'), isTrue);

      // Space activates the focused continue button.
      await _press(tester, LogicalKeyboardKey.space);
      await tester.pump();
      expect(host.openCalls, hasLength(1));
      expect(host.openCalls.single.episodeId, 'w1_e2');

      // Tab moves to the next focusable control in the card (剧集).
      await _press(tester, LogicalKeyboardKey.tab);
      expect(_focusIsInside('follow-episodes-w1'), isTrue);
      // Enter opens the episode panel.
      await _press(tester, LogicalKeyboardKey.enter);
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('follow-episodes-close')),
        findsOneWidget,
      );
      expect(_focusIsInside('follow-episodes-close'), isTrue);
    });

    testWidgets(
      'arrow keys move focus; Escape closes panel and restores opener focus',
      (tester) async {
        final host = FollowHost(scope: 's', works: <FollowWork>[_work()]);
        await pumpFollowCenter(tester, host);
        await tester.pump();
        expect(_focusIsInside('follow-continue-w1'), isTrue);

        // Move focus right to the next button in the card.
        await _press(tester, LogicalKeyboardKey.arrowRight);
        final afterRight = _focusedKey();
        expect(afterRight, isNotNull);
        expect(afterRight, isNot('follow-continue-w1'));

        // Find our way back to the continue button with arrow-left.
        await _press(tester, LogicalKeyboardKey.arrowLeft);
        expect(_focusIsInside('follow-continue-w1'), isTrue);

        // Tab to the episode button and open the panel with Enter.
        await _press(tester, LogicalKeyboardKey.tab);
        expect(_focusIsInside('follow-episodes-w1'), isTrue);
        await _press(tester, LogicalKeyboardKey.enter);
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-episodes-close')),
          findsOneWidget,
        );

        // Focus stays trapped inside the panel while tabbing.
        for (var i = 0; i < 6; i++) {
          await _press(tester, LogicalKeyboardKey.tab);
          expect(_focusIsInside('follow-refresh'), isFalse);
          expect(_focusIsInside('follow-panel'), isTrue);
        }

        // Escape closes the panel and restores focus to the opener.
        await _press(tester, LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-episodes-close')),
          findsNothing,
        );
        expect(_focusIsInside('follow-episodes-w1'), isTrue);
      },
    );

    testWidgets(
      'Escape clears search, exits multi-select and cancels dialogs',
      (tester) async {
        final host = FollowHost(
          scope: 's',
          works: <FollowWork>[
            _work(),
            _work(id: 'w2', title: '剧二'),
          ],
        );
        await pumpFollowCenter(tester, host);

        // Search + Escape.
        final field = find.descendant(
          of: find.byKey(const ValueKey<String>('follow-search-field')),
          matching: find.byType(EditableText),
        );
        await tester.tap(field);
        await tester.pump();
        await tester.enterText(field, '剧二');
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsNothing,
        );
        await _press(tester, LogicalKeyboardKey.escape);
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsOneWidget,
        );
        expect(tester.widget<EditableText>(field).controller.text, isEmpty);

        // Multi-select + Escape exits selection mode.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-multiselect-toggle')),
        );
        await tester.pump();
        expect(find.text('已选 0 项'), findsOneWidget);
        await _press(tester, LogicalKeyboardKey.escape);
        await tester.pump();
        expect(find.text('已选 0 项'), findsNothing);

        // Group dialog: Escape cancels without saving, focus returns to opener.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-new-group')),
        );
        await tester.pump();
        final input = find.descendant(
          of: find.byKey(const ValueKey<String>('follow-group-input')),
          matching: find.byType(EditableText),
        );
        await tester.enterText(input, '未保存');
        await tester.pump();
        await _press(tester, LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-group-input')),
          findsNothing,
        );
        expect(host.saveCalls, isEmpty);
        expect(FocusManager.instance.primaryFocus, isNotNull);

        // Delete confirmation: Escape cancels.
        final book = FollowBook.empty().createGroup(
          id: 'g1',
          name: '组',
          at: 100,
        );
        host.book = book;
        host.notify();
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-category-group-g1')),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-group-delete')),
        );
        await tester.pump();
        await _press(tester, LogicalKeyboardKey.escape);
        await tester.pump();
        expect(host.book.groupById('g1'), isNotNull);
        expect(host.saveCalls, isEmpty);
      },
    );

    testWidgets('system back closes panel via PopScope', (tester) async {
      final host = FollowHost(scope: 's', works: <FollowWork>[_work()]);
      await pumpFollowCenter(tester, host);
      await tester.tap(
        find.byKey(const ValueKey<String>('follow-episodes-w1')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('follow-episodes-close')),
        findsOneWidget,
      );
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('follow-episodes-close')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('follow-card-w1')),
        findsOneWidget,
      );
    });
  });

  group('TV mode remote', () {
    testWidgets(
      'remote select opens focused continue; remote back closes panel and restores focus',
      (tester) async {
        final host = FollowHost(
          scope: 's',
          brightness: Brightness.dark,
          works: <FollowWork>[
            _work(),
            _work(id: 'w2', title: '剧二'),
          ],
          tv: true,
        );
        await pumpFollowCenter(tester, host, size: const Size(1920, 1080));
        await tester.pump();
        expect(_focusIsInside('follow-continue-w1'), isTrue);
        await captureFollowScreenshot(tester, 'tv_focus_list_dark');

        // Remote OK/select key.
        await _press(tester, LogicalKeyboardKey.select);
        await tester.pump();
        expect(host.openCalls, hasLength(1));
        expect(host.openCalls.single.episodeId, 'w1_e2');

        // Tab to episodes button, open panel, capture TV panel evidence.
        await _press(tester, LogicalKeyboardKey.tab);
        expect(_focusIsInside('follow-episodes-w1'), isTrue);
        await _press(tester, LogicalKeyboardKey.gameButtonA);
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-episodes-close')),
          findsOneWidget,
        );
        expect(_focusIsInside('follow-episodes-close'), isTrue);
        await captureFollowScreenshot(tester, 'tv_episode_panel_dark');

        // Remote back key closes panel and returns focus to opener.
        await _press(tester, LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-episodes-close')),
          findsNothing,
        );
        expect(_focusIsInside('follow-episodes-w1'), isTrue);

        // Arrow keys keep focus within the widget.
        await _press(tester, LogicalKeyboardKey.arrowDown);
        final focused = _focusedKey();
        expect(focused, isNotNull);
      },
    );

    testWidgets(
      'TV category switching via keyboard and larger layout has no overflow',
      (tester) async {
        final host = FollowHost(
          scope: 's',
          works: <FollowWork>[
            _work(),
            followWork(
              id: 'w2',
              title: '剧二',
              ended: null,
              episodes: <FollowEpisode>[ep(id: 'w2_e1', order: 1)],
            ),
          ],
          tv: true,
        );
        await pumpFollowCenter(tester, host, size: const Size(1920, 1080));
        expect(tester.takeException(), isNull);
        // Tab through the focus order until the "想看" chip is focused, then
        // activate it with the remote OK / Enter key.
        var reached = false;
        for (var i = 0; i < 30; i++) {
          if (_focusIsInside('follow-category-status-want')) {
            reached = true;
            break;
          }
          await _press(tester, LogicalKeyboardKey.tab);
        }
        expect(reached, isTrue);
        await _press(tester, LogicalKeyboardKey.enter);
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-card-w1')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('follow-card-w2')),
          findsOneWidget,
        );
      },
    );
  });

  group('IME composition in group editor', () {
    testWidgets(
      'Enter during composition does not submit; committing then Enter saves',
      (tester) async {
        final host = FollowHost(scope: 's', works: <FollowWork>[_work()]);
        await pumpFollowCenter(tester, host);
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-new-group')),
        );
        await tester.pump();
        final input = find.descendant(
          of: find.byKey(const ValueKey<String>('follow-group-input')),
          matching: find.byType(EditableText),
        );
        final editable = tester.widget<EditableText>(input);
        await tester.tap(input);
        await tester.pump();
        expect(editable.focusNode.hasFocus, isTrue);

        // Start an IME composition ("zhou" -> 周末) with a composing range.
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'zhou',
            selection: TextSelection.collapsed(offset: 4),
            composing: TextRange(start: 0, end: 4),
          ),
        );
        await tester.pump();
        expect(editable.controller.value.composing.isValid, isTrue);

        // Hardware Enter while composing must not submit.
        await _press(tester, LogicalKeyboardKey.enter);
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-group-input')),
          findsOneWidget,
        );
        expect(host.saveCalls, isEmpty);
        expect(
          find.byKey(const ValueKey<String>('follow-group-error')),
          findsNothing,
        );

        // Keys typed during composition only edit the text.
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'zhoum',
            selection: TextSelection.collapsed(offset: 5),
            composing: TextRange(start: 0, end: 5),
          ),
        );
        await tester.pump();
        expect(host.saveCalls, isEmpty);
        expect(editable.controller.text, 'zhoum');

        // Commit the composition to Chinese text.
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: '周末',
            selection: TextSelection.collapsed(offset: 2),
          ),
        );
        await tester.pump();
        expect(editable.controller.value.composing.isValid, isFalse);
        // Hardware Enter after the composition is committed submits the dialog.
        await _press(tester, LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump();
        expect(host.saveCalls, hasLength(1));
        expect(host.book.groups.single.name, '周末');
        expect(
          find.byKey(const ValueKey<String>('follow-group-input')),
          findsNothing,
        );
        expect(find.text('周末 0'), findsOneWidget);
      },
    );
  });
}
