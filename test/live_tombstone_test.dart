import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/app_version.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<AppState> _newApp() async {
  final http = AppHttp();
  final tokens = <String, String>{};
  final source = SourceService(
    CmsSource(http),
    JsSpiderService(
      driveTokens: () => tokens,
      localSeed: () => <String, String>{},
    ),
    PySpiderService(driveTokens: () => tokens),
    JarSpiderService(
      driveTokens: () => tokens,
      driveSeed: () => <String, String>{},
      http: http,
    ),
  );
  return AppState(
    store: await LocalStore.create(),
    http: http,
    sourceService: source,
    searchService: SearchService(source),
    liveService: LiveService(http, source),
    driveTokens: tokens,
  );
}

String _config({bool singularField = false}) => jsonEncode({
  singularField ? 'live' : 'lives': [
    {'name': 'A', 'api': 'https://live.example/a.m3u', 'type': 0},
    {'name': 'B', 'url': 'https://live.example/b.m3u', 'type': 0},
  ],
});

Future<AppState> _appWithLiveConfig({bool singularField = false}) async {
  final app = await _newApp();
  app.profiles = [
    ConfigProfile(
      id: 'live-profile',
      name: '直播订阅',
      url: 'https://live.example/config.json',
      rawJson: _config(singularField: singularField),
      importedAt: DateTime(2026),
      liveCount: 2,
    ),
  ];
  app.activeLiveProfileId = 'live-profile';
  await app.setActiveLiveProfile('live-profile');
  return app;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('删除订阅直播后刷新不会复活，且墓碑落盘', () async {
    final app = await _appWithLiveConfig();
    expect(app.lives.map((e) => e.name), ['A', 'B']);

    expect(await app.removeLiveSource(0), isTrue);
    expect(app.lives.map((e) => e.name), ['B']);
    expect(app.activeLiveProfile!.deletedLiveKeys, [
      'A|https://live.example/a.m3u',
    ]);

    await app.restoreProfileSnapshot(
      ConfigSnapshot(
        profileId: 'live-profile',
        name: '刷新后的订阅',
        rawJson: jsonEncode({
          'lives': [
            {'name': 'A', 'api': 'https://live.example/a.m3u', 'type': 0},
            {'name': 'B', 'url': 'https://live.example/b.m3u', 'type': 0},
            {'name': 'C', 'url': 'https://live.example/c.m3u', 'type': 0},
          ],
        }),
        savedAt: DateTime(2026, 1, 2),
      ),
    );

    expect(app.lives.map((e) => e.name), ['B', 'C']);
    expect(app.activeLiveProfile!.deletedLiveKeys, hasLength(1));

    final reopened = await _newApp();
    reopened.profiles = reopened.store.loadProfiles();
    reopened.activeLiveProfileId = 'live-profile';
    await reopened.setActiveLiveProfile('live-profile');
    expect(reopened.lives.map((e) => e.name), ['B', 'C']);
  });

  test('live 单数字段与仅 api 的线路也按 tombstone 过滤', () async {
    final app = await _appWithLiveConfig(singularField: true);
    expect(await app.removeLiveSource(0), isTrue);

    await app.restoreProfileSnapshot(
      ConfigSnapshot(
        profileId: 'live-profile',
        name: '直播订阅',
        rawJson: _config(singularField: true),
        savedAt: DateTime(2026, 1, 2),
      ),
    );
    expect(app.lives.map((e) => e.name), ['B']);
  });

  test('用户重新加入已删除线路时清除对应 tombstone', () async {
    final app = await _appWithLiveConfig();
    await app.removeLiveSource(0);

    expect(
      await app.addLivesToProfile('live-profile', [
        {'name': 'A', 'api': 'https://live.example/a.m3u', 'type': 0},
      ]),
      isTrue,
    );
    expect(app.activeLiveProfile!.deletedLiveKeys, isEmpty);
    expect(app.lives.map((e) => e.name), ['B', 'A']);
  });

  test('备份写入真实应用版本并包含直播删除墓碑', () async {
    final app = await _appWithLiveConfig();
    await app.removeLiveSource(0);

    final backup = app.buildBackupData();
    expect(backup['appVersion'], kAppVersion);
    final profile = (backup['profiles'] as List).first as Map;
    expect(profile['deletedLiveKeys'], ['A|https://live.example/a.m3u']);

    final restored = ConfigProfile.fromJson(Map<String, dynamic>.from(profile));
    expect(restored.deletedLiveKeys, app.activeLiveProfile!.deletedLiveKeys);
  });

  test('恢复没有墓碑的旧备份不会复活本机已删直播', () async {
    final supportDir = await Directory.systemTemp.createTemp(
      'kniephos-live-test-',
    );
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => supportDir.path);
    addTearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      await supportDir.delete(recursive: true);
    });

    final app = await _appWithLiveConfig();
    await app.removeLiveSource(0);

    final backup = app.buildBackupData();
    final profile = (backup['profiles'] as List).first as Map;
    profile.remove('deletedLiveKeys');
    await app.restoreBackupData(backup);

    expect(app.lives.map((e) => e.name), ['B']);
    expect(app.activeLiveProfile!.deletedLiveKeys, hasLength(1));
  });

  test('旧档案没有 deletedLiveKeys 时默认空列表', () {
    final profile = ConfigProfile.fromJson({
      'id': 'legacy',
      'rawJson': _config(),
      'liveCount': 2,
    });
    expect(profile.deletedLiveKeys, isEmpty);
  });
}
