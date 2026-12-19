import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kniephos/ui/widgets/poster_image.dart';

const _png =
    'data:image/png;base64,'
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
const _empty = SizedBox(key: Key('empty'));

ImageProvider _provider(WidgetTester tester) =>
    (tester.widget<Image>(find.byType(Image)).image as ResizeImage)
        .imageProvider;

void main() {
  testWidgets('原名补图下载失败后继续去前缀重试', (tester) async {
    final titles = <String>[];
    final next = Completer<String?>();
    await tester.pumpWidget(
      PosterImage(
        name: 'W午夜的倾心旋律',
        year: '2026',
        sources: const [(_png, {})],
        placeholder: _empty,
        lookup: (title, _) async {
          titles.add(title);
          // Flutter 测试绑定会对网络图片请求返回 HTTP 400。
          if (title.startsWith('W')) return 'https://example.test/broken';
          return next.future;
        },
      ),
    );
    await tester.pump();
    expect(
      (_provider(tester) as NetworkImage).url,
      'https://example.test/broken',
    );
    await tester.pumpAndSettle();
    expect(titles, ['W午夜的倾心旋律', '午夜的倾心旋律']);
    next.complete('https://example.test/second');
    await tester.pump();
    await tester.pump();
    expect(
      (_provider(tester) as NetworkImage).url,
      'https://example.test/second',
    );
  });

  testWidgets('原名查询抛出异常时继续去前缀重试', (tester) async {
    await tester.pumpWidget(
      PosterImage(
        name: 'W午夜的倾心旋律',
        year: '',
        sources: const [(_png, {})],
        placeholder: _empty,
        lookup: (title, _) {
          if (title.startsWith('W')) throw StateError('lookup failed');
          return Future.value('https://example.test/recovered');
        },
      ),
    );
    await tester.pump();
    expect(
      (_provider(tester) as NetworkImage).url,
      'https://example.test/recovered',
    );
  });

  testWidgets('目录原名未匹配时去掉拼音首字母重试', (tester) async {
    final titles = <String>[];
    await tester.pumpWidget(
      PosterImage(
        name: 'W午夜的倾心旋律',
        year: '2026',
        sources: const [(_png, {})],
        placeholder: _empty,
        lookup: (name, _) async {
          titles.add(name);
          return name.startsWith('W') ? null : 'https://example.test/cover';
        },
      ),
    );
    await tester.pump();
    expect(titles, ['W午夜的倾心旋律', '午夜的倾心旋律']);
    expect(
      (_provider(tester) as NetworkImage).url,
      'https://example.test/cover',
    );
  });

  testWidgets('目录图标优先补图，失败后可展示内嵌图并预览同一原图', (tester) async {
    ImageProvider? preview;
    var calls = 0;
    await tester.pumpWidget(
      PosterImage(
        name: '午夜的倾心旋律',
        year: '2026',
        sources: const [('data:image/png;base64,!', {}), (_png, {})],
        placeholder: _empty,
        lookup: (title, year) async {
          calls++;
          return null;
        },
        onPreview: (image) => preview = image,
      ),
    );
    await tester.pump();
    final provider = _provider(tester);
    expect(provider, isA<MemoryImage>());
    expect(calls, 1);
    // 模拟解码器已提交首帧，避免依赖平台图片解码线程的运行时序。
    final image = tester.widget<Image>(find.byType(Image));
    final frame = image.frameBuilder!(
      tester.element(find.byType(Image)),
      const ColoredBox(color: Colors.white),
      0,
      true,
    );
    await tester.pumpWidget(frame);
    await tester.tap(find.byType(GestureDetector));
    expect(preview, same(provider));
  });

  testWidgets('补图不用源请求头，过期查询不覆盖新条目', (tester) async {
    final pending = Completer<String?>();
    Widget poster(String title) => PosterImage(
      name: title,
      year: '',
      sources: const [
        (_png, {'Referer': 'https://example.test/'}),
      ],
      placeholder: _empty,
      lookup: (name, _) async =>
          name == '旧' ? pending.future : 'https://example.test/new',
    );
    await tester.pumpWidget(poster('旧'));
    await tester.pumpWidget(poster('新'));
    pending.complete('https://example.test/old');
    await tester.pump();
    final network = _provider(tester) as NetworkImage;
    expect(network.url, 'https://example.test/new');
    expect(network.headers, isNull);
  });

  testWidgets('正常网络源图保留其请求头', (tester) async {
    const headers = {'Referer': 'https://example.test/'};
    await tester.pumpWidget(
      const PosterImage(
        name: '',
        year: '',
        sources: [('https://example.test/poster', headers)],
        placeholder: _empty,
      ),
    );
    expect((_provider(tester) as NetworkImage).headers, headers);
  });
}
