import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/immersive/immersive_metrics.dart';
import 'package:kniephos/ui/immersive/immersive_rail.dart';

/// 左侧导航栏的遥控器行为：上下切项、左键收起、右键展开并进入内容。
void main() {
  const items = <({IconData icon, String label})>[
    (icon: Icons.home_rounded, label: '首页'),
    (icon: Icons.search_rounded, label: '搜索'),
    (icon: Icons.live_tv_rounded, label: '直播'),
  ];

  Future<void> pumpRail(
    WidgetTester tester, {
    required List<FocusNode> nodes,
    required FocusNode contentNode,
    required ValueChanged<bool> onExpandedChanged,
    bool expanded = true,
    bool tvMode = false,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1920, 1080));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final notifier = ValueNotifier<bool>(expanded);
    addTearDown(notifier.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: notifier,
            builder: (context, current, _) => Row(
              children: [
                ImmersiveRail(
                  items: items,
                  index: 0,
                  time: '12:00',
                  metrics: ImmersiveMetrics.of(context),
                  tabNodes: nodes,
                  expanded: current,
                  tvMode: tvMode,
                  onSelect: (_) {},
                  onExpandedChanged: (value) {
                    onExpandedChanged(value);
                    notifier.value = value;
                  },
                  onExit: () {},
                ),
                Expanded(
                  child: Focus(
                    focusNode: contentNode,
                    child: const SizedBox.expand(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  List<FocusNode> buildNodes() => List.generate(
    items.length,
    (i) => FocusNode(debugLabel: 'immersive-tab-$i'),
  );

  testWidgets('上下键在导航项之间移动', (tester) async {
    final nodes = buildNodes();
    final content = FocusNode(debugLabel: 'content');
    addTearDown(() {
      for (final node in nodes) {
        node.dispose();
      }
      content.dispose();
    });

    await pumpRail(
      tester,
      nodes: nodes,
      contentNode: content,
      onExpandedChanged: (_) {},
    );
    nodes[0].requestFocus();
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'immersive-tab-0');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'immersive-tab-1');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'immersive-tab-0');
  });

  testWidgets('左键收起，右键展开并把焦点交给内容区', (tester) async {
    final nodes = buildNodes();
    final content = FocusNode(debugLabel: 'content');
    addTearDown(() {
      for (final node in nodes) {
        node.dispose();
      }
      content.dispose();
    });
    final changes = <bool>[];

    await pumpRail(
      tester,
      nodes: nodes,
      contentNode: content,
      onExpandedChanged: changes.add,
    );
    nodes[0].requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(changes, <bool>[false]);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'immersive-tab-0');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(changes, <bool>[false, true]);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'content');
  });

  testWidgets('收起态只留图标，TV 版没有退出沉浸入口', (tester) async {
    final nodes = buildNodes();
    final content = FocusNode(debugLabel: 'content');
    addTearDown(() {
      for (final node in nodes) {
        node.dispose();
      }
      content.dispose();
    });

    await pumpRail(
      tester,
      nodes: nodes,
      contentNode: content,
      onExpandedChanged: (_) {},
      expanded: false,
      tvMode: true,
    );
    final rail = find.byKey(const Key('immersive-rail'));
    expect(tester.getSize(rail).width, 76);
    expect(find.text('首页'), findsNothing);
    expect(find.byIcon(Icons.home_rounded), findsOneWidget);
    expect(find.byTooltip('退出沉浸观影'), findsNothing);
  });

  testWidgets('展开态显示文字与退出入口', (tester) async {
    final nodes = buildNodes();
    final content = FocusNode(debugLabel: 'content');
    addTearDown(() {
      for (final node in nodes) {
        node.dispose();
      }
      content.dispose();
    });

    await pumpRail(
      tester,
      nodes: nodes,
      contentNode: content,
      onExpandedChanged: (_) {},
    );
    expect(tester.getSize(find.byKey(const Key('immersive-rail'))).width, 232);
    expect(find.text('首页'), findsOneWidget);
    expect(find.text('MisaTV'), findsOneWidget);
    expect(find.byTooltip('退出沉浸观影'), findsOneWidget);
  });
}
