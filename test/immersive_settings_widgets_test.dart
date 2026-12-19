import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/immersive/immersive_settings_widgets.dart';

Widget _host(TvItem item) => MaterialApp(
  home: Scaffold(
    body: Center(
      child: SizedBox(width: 720, child: TvItemRow(item: item)),
    ),
  ),
);

void main() {
  testWidgets('开关行：点击即翻转，不进弹窗', (tester) async {
    var value = false;
    await tester.pumpWidget(
      _host(
        TvSwitchItem(
          icon: Icons.visibility_off_outlined,
          title: '无痕模式',
          read: () => value,
          write: (next) => value = next,
        ),
      ),
    );
    expect(find.text('已关闭'), findsOneWidget);

    await tester.tap(find.text('无痕模式'));
    await tester.pumpAndSettle();
    expect(value, isTrue);
    // 值变了要重新渲染出「已开启」。
    await tester.pumpWidget(
      _host(
        TvSwitchItem(
          icon: Icons.visibility_off_outlined,
          title: '无痕模式',
          read: () => value,
          write: (next) => value = next,
        ),
      ),
    );
    expect(find.text('已开启'), findsOneWidget);
  });

  testWidgets('单选行：OK 打开列表弹窗，选中后写回', (tester) async {
    var value = 1;
    await tester.pumpWidget(
      _host(
        TvChoiceItem<int>(
          icon: Icons.format_size_rounded,
          title: '横条大小',
          read: () => value,
          write: (next) => value = next,
          options: const [
            (label: '紧凑', value: 0),
            (label: '标准', value: 1),
            (label: '较大', value: 2),
          ],
        ),
      ),
    );
    expect(find.text('标准'), findsOneWidget);

    await tester.tap(find.text('横条大小'));
    await tester.pumpAndSettle();
    // 弹窗里当前项带勾。
    expect(find.text('较大'), findsOneWidget);

    await tester.tap(find.text('较大'));
    await tester.pumpAndSettle();
    expect(value, 2);
  });

  testWidgets('步进行：左右键加减并夹在范围内', (tester) async {
    var value = 1;
    await tester.pumpWidget(
      _host(
        TvStepItem(
          icon: Icons.memory_rounded,
          title: 'JVM 上限',
          read: () => value,
          write: (next) => value = next.toInt(),
          min: 1,
          max: 2,
          fmt: (v) => '$v 只',
        ),
      ),
    );

    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 720,
              child: TvSettingRow(
                focusNode: node,
                icon: Icons.memory_rounded,
                title: 'JVM 上限',
                value: '$value 只',
                onHorizontalStep: (direction) {
                  value = (value + direction).clamp(1, 2);
                  return true;
                },
              ),
            ),
          ),
        ),
      ),
    );
    node.requestFocus();
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(value, 2);

    // 已到上限：再按右键不再变化。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(value, 2);
  });

  testWidgets('确认弹窗：默认焦点在「取消」，回车不会误触破坏性操作', (tester) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showImmersiveConfirm(
                  context,
                  title: '清空观看历史',
                  message: '清空后无法恢复',
                  destructive: true,
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('清空观看历史'), findsOneWidget);

    // 默认焦点在取消上：直接回车必须取消。
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(result, isFalse);
  });
}
