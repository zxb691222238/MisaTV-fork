import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/ui/detail_opener.dart';
import 'package:kniephos/ui/immersive/immersive_widgets.dart';
import 'package:kniephos/ui/widgets/hover_marquee_text.dart';
import 'package:kniephos/ui/widgets/poster_card.dart';

void main() {
  test('普通源缺少 vod_id 时不再被误判为推荐源', () {
    const item = VodItem(id: '示例影片', name: '示例影片', sourceKey: 'normal');
    expect(shouldSearchInsteadOfDetail(item, isDoubanSource: false), isFalse);
  });

  test('明确的豆瓣推荐源仍按片名全源搜索', () {
    const item = VodItem(id: '123', name: '示例影片', sourceKey: 'douban');
    expect(shouldSearchInsteadOfDetail(item, isDoubanSource: true), isTrue);
  });

  testWidgets('常规卡片悬停显示播放图标且点击始终有效', (tester) async {
    const title = '这是一个足够长的影片标题用来检查单行省略';
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 160,
              height: 260,
              child: PosterCard(
                item: const VodItem(id: '', name: title),
                onTap: () => taps++,
              ),
            ),
          ),
        ),
      ),
    );

    final caption = tester.widget<Text>(find.text(title));
    expect(caption.maxLines, 1);
    expect(caption.overflow, TextOverflow.ellipsis);
    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byType(PosterCard)));
    await tester.pump();
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(find.byType(OverflowBox), findsOneWidget);

    await tester.tap(find.byType(PosterCard));
    await tester.pump();
    expect(taps, 1);
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    expect(find.byType(OverflowBox), findsNothing);
    await mouse.removePointer();
    // 让缺图卡片的封面回退计时器执行完。
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('窄卡片悬停跑马灯不再触发 infinite size，卡片不会消失', (tester) async {
    // 回归：跑马灯分支的 OverflowBox 曾在 Column 的无界高度下把自己撑成
    // Size(w, Infinity)，release 下整张卡片不再绘制（首页固定列数时
    // 表现为「鼠标移上去封面消失」）。
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 80,
              height: 200,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: ColoredBox(color: Colors.blue.shade200)),
                  HoverMarqueeText(
                    '这是一个非常非常长的影片标题用来触发截断',
                    maxLines: 2,
                    style: const TextStyle(fontSize: 14),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final text = find.byType(HoverMarqueeText);
    final before = tester.renderObject<RenderBox>(text).size;

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(text));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(tester.takeException(), isNull);
    expect(tester.renderObject<RenderBox>(text).size, before);

    // 移开鼠标停掉跑马灯，避免测试结束时还有活跃的 Ticker。
    await mouse.moveTo(const Offset(700, 500));
    await tester.pump();
    await mouse.removePointer();
  });

  testWidgets('沉浸卡片悬停或聚焦时滚动单行标题，目录显示文件夹图标', (tester) async {
    const title = '这是一个足够长的影片标题用来检查单行省略';
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ImmersiveCard(
              title: title,
              badge: '分类',
              showText: false,
              focusNode: focusNode,
              width: 160,
              onTap: () => taps++,
            ),
          ),
        ),
      ),
    );

    final caption = tester.widget<Text>(find.text(title));
    expect(caption.maxLines, 1);
    expect(caption.overflow, TextOverflow.ellipsis);
    final captionSize = tester.getSize(find.byType(HoverMarqueeText));
    expect(find.byIcon(Icons.folder_rounded), findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byType(ImmersiveCard)));
    await tester.pump();
    expect(find.byIcon(Icons.folder_rounded), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    expect(find.byType(OverflowBox), findsOneWidget);
    expect(tester.getSize(find.byType(HoverMarqueeText)), captionSize);

    await mouse.moveTo(Offset.zero);
    await tester.pump();
    expect(find.byType(OverflowBox), findsNothing);

    focusNode.requestFocus();
    await tester.pump();
    expect(find.byType(OverflowBox), findsOneWidget);
    focusNode.unfocus();
    await tester.pump();
    expect(find.byType(OverflowBox), findsNothing);

    await tester.tap(find.byType(ImmersiveCard));
    await tester.pump();
    expect(taps, 1);
    await mouse.removePointer();
  });
}
