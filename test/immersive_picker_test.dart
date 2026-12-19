import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/immersive/immersive_picker.dart';

/// 遥控器友好的选择器：焦点落在当前项、方向键移动、回车选中、返回关闭。
void main() {
  const options = <({String label, String value})>[
    (label: '源 A', value: 'a'),
    (label: '源 B', value: 'b'),
    (label: '源 C', value: 'c'),
  ];

  Future<void> pumpHost(
    WidgetTester tester,
    void Function(String? value) onResult,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  final value = await showImmersivePicker<String>(
                    context,
                    title: '切换源',
                    options: options,
                    selected: 'b',
                  );
                  onResult(value);
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('打开后焦点落在当前项，回车选中下移后的项', (tester) async {
    String? result = '未选择';
    var called = false;
    await pumpHost(tester, (value) {
      result = value;
      called = true;
    });

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('切换源'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(called, isTrue);
    expect(result, 'c');
    expect(find.text('切换源'), findsNothing);
  });

  testWidgets('返回键关闭选择器且不返回选中值', (tester) async {
    String? result = '未选择';
    var called = false;
    await pumpHost(tester, (value) {
      result = value;
      called = true;
    });

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.text('切换源'), findsNothing);
    expect(called, isTrue);
    expect(result, isNull);
  });

  testWidgets('直接回车返回当前项', (tester) async {
    String? result;
    var called = false;
    await pumpHost(tester, (value) {
      result = value;
      called = true;
    });

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(called, isTrue);
    expect(result, 'b');
  });
}
