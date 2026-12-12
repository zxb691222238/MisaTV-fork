import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/player/history_playlist.dart';

const _episodes = [
  Episode(name: '第1集', url: 'source/1'),
  Episode(name: '第2集', url: 'source/2'),
  Episode(name: '第3集', url: 'source/3'),
];

const _detail = VodDetail(
  id: 'show',
  name: '剧集',
  flags: ['原线路'],
  episodes: {'原线路': _episodes},
);

void main() {
  test('原始地址优先，定位中间集及前后集', () {
    final result = locateHistoryEpisode(
      _detail,
      flag: '原线路',
      name: '第1集',
      rawUrl: 'source/2',
      historyIndex: 0,
    );
    expect(result, (flag: '原线路', index: 1));
    final episodes = _detail.episodeList(result!.flag);
    expect(episodes[result.index - 1].name, '第1集');
    expect(episodes[result.index + 1].name, '第3集');
  });

  test('地址变化时通过归一化集名匹配首集和末集', () {
    for (final (name, index) in [('S01E01', 0), ('【03】', 2)]) {
      expect(
        locateHistoryEpisode(
          _detail,
          flag: '原线路',
          name: name,
          rawUrl: 'old-address',
          historyIndex: 1,
        ),
        (flag: '原线路', index: index),
      );
    }
  });

  test('日期集名缺失时不回退到可能已变化的历史下标', () {
    expect(
      locateHistoryEpisode(
        _detail,
        flag: '原线路',
        name: '2024-01-01期',
        rawUrl: 'old-address',
        historyIndex: 1,
      ),
      isNull,
    );
  });

  test('日期集名仍存在时按归一化名称匹配重排后的选集', () {
    const reordered = VodDetail(
      id: 'show',
      name: '剧集',
      flags: ['原线路'],
      episodes: {
        '原线路': [
          Episode(name: '2024/01/02期', url: 'source/new-2'),
          Episode(name: '2024/01/01期', url: 'source/new-1'),
        ],
      },
    );
    expect(
      locateHistoryEpisode(
        reordered,
        flag: '原线路',
        name: '2024-01-01期',
        rawUrl: 'old-address',
        historyIndex: 0,
      ),
      (flag: '原线路', index: 1),
    );
  });

  test('重复集名不退回到历史下标', () {
    const duplicated = VodDetail(
      id: 'show',
      name: '剧集',
      flags: ['原线路'],
      episodes: {
        '原线路': [
          Episode(name: '2024-01-01期', url: 'source/1'),
          Episode(name: '2024/01/01期', url: 'source/1b'),
        ],
      },
    );
    expect(
      locateHistoryEpisode(
        duplicated,
        flag: '原线路',
        name: '2024-01-01期',
        rawUrl: 'old-address',
        historyIndex: 0,
      ),
      isNull,
    );
  });

  test('原线路的通用集名可用历史下标，明确但缺失的集号不可用', () {
    for (final (name, index, expected) in [
      ('正片', 1, (flag: '原线路', index: 1)),
      ('正片', 8, null),
      ('正片', null, null),
      ('', 1, (flag: '原线路', index: 1)),
      ('第9集', 1, null),
    ]) {
      expect(
        locateHistoryEpisode(
          _detail,
          flag: '原线路',
          name: name,
          rawUrl: '',
          historyIndex: index,
        ),
        expected,
      );
    }
  });

  test('线路改名只接受唯一的原始地址匹配', () {
    const renamed = VodDetail(
      id: 'show',
      name: '剧集',
      flags: ['新线路'],
      episodes: {'新线路': _episodes},
    );
    const ambiguous = VodDetail(
      id: 'show',
      name: '剧集',
      flags: ['新线路', '其他线路'],
      episodes: {'新线路': _episodes, '其他线路': _episodes},
    );
    for (final (detail, url, expected) in [
      (renamed, 'source/2', (flag: '新线路', index: 1)),
      (renamed, '', null),
      (ambiguous, 'source/2', null),
    ]) {
      expect(
        locateHistoryEpisode(
          detail,
          flag: '原线路',
          name: '第2集',
          rawUrl: url,
          historyIndex: 1,
        ),
        expected,
      );
    }
  });
}
