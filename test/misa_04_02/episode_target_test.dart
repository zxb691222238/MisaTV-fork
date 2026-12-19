// MISA-04-02 A1：明确目标集定位回归。
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/player/episode_target.dart';

Episode _ep(String name) => Episode(name: name, url: 'u');

void main() {
  final episodes = [
    _ep('第1集'),
    _ep('特别篇 1'),
    _ep('第2集'),
    _ep('第2季 第3集'),
    _ep('第17集 高清'),
  ];

  test('精确名称优先于集号', () {
    expect(
      resolveEpisodeIndexForTarget(episodes: episodes, name: '第2季 第3集'),
      3,
    );
  });

  test('名称可归一化匹配：第17集命中带后缀的条目', () {
    expect(resolveEpisodeIndexForTarget(episodes: episodes, name: '第17集'), 4);
  });

  test('仅给集号时按季集号匹配，不按下标', () {
    expect(resolveEpisodeIndexForTarget(episodes: episodes, number: 17), 4);
    expect(resolveEpisodeIndexForTarget(episodes: episodes, number: 3), 3);
  });

  test('目标缺失/特别篇不退回数组下标', () {
    expect(
      resolveEpisodeIndexForTarget(episodes: episodes, name: '第99集'),
      isNull,
    );
    expect(
      resolveEpisodeIndexForTarget(episodes: episodes, name: '特别篇 9'),
      isNull,
    );
    expect(
      resolveEpisodeIndexForTarget(episodes: episodes, number: 99),
      isNull,
    );
    expect(resolveEpisodeIndexForTarget(episodes: episodes), isNull);
  });
}
