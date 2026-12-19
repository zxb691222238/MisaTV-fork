import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/pages/player/chrome_visibility.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('Windows 反复显隐保留控件语义节点，隐藏时不接收点击', (tester) async {
    var taps = 0;
    Future<void> show(bool visible) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerChromeVisibility(
              visible: visible,
              child: TextButton(
                onPressed: () => taps++,
                child: const Text('播放'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(true);
    final button = find.byType(TextButton);
    final id = tester.getSemantics(button).id;
    for (var i = 0; i < 3; i++) {
      await show(false);
      final container = find
          .descendant(
            of: find.byType(PlayerChromeVisibility),
            matching: find.byType(Semantics),
          )
          .first;
      expect(tester.getSemantics(container).flagsCollection.isHidden, isTrue);
      await tester.tap(button, warnIfMissed: false);
      await show(true);
      expect(tester.getSemantics(button).id, id);
    }
    expect(taps, 0);
    await tester.tap(button);
    expect(taps, 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
