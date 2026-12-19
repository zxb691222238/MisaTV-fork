import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/player/auto_line_switch.dart';
import 'package:kniephos/services/player/history_playlist.dart';

/// 02B：先固定旧签名的边界，避免直接修改旧签名破坏同站换线 / 历史恢复。
void main() {
  test('旧 episodeSignature 把 S01E16 与 S02E16 归为同一 n16（跨季误配风险）', () {
    expect(episodeSignature('S01E16'), 'n16');
    expect(episodeSignature('S02E16'), 'n16');
    expect(episodeSignature('S01E16'), episodeSignature('S02E16'));
    // 正片 第16集 也落入同一签名。
    expect(episodeSignature('第16集'), 'n16');
    expect(episodeSignature('SP01'), isNot('n1'));
  });

  test('旧 matchEpisodeIndex 仅按签名取首个命中：同列表并存两季时选错季', () {
    const episodes = [
      Episode(name: 'S02E16', url: 'u-s2e16'),
      Episode(name: 'S01E16', url: 'u-s1e16'),
    ];
    final index = matchEpisodeIndex(episodes, 'S01E16', 0);
    expect(index, 0, reason: '旧签名相同，固定命中数组第一个');
    expect(episodes[index].name, 'S02E16');
  });

  test('旧 locateHistoryEpisode 在刷新后的线路只剩另一季时会按签名误定位', () {
    final detail = VodDetail(
      id: 'v1',
      name: '合成剧',
      flags: const ['线路'],
      episodes: const {
        '线路': [
          Episode(name: 'S02E16', url: 'u2'),
          Episode(name: 'S02E17', url: 'u3'),
        ],
      },
    );
    final matched = locateHistoryEpisode(
      detail,
      flag: '线路',
      name: 'S01E16',
      rawUrl: '',
      historyIndex: null,
    );
    expect(matched, isNotNull);
    expect(matched!.index, 0);
    expect(detail.episodeList('线路')[matched.index].name, 'S02E16');
    // 旧函数因签名相同（n16）把历史 S01E16 定位到 S02E16；
    // 新一轮由独立匹配器拒绝自动跨季，旧签名与旧调用保持不变。
  });
}
