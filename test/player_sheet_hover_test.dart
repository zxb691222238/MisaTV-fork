import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/app_variant.dart';
import 'package:kniephos/ui/immersive/immersive_tokens.dart';
import 'package:kniephos/ui/pages/player/player_sheet.dart';

/// 播放器面板条目的鼠标悬停焦点。
///
/// 桌面端没有遥控器：鼠标指到哪一行，焦点环就得跟到哪一行。InkWell 不会因为
/// 悬停而聚焦，所以 PlayerSheetTile 自己包了 MouseRegion 在移入时 requestFocus。
Widget _host({
  FocusNode? first,
  FocusNode? second,
  bool firstEnabled = true,
  bool withSwitch = false,
  ValueChanged<bool>? onSwitch,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          PlayerSheetTile(
            focusNode: first,
            leading: const Icon(Icons.aspect_ratio_rounded),
            title: '画面比例',
            subtitle: '适应',
            enabled: firstEnabled,
            onTap: () {},
          ),
          PlayerSheetTile(
            focusNode: second,
            leading: const Icon(Icons.audiotrack_rounded),
            title: '音轨',
            onTap: () {},
          ),
          if (withSwitch)
            PlayerSheetSwitchTile(
              value: false,
              onChanged: onSwitch ?? (_) {},
              secondary: const Icon(Icons.visibility_off_outlined),
              title: const Text('无痕播放'),
              subtitle: const Text('本次播放不写入观看历史'),
            ),
        ],
      ),
    ),
  );
}

/// 同一个鼠标手势在多个条目间移动。
///
/// 必须复用同一个指针：每次 `addPointer` 都算新指针，上一个还没移除时
/// MouseTracker 会断言失败。
Future<TestGesture> _mouseIn(WidgetTester tester, Finder target) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: tester.getCenter(target));
  await tester.pumpAndSettle();
  return gesture;
}

Future<void> _mouseTo(
  WidgetTester tester,
  TestGesture gesture,
  Finder target,
) async {
  await gesture.moveTo(tester.getCenter(target));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('鼠标移入条目即接管焦点', (tester) async {
    final first = FocusNode();
    final second = FocusNode();
    addTearDown(first.dispose);
    addTearDown(second.dispose);

    await tester.pumpWidget(_host(first: first, second: second));
    expect(first.hasFocus, isFalse);

    final mouse = await _mouseIn(tester, find.text('音轨'));
    expect(second.hasFocus, isTrue);
    expect(first.hasFocus, isFalse);

    // 移到另一行：焦点跟着走。
    await _mouseTo(tester, mouse, find.text('画面比例'));
    expect(first.hasFocus, isTrue);
    expect(second.hasFocus, isFalse);
  });

  testWidgets('禁用的条目不抢焦点', (tester) async {
    final first = FocusNode();
    final second = FocusNode();
    addTearDown(first.dispose);
    addTearDown(second.dispose);

    await tester.pumpWidget(
      _host(first: first, second: second, firstEnabled: false),
    );

    await _mouseIn(tester, find.text('画面比例'));
    expect(first.hasFocus, isFalse);
  });

  testWidgets('键盘仍可遍历（焦点环不被鼠标逻辑破坏）', (tester) async {
    final first = FocusNode();
    final second = FocusNode();
    addTearDown(first.dispose);
    addTearDown(second.dispose);

    await tester.pumpWidget(_host(first: first, second: second));
    await _mouseIn(tester, find.text('画面比例'));
    expect(first.hasFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(second.hasFocus, isTrue);
  });

  testWidgets('鼠标移到无痕播放开关上，焦点跟过去', (tester) async {
    final first = FocusNode();
    final second = FocusNode();
    addTearDown(first.dispose);
    addTearDown(second.dispose);

    await tester.pumpWidget(
      _host(first: first, second: second, withSwitch: true),
    );
    final mouse = await _mouseIn(tester, find.text('画面比例'));
    expect(first.hasFocus, isTrue);

    await _mouseTo(tester, mouse, find.text('无痕播放'));
    expect(first.hasFocus, isFalse);
    expect(second.hasFocus, isFalse);
    // 开关行自己持有焦点节点：此刻它是面板里唯一拿到主焦点的控件。
    // （hasFocus 在祖先链上全为 true，只能用 hasPrimaryFocus 判断。）
    final focused = tester
        .widgetList<Focus>(find.byType(Focus))
        .where((f) => f.focusNode?.hasPrimaryFocus ?? false);
    expect(focused.length, 1);
  });

  testWidgets('悬停后点开关仍能正常切换', (tester) async {
    final first = FocusNode();
    final second = FocusNode();
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    var toggled = false;

    await tester.pumpWidget(
      _host(
        first: first,
        second: second,
        withSwitch: true,
        onSwitch: (_) => toggled = true,
      ),
    );

    await _mouseIn(tester, find.text('无痕播放'));
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(toggled, isTrue);
  });

  testWidgets('普通模式聚焦不画焦点环；TV 定义聚焦画环、失焦后消失', (tester) async {
    final first = FocusNode();
    addTearDown(first.dispose);

    // 没有 AppScope（或普通模式）= 非遥控器语义：焦点照常接管，但不画绿框；
    // TV 定义会强制遥控器焦点语义（kMisaTv），聚焦必须显示焦点环。
    await tester.pumpWidget(_host(first: first));
    await _mouseIn(tester, find.text('画面比例'));
    expect(first.hasFocus, isTrue);

    final container = tester.widget<AnimatedContainer>(
      find.byType(AnimatedContainer).first,
    );
    final decoration = container.decoration! as BoxDecoration;
    if (!kMisaTv) {
      expect(decoration.border!.top.color, Colors.transparent);
      expect(decoration.boxShadow, isNull);
      return;
    }

    final accent = Theme.of(tester.element(find.text('画面比例')))
        .colorScheme
        .primary;
    expect(decoration.border!.top.color, ImmersiveTokens.focusRing(accent));
    expect(decoration.boxShadow, isNotNull);

    first.unfocus();
    await tester.pumpAndSettle();
    final after =
        tester
                .widget<AnimatedContainer>(find.byType(AnimatedContainer).first)
                .decoration!
            as BoxDecoration;
    expect(after.border!.top.color, Colors.transparent);
    expect(after.boxShadow, isNull);
  });
}
