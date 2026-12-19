// MISA-04-01 A1/A2 数据边界回归：
// 1) 收藏更新检查绑定成员/订阅代次，切档案不交叉覆盖、不吞改名；
// 2) 手工改回未看抵抗旧窗口“已看”回放；
// 3) 本地预览只接受可信本地文件/当前中继；
// 4) 无痕字幕偏移副本写临时目录且不保留原文件名。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/player/player_assistant_prefs.dart';
import 'package:kniephos/services/player/subtitle_offset_files.dart';
import 'package:kniephos/services/player/trusted_local_media.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/history_progress_applier.dart';
import 'package:kniephos/services/viewer/member_runtime.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _site = SourceBean(
  key: 'siteA',
  name: '甲源',
  type: 0,
  api: 'https://a.example/api',
);

const _detailOne = VodDetail(
  id: 'X',
  name: '合成剧',
  remarks: '更新至 1 集',
  sourceKey: 'siteA',
  flags: ['A'],
  episodes: {
    'A': [Episode(name: '第1集', url: 'A1')],
  },
);

const _detailTwo = VodDetail(
  id: 'X',
  name: '合成剧',
  remarks: '更新至 2 集',
  sourceKey: 'siteA',
  flags: ['A'],
  episodes: {
    'A': [Episode(name: '第1集', url: 'A1'), Episode(name: '第2集', url: 'A2')],
  },
);

const _detailThree = VodDetail(
  id: 'X',
  name: '合成剧',
  remarks: '更新至 3 集',
  sourceKey: 'siteA',
  flags: ['A'],
  episodes: {
    'A': [
      Episode(name: '第1集', url: 'A1'),
      Episode(name: '第2集', url: 'A2'),
      Episode(name: '第3集', url: 'A3'),
    ],
  },
);

class _DelayedDetailSource extends SourceService {
  _DelayedDetailSource(AppHttp http)
    : super(
        CmsSource(http),
        JsSpiderService(),
        PySpiderService(),
        JarSpiderService(http: http),
      );

  final List<Completer<VodDetail?>> requests = [];

  @override
  Future<VodDetail?> detail(SourceBean site, String id, {String name = ''}) {
    final c = Completer<VodDetail?>();
    requests.add(c);
    return c.future;
  }
}

Future<({AppState app, _DelayedDetailSource source})> _makeApp() async {
  final store = await LocalStore.create();
  final http = AppHttp();
  final source = _DelayedDetailSource(http);
  final app = AppState(
    store: store,
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: <String, String>{},
  );
  final runtime = await ViewerMemberRuntime.bootstrap(store);
  app.viewerRuntime = runtime;
  app.activeViewerId = runtime.activeViewerId;
  app.debugSetConfig(const SiteConfig(sites: [_site]));
  return (app: app, source: source);
}

FavoriteItem _fav({
  String title = '',
  String note = '',
  String signature = '',
}) => FavoriteItem(
  key: 'siteA|X',
  name: '合成剧',
  createdAt: 1,
  updatedAt: 1,
  sourceKey: 'siteA',
  sourceName: '甲源',
  vodId: 'X',
  title: title,
  note: note,
  updateSignature: signature,
);

Future<Completer<VodDetail?>> _nextRequest(
  _DelayedDetailSource source,
  int index,
) async {
  for (var i = 0; i < 200; i++) {
    if (source.requests.length > index) return source.requests[index];
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('收藏检查没有发起详情请求');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('收藏检查绑定成员：切档案后的旧结果丢弃，新档案不被覆盖也不被节流', () async {
    final (:app, :source) = await _makeApp();
    final runtime = app.viewerRuntime!;
    expect(
      await runtime.createMember(id: 'viewer-b', displayName: '乙'),
      isNotNull,
    );
    app.favorites = [
      _fav(title: 'A原标题', signature: AppState.favoriteSignature(_detailOne)),
    ];
    await app.store.saveFavorites(app.favorites);

    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    app.favorites = [_fav(title: 'B标题')];
    await app.store.saveFavorites(app.favorites);
    expect(await app.switchViewerMember(ViewerId.defaultMember), isTrue);
    expect(app.favorites.single.title, 'A原标题');

    final checking = app.checkFavoriteUpdates(force: true);
    final first = await _nextRequest(source, 0);
    // 检查进行中：改 A 的标题/备注，然后切到乙。
    await app.updateFavorite('siteA|X', title: 'A改名', note: 'A备注');
    expect(await app.switchViewerMember(const ViewerId('viewer-b')), isTrue);
    first.complete(_detailTwo);
    expect(await checking, 0, reason: '旧档案结果必须丢弃');

    expect(app.favorites.single.title, 'B标题');
    expect(app.favorites.single.updateSignature, isEmpty);
    expect(app.favorites.single.hasUpdate, isFalse);
    expect(app.favoriteChecking, isFalse, reason: '旧检查不能卡住新档案');

    // 乙自己的首次检查必须能立即开始，不受甲检查的全局节流影响。
    final bCheck = app.checkFavoriteUpdates();
    final second = await _nextRequest(source, 1);
    second.complete(_detailTwo);
    await bCheck;
    expect(app.favorites.single.updateSignature, isNotEmpty);
    expect(app.favorites.single.title, 'B标题');

    // 回到甲：第一次有效检查只建基线（旧签名升级语义），不算新增。
    expect(await app.switchViewerMember(ViewerId.defaultMember), isTrue);
    var aCheck = app.checkFavoriteUpdates(force: true);
    final third = await _nextRequest(source, 2);
    await app.updateFavorite('siteA|X', title: 'A再次改名', note: 'A新备注');
    third.complete(_detailTwo);
    expect(await aCheck, 0);
    var aFav = app.favorites.single;
    expect(aFav.title, 'A再次改名');
    expect(aFav.note, 'A新备注');
    expect(aFav.updateSignature, isNotEmpty);
    expect(aFav.hasUpdate, isFalse);

    // 基线建立后，可信新增第 3 集才产生一次更新。
    aCheck = app.checkFavoriteUpdates(force: true);
    final fourth = await _nextRequest(source, 3);
    fourth.complete(_detailThree);
    expect(await aCheck, 1);
    aFav = app.favorites.single;
    expect(aFav.hasUpdate, isTrue);
    expect(aFav.title, 'A再次改名');
    expect(aFav.note, 'A新备注');
  });

  test('手工改回未看抵抗旧窗口已看回放，更新的真实完成仍可写回', () async {
    final store = await LocalStore.create();
    const viewer = ViewerId('viewer-b');
    store.viewerScope = viewer.value;
    final key = 'kniephos.viewer.viewer-b.episodeWatchStates';
    final episodeKey = episodeWatchKeyFor(
      workKey: 'p1|siteA|X',
      episode: const Episode(name: '第1集', url: 'A1'),
      index: 0,
      versionId: null,
    ).key;

    // 当前：旧窗口已看 updatedAt=100。
    await store.writePersonalRaw(
      key,
      jsonEncode({
        'version': 2,
        'entries': {
          episodeKey: {
            'key': episodeKey,
            'status': 'watched',
            'positionMs': 1000,
            'durationMs': 1000,
            'updatedAtMs': 100,
            'evidence': 'completed',
          },
        },
      }),
    );
    // 新窗口手工撤销：updatedAt=200 + manualUnwatchedAtMs=200。
    await mergePersonalSnapshot(
      store: store,
      key: key,
      value: jsonEncode({
        'version': 2,
        'entries': {
          episodeKey: {
            'key': episodeKey,
            'status': 'unwatched',
            'positionMs': 0,
            'durationMs': 1000,
            'updatedAtMs': 200,
            'evidence': 'manual',
            'manualUnwatchedAtMs': 200,
          },
        },
      }),
    );
    var rec = EpisodeWatchStateStore(
      store,
      viewerId: viewer,
    ).load()[episodeKey];
    expect(rec?.status, EpisodeWatchStatus.unwatched, reason: '手工撤销必须生效');
    expect(rec?.manualUnwatchedAtMs, 200);

    // 旧窗口重放一条更旧的已看（150）：不得复活。
    await mergePersonalSnapshot(
      store: store,
      key: key,
      value: jsonEncode({
        'version': 2,
        'entries': {
          episodeKey: {
            'key': episodeKey,
            'status': 'watched',
            'positionMs': 1000,
            'durationMs': 1000,
            'updatedAtMs': 150,
            'evidence': 'completed',
          },
        },
      }),
    );
    rec = EpisodeWatchStateStore(store, viewerId: viewer).load()[episodeKey];
    expect(rec?.status, EpisodeWatchStatus.unwatched);

    // 用户之后真的看完（300）：更新完成可以写回。
    await mergePersonalSnapshot(
      store: store,
      key: key,
      value: jsonEncode({
        'version': 2,
        'entries': {
          episodeKey: {
            'key': episodeKey,
            'status': 'watched',
            'positionMs': 1000,
            'durationMs': 1000,
            'updatedAtMs': 300,
            'evidence': 'completed',
          },
        },
      }),
    );
    rec = EpisodeWatchStateStore(store, viewerId: viewer).load()[episodeKey];
    expect(rec?.status, EpisodeWatchStatus.watched);
  });

  test('本地预览只信任真实本地文件与当前本地中继', () {
    final dir = Directory.systemTemp.createTempSync('misatv-trusted-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final video = File('${dir.path}${Platform.pathSeparator}movie.mp4')
      ..writeAsBytesSync([0, 1, 2]);
    final note = File('${dir.path}${Platform.pathSeparator}note.txt')
      ..writeAsStringSync('x');

    expect(
      trustedLocalVideoPath(video.path, relayPort: 0),
      video.path,
      reason: '绝对路径的真实视频可用',
    );
    expect(
      trustedLocalVideoPath(Uri.file(video.path).toString(), relayPort: 0),
      video.path,
      reason: 'file:// 的真实视频可用',
    );
    expect(
      trustedLocalVideoPath(note.path, relayPort: 0),
      isNull,
      reason: '非媒体扩展名拒绝',
    );
    expect(
      trustedLocalVideoPath(
        'https://example.com/media?path=${Uri.encodeComponent(video.path)}',
        relayPort: 0,
      ),
      isNull,
      reason: '普通网络地址不能推断本地文件',
    );
    expect(
      trustedLocalVideoPath(
        'http://127.0.0.1:12345/media?path=${Uri.encodeComponent(video.path)}',
        relayPort: 12345,
      ),
      video.path,
      reason: '当前本地中继可以取本地索引',
    );
    expect(
      trustedLocalVideoPath(
        'http://127.0.0.1:9999/media?path=${Uri.encodeComponent(video.path)}',
        relayPort: 12345,
      ),
      isNull,
      reason: '端口不匹配拒绝',
    );
    expect(
      trustedLocalVideoPath(r'\\server\share\movie.mp4', relayPort: 0),
      isNull,
      reason: 'UNC 拒绝',
    );
    expect(
      trustedLocalVideoPath(
        '${dir.path}${Platform.pathSeparator}missing.mp4',
        relayPort: 0,
      ),
      isNull,
      reason: '不存在的文件拒绝',
    );
  });

  test('未提供可信版本时使用不可信未知键，不冒用 standard', () {
    const episode = Episode(name: '第1集', url: 'A1');
    final unknown = episodeWatchKeyFor(
      workKey: 'p1|siteA|X',
      episode: episode,
      index: 0,
      versionId: null,
    );
    expect(unknown.key, contains('vunknown'));
    expect(unknown.trusted, isFalse);
    final standard = episodeWatchKeyFor(
      workKey: 'p1|siteA|X',
      episode: episode,
      index: 0,
      versionId: 'standard',
    );
    expect(standard.trusted, isTrue);
    expect(standard.key, isNot(unknown.key));
  });

  test('无痕字幕偏移副本写系统临时目录，不保留原文件名', () async {
    const text = '1\n00:00:01,000 --> 00:00:02,000\n第一句\n';
    final path = await SubtitleOffsetFiles.writeEphemeral(
      text: text,
      offsetMs: 500,
      originalName: '家族秘密.srt',
      seq: 1,
    );
    addTearDown(() {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    });
    expect(path, contains('misatv_incognito'));
    expect(path, isNot(contains('家族秘密')));
    final written = File(path).readAsStringSync();
    expect(written, isNot(text), reason: '应写入偏移后的文本');
    expect(written, contains('00:00:01,500'));
  });
}
