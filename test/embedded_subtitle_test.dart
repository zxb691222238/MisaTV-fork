import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/subtitle/embedded_subtitle.dart';
import 'package:kniephos/services/subtitle/subtitle_models.dart';
import 'package:kniephos/ui/pages/player/subtitle_menu.dart';
import 'package:kniephos/ui/pages/player_page.dart';

List<EmbeddedSubtitle> _sample() => [
  for (final (index, language) in [
    'eng',
    'ger',
    'spa',
    'spa',
    'fre',
    'ita',
    'por',
    'rus',
    'ara',
  ].indexed)
    EmbeddedSubtitle(index, {'language': language}, 'tx3g'),
  for (final (index, title) in ['简体中文', '繁体中文', '繁体中文', '简体中文'].indexed)
    EmbeddedSubtitle(index + 9, {'language': 'chi', 'title': title}, 'tx3g'),
];

void main() {
  test('历史单集占位沿用原下标，选集补齐、换集、换线后用当前下标', () {
    const second = Episode(name: '第2集', url: '2');
    const first = Episode(name: '第1集', url: '1');
    final session = PlayerSession(
      detail: const VodDetail(id: 'show', name: '剧集'),
      site: const SourceBean(key: 's', name: 's', type: 3, api: ''),
      flag: '线路',
      episodes: [second],
      episodeIndex: 0,
      loadFullDetail: () async => null,
      historyEpisodeIndex: 1,
    );
    expect(session.persistentEpisodeIndex(session.episodes, 0), 1);
    expect(session.persistentEpisodeIndex([first, second], 1), 1);
    expect(session.persistentEpisodeIndex([first, second], 0), 0);
    expect(session.persistentEpisodeIndex([second], 0), 0);
  });

  test('字幕包缺失原集文件时返回空，避免错误加载首集', () {
    const cached = [
      SubtitleChoice(name: 'S01E01.srt', format: 'srt', text: '1'),
      SubtitleChoice(name: 'S01E02.srt', format: 'srt', text: '2'),
    ];
    expect(SubtitleChoice.restoreFile(cached, 'S01E02.srt')?.text, '2');
    expect(SubtitleChoice.restoreFile(cached, 'S01E03.srt'), isNull);
    expect(SubtitleChoice.restoreFile(cached, ''), isNull);
    expect(SubtitleChoice.restoreFile(null, 'S01E02.srt'), isNull);
  });
  test('MDK 暴露 name 和通用 handler_name 时优先选简体，同名轨附序号', () {
    final tracks = [
      EmbeddedSubtitle(0, {'language': 'eng'}, 'tx3g'),
      for (final (i, name) in ['繁体中文', '简体中文', '简体中文'].indexed)
        EmbeddedSubtitle(i + 1, {
          'language': 'chi',
          'title': '',
          'name': name,
          'handler_name': 'SubtitleHandler',
        }, 'tx3g'),
    ];
    expect(EmbeddedSubtitle.select(tracks)?.index, 2);
    expect(tracks[0].label, '英语');
    expect(tracks.last.displayName(tracks), '简体中文 (2)');
    expect(
      EmbeddedSubtitle(0, {
        'language': 'chi',
        'handler_name': 'SubtitleHandler',
      }, 'tx3g').label,
      '中文',
    );
  });
  test('英文在前，按字幕类型内序号选中第一条简中', () {
    final tracks = _sample();
    expect(EmbeddedSubtitle.select(tracks)?.index, 9);
    expect(EmbeddedSubtitle.select(tracks, {'mode': 'off'}), isNull);
    expect(EmbeddedSubtitle.select([]), isNull);
    expect(
      EmbeddedSubtitle.select(tracks, tracks.first.choice(tracks))?.index,
      0,
    );
  });

  test('标题、语言代码及默认标记；无中文时保留默认或第一轨', () {
    final tracks = [
      EmbeddedSubtitle(0, {}, ''),
      EmbeddedSubtitle(1, {'lang': 'eng', 'default': '1'}, ''),
      EmbeddedSubtitle(2, {'language': 'zho'}, ''),
      EmbeddedSubtitle(3, {'language': 'zh_Hant'}, ''),
      EmbeddedSubtitle(4, {'handler_name': 'Chinese (Simplified)'}, ''),
      EmbeddedSubtitle(5, {
        'LANGUAGE': 'zh-CN',
        'disposition_default': 'true',
      }, ''),
    ];
    for (final track in tracks) {
      expect(
        EmbeddedSubtitle.select(tracks.take(track.index + 1).toList()),
        track,
      );
    }
  });

  test('重复轨按同名序号跨集匹配，缺失时自动回退', () {
    final tracks = _sample();
    final choice = tracks.last.choice(tracks);
    expect(choice['ordinal'], '1');
    final next = [
      for (final (index, track) in tracks.skip(2).indexed)
        EmbeddedSubtitle(index, {
          'language': track.language,
          'title': track.title,
        }, track.codec),
    ];
    expect(EmbeddedSubtitle.select(next, choice)?.index, 10);
    next.removeLast();
    expect(EmbeddedSubtitle.select(next, choice)?.index, 7);
  });

  testWidgets('小窗可滚动到最后一条同名字幕并返回准确选择', (tester) async {
    await tester.binding.setSurfaceSize(const Size(480, 292));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tracks = _sample();
    Map<String, String>? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showPlayerSubtitleMenu(
                  context,
                  tracks: tracks,
                  mode: 'auto',
                  activeIndex: 9,
                  status: '已选中文',
                );
              },
              child: const Text('展开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('展开'));
    await tester.pumpAndSettle();
    for (final label in ['关闭字幕', '自动选择', '加载本地字幕', '在线搜索字幕']) {
      expect(find.text(label), findsOneWidget);
    }
    final target = find.text('简体中文 (2)');
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(result, tracks.last.choice(tracks));
  });
}
