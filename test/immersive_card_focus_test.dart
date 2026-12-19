import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/immersive/immersive_metrics.dart';
import 'package:kniephos/ui/immersive/immersive_widgets.dart';

/// 网格里的竖版海报卡：聚焦 / 悬停时不能超出自己的格子。
///
/// 以前整卡用 AnimatedScale 放大 1.08，卡片会溢出网格单元，而 GridView 的视口会把
/// 溢出部分裁掉 —— 最左侧那张的图片和文字因此被切掉一截。现在整卡不再缩放，
/// 放大只发生在 ClipRRect 里的封面上，永远出不了卡片框。
Widget _host(double width, {required FocusNode node}) {
  return MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: width,
        height: 900,
        child: Builder(
          builder: (context) {
            final m = ImmersiveMetrics.of(context);
            return GridView.builder(
              padding: const EdgeInsets.only(bottom: 16),
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: m.posterMaxExtent,
                mainAxisExtent: m.cardExtent,
                crossAxisSpacing: 16,
                mainAxisSpacing: 20,
              ),
              itemCount: 3,
              itemBuilder: (context, index) => ImmersiveCard(
                focusNode: index == 0 ? node : null,
                title: '片名 $index',
                subtitle: '第01集 · 立即4K',
                fallback: '',
                badge: '第01集',
                progress: 0.3,
                showText: false,
                width: double.infinity,
                onTap: () {},
              ),
            );
          },
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('悬停不放大整卡，封面不超出卡片框', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);

    await tester.pumpWidget(_host(1440, node: node));
    await tester.pumpAndSettle();

    final card = find.byType(ImmersiveCard).first;
    final idleCard = tester.getRect(card);
    final idlePoster = tester.getRect(
      find.descendant(of: card, matching: find.byType(AspectRatio)).first,
    );

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(card));
    await tester.pumpAndSettle();

    // 卡片外框尺寸不变：不再整卡缩放，也就不会溢出网格单元被视口裁掉。
    expect(tester.getRect(card), idleCard);

    // 封面框仍在卡片内（被 ClipRRect 裁住），没有被推出卡片。
    final activePoster = tester.getRect(
      find.descendant(of: card, matching: find.byType(AspectRatio)).first,
    );
    expect(activePoster.left, greaterThanOrEqualTo(idleCard.left));
    expect(activePoster.right, lessThanOrEqualTo(idleCard.right));
    expect(activePoster.top, greaterThanOrEqualTo(idleCard.top));
    expect(activePoster.bottom, lessThanOrEqualTo(idleCard.bottom));
    // 聚焦时描边变粗，封面框会略微内缩，但不会比未聚焦时更大。
    expect(activePoster.width, lessThanOrEqualTo(idlePoster.width + 0.01));
  });

  testWidgets('键盘聚焦同样不溢出', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);

    await tester.pumpWidget(_host(1440, node: node));
    await tester.pumpAndSettle();
    final card = find.byType(ImmersiveCard).first;
    final idle = tester.getRect(card);

    node.requestFocus();
    await tester.pumpAndSettle();

    expect(tester.getRect(card), idle);
  });

  testWidgets('首页横卡：悬停 / 聚焦不溢出货架', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 1440,
            height: 900,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 56),
              children: [
                for (var i = 0; i < 3; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 16),
                    child: ImmersiveWideCard(
                      focusNode: i == 0 ? node : null,
                      title: '继续观看 $i',
                      subtitle: '第 3 集',
                      fallback: '',
                      badge: '第01集',
                      progress: 0.4,
                      width: 296,
                      onTap: () {},
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final card = find.byType(ImmersiveWideCard).first;
    final idle = tester.getRect(card);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(card));
    await tester.pumpAndSettle();
    expect(tester.getRect(card), idle);

    // 鼠标移开，键盘聚焦同样不能放大整卡。
    await mouse.removePointer();
    await tester.pumpAndSettle();
    node.requestFocus();
    await tester.pumpAndSettle();
    expect(tester.getRect(card), idle);
  });
}
