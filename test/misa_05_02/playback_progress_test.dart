// MISA-05-02 A3：续播查询按成员/范围/作品/集/版本隔离。
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/playback/playback_progress.dart';
import 'package:kniephos/services/player/player_assistant_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<LocalStore> _store() async {
  SharedPreferences.setMockInitialValues({});
  return LocalStore.create();
}

PlaybackProgressQuery _query({
  String memberId = 'viewer-a',
  String scopeKind = 'subscription',
  String subscriptionId = 'sub1',
  String mediaScopeId = '',
  String workId = 'site|show',
  String episodeToken = 'S-E17',
  String? versionId = 'standard',
  int? expectedDurationMs,
  bool allowRecord = true,
}) => PlaybackProgressQuery(
  memberId: memberId,
  scopeKind: scopeKind,
  subscriptionId: subscriptionId,
  mediaScopeId: mediaScopeId,
  workId: workId,
  episodeToken: episodeToken,
  versionId: versionId,
  expectedDurationMs: expectedDurationMs,
  allowRecord: allowRecord,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('同一成员/订阅/作品/集/版本续播保存位置', () async {
    final store = await _store();
    await EpisodeWatchStateStore(
      store,
      viewerId: const ViewerId('viewer-a'),
    ).recordProgress(
      key: 'sub1|site|show|S-E17|vstandard',
      positionMs: 120000,
      durationMs: 600000,
    );
    final result = lookupPlaybackProgress(store, _query());
    expect(result.allowed, isTrue);
    expect(result.positionMs, 120000);
    expect(result.reason, 'resume');
  });

  test('其他成员、其他订阅、其他版本不借用进度', () async {
    final store = await _store();
    await EpisodeWatchStateStore(
      store,
      viewerId: const ViewerId('viewer-a'),
    ).recordProgress(
      key: 'sub1|site|show|S-E17|vstandard',
      positionMs: 120000,
      durationMs: 600000,
    );
    expect(
      lookupPlaybackProgress(store, _query(memberId: 'viewer-b')).positionMs,
      0,
    );
    expect(
      lookupPlaybackProgress(store, _query(subscriptionId: 'sub2')).positionMs,
      0,
    );
    expect(
      lookupPlaybackProgress(store, _query(versionId: 'director')).positionMs,
      0,
    );
  });

  test('已完播从头、时长不匹配需要选择、无痕不读', () async {
    final store = await _store();
    final viewer = const ViewerId('viewer-a');
    final watch = EpisodeWatchStateStore(store, viewerId: viewer);
    await watch.recordWatched(
      key: 'sub1|site|show|S-E17|vstandard',
      durationMs: 600000,
    );
    final watched = lookupPlaybackProgress(store, _query());
    expect(watched.positionMs, 0);
    expect(watched.restartFromStart, isTrue);
    expect(watched.reason, 'watched');

    await watch.recordProgress(
      key: 'sub1|site|show|S-E18|vstandard',
      positionMs: 120000,
      durationMs: 600000,
    );
    final mismatch = lookupPlaybackProgress(
      store,
      _query(episodeToken: 'S-E18', expectedDurationMs: 900000),
    );
    expect(mismatch.needsChoice, isTrue);
    expect(mismatch.positionMs, 0);

    final incognito = lookupPlaybackProgress(
      store,
      _query(episodeToken: 'S-E18', allowRecord: false),
    );
    expect(incognito.positionMs, 0);
    expect(incognito.reason, 'incognito');
  });

  test('媒体库稳定 workId + token 独立记录', () async {
    final store = await _store();
    await EpisodeWatchStateStore(
      store,
      viewerId: const ViewerId('viewer-a'),
    ).recordProgress(
      key: 'library:lib1:workX|S1E1|vv1',
      positionMs: 42000,
      durationMs: 300000,
    );
    final result = lookupPlaybackProgress(
      store,
      _query(
        scopeKind: 'mediaLibrary',
        mediaScopeId: 'lib1',
        subscriptionId: '',
        workId: 'library:lib1:workX',
        episodeToken: 'S01E01',
        versionId: 'v1',
      ),
    );
    expect(result.positionMs, 42000);
    expect(result.workKey, 'library:lib1:workX');
    expect(result.token, 'S1E1');
  });
}
