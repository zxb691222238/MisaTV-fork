import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/immersive/immersive_metrics.dart';

/// 沉浸 / TV 的响应式断点：左侧导航栏只在真正的大屏上启用。
Future<ImmersiveMetrics> _metrics(
  WidgetTester tester,
  Size size, {
  EdgeInsets padding = EdgeInsets.zero,
}) async {
  late ImmersiveMetrics metrics;
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(size: size, padding: padding),
      child: Builder(
        builder: (context) {
          metrics = ImmersiveMetrics.of(context);
          return const SizedBox.shrink();
        },
      ),
    ),
  );
  return metrics;
}

void main() {
  testWidgets('电视 / 桌面宽屏使用左侧导航栏', (tester) async {
    final m = await _metrics(tester, const Size(1920, 1080));
    expect(m.useRail, isTrue);
    expect(m.railCollapsedWidth, 76);
    expect(m.railExpandedWidth, 232);
    expect(m.railWidth(false), 76);
    expect(m.railWidth(true), 232);
    // 内容区只按收起态预留，展开时导航覆盖在内容之上。
    expect(m.contentLeft, 76);
    expect(m.contentTop, 28);
  });

  testWidgets('左侧安全区计入导航栏与内容区左移', (tester) async {
    final m = await _metrics(
      tester,
      const Size(1920, 1080),
      padding: const EdgeInsets.only(left: 48, top: 20),
    );
    expect(m.railSafeLeft, 48);
    expect(m.contentLeft, 76 + 48);
    expect(m.contentTop, 20 + 28);
  });

  testWidgets('矮屏（手机横屏）回落到顶部栏', (tester) async {
    final m = await _metrics(tester, const Size(960, 540));
    expect(m.short, isTrue);
    expect(m.useRail, isFalse);
    expect(m.contentLeft, 0);
    expect(m.contentTop, m.topBarHeight + 8);
  });

  testWidgets('窄屏（手机竖屏）回落到顶部栏', (tester) async {
    final m = await _metrics(tester, const Size(390, 844));
    expect(m.compact, isTrue);
    expect(m.useRail, isFalse);
    expect(m.contentLeft, 0);
  });

  testWidgets('宽度不足 900 的窗口回落到顶部栏', (tester) async {
    final m = await _metrics(tester, const Size(880, 600));
    expect(m.compact, isFalse);
    expect(m.short, isFalse);
    expect(m.useRail, isFalse);
  });

  testWidgets('1280×720 属于大屏', (tester) async {
    final m = await _metrics(tester, const Size(1280, 720));
    expect(m.useRail, isTrue);
  });

  testWidgets('手机横屏：Hero 不超出可视区，标题整体缩小', (tester) async {
    final m = await _metrics(tester, const Size(851, 393));
    expect(m.short, isTrue);
    // 原来统一 clamp 到 420，比整屏还高，底部主按钮被裁到屏幕外。
    expect(m.heroHeight, lessThanOrEqualTo(393 - m.contentTop));
    expect(m.heroHeight, greaterThanOrEqualTo(180));
    expect(m.heroTitleScale, lessThan(1));
  });

  testWidgets('手机竖屏：Hero 半屏、标题缩小', (tester) async {
    final m = await _metrics(tester, const Size(390, 844));
    expect(m.heroHeight, closeTo(844 * 0.48, 0.01));
    expect(m.heroTitleScale, lessThan(1));
  });

  testWidgets('大屏：Hero 与标题保持原样', (tester) async {
    final m = await _metrics(tester, const Size(1920, 1080));
    expect(m.heroTitleScale, 1);
    expect(m.heroHeight, (1080 * 0.76).clamp(420.0, 820.0));
  });
}
