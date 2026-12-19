// MISA-05-02 A3：下载/续播共用 token 统一，覆盖无季号、有季号、特别篇、
// 日期、单部电影与旧记录 IDX。
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/download/download_identity.dart'
    show DownloadRequestIdentity;
import 'package:kniephos/services/player/episode_target.dart';

void main() {
  test('显示名生成统一 token', () {
    expect(canonicalEpisodeTokenForName('第17集', 16), 'S-E17');
    expect(canonicalEpisodeTokenForName('S01E17', 16), 'S1E17');
    expect(canonicalEpisodeTokenForName('第2季第3集', 2), 'S2E3');
    expect(canonicalEpisodeTokenForName('特别篇1', 0), 'SP1:-');
    expect(canonicalEpisodeTokenForName('20261218', 0), 'D20261218');
    expect(canonicalEpisodeTokenForName('正片', 0, singleVideo: true), 'S-E1');
    expect(canonicalEpisodeTokenForName('未识别', 0), '');
  });

  test('已存在的 token 归一化且拒绝 IDX', () {
    expect(canonicalEpisodeToken('S-E17'), 'S-E17');
    expect(canonicalEpisodeToken('S01E17'), 'S1E17');
    expect(canonicalEpisodeToken('SP1:2'), 'SP1:2');
    expect(canonicalEpisodeToken('D20261218'), 'D20261218');
    expect(canonicalEpisodeToken('IDX3'), '');
    expect(canonicalEpisodeToken(''), '');
  });

  test('统一 token 能通过 B 的身份校验（含单部电影）', () {
    DownloadRequestIdentity identity(String token) => DownloadRequestIdentity(
      memberId: 'viewer-default',
      scopeKind: 'subscription',
      subscriptionId: 'sub1',
      workId: 'site|show',
      episodeToken: token,
      versionId: 'standard',
    );
    expect(identity('S-E17').validate(), isNull);
    expect(identity('S1E17').validate(), isNull);
    expect(identity('SP1:-').validate(), isNull);
    expect(identity('D20261218').validate(), isNull);
    expect(identity('S-E0').validate(), isNull);
    expect(identity('IDX3').validate(), isNotNull);
  });
}
