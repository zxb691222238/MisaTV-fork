import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/net/app_http.dart';
import 'package:kniephos/services/backup_data.dart';
import 'package:kniephos/services/cms_source.dart';
import 'package:kniephos/services/jar_spider_service.dart';
import 'package:kniephos/services/js_spider_service.dart';
import 'package:kniephos/services/live_service.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/py_spider_service.dart';
import 'package:kniephos/services/search_service.dart';
import 'package:kniephos/services/source_service.dart';
import 'package:kniephos/services/viewer/backup_import_policy.dart';
import 'package:kniephos/state/app_state.dart';
import 'package:kniephos/ui/widgets/backup_restore_flow.dart';
import 'package:material_ui/material_ui.dart';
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

String _nativeBackup(Map<String, dynamic> body) =>
    jsonEncode({'kind': 'kniephos-backup', 'version': 1, ...body});

Map<String, dynamic> _baseline() => {
  'favorites': [
    {'key': 'site|local-fav', 'name': '本地收藏', 'createdAt': 10, 'updatedAt': 20},
  ],
  'history': [
    {
      'key': 'site|local-hist',
      'name': '本地历史',
      'updatedAt': 100,
      'positionMs': 5000,
      'durationMs': 100000,
    },
  ],
  'historyTombstones': {
    'deleted': {'site|deleted-item': '0000000000009999|local:del'},
  },
  'searchHistory': ['本地搜索'],
  'driveAccounts': [
    {'provider': 'quark', 'cookie': 'local-cookie', 'updatedAt': 1},
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory supportDir;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('misatv-backup-flow-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => supportDir.path);
  });
  tearDown(() async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await supportDir.exists()) {
      await supportDir.delete(recursive: true);
    }
  });

  group('01C-2 A 备份导入决策校验加强（纯模型）', () {
    test('空对象 / 缺关键字段 / 错误数值类型 / 混合好坏条目 → 损坏拒绝且不可绕过确认', () {
      final badFavorites = [
        _nativeBackup({
          'favorites': [
            {'key': 'ok|1', 'name': '合法'},
            <String, dynamic>{},
          ],
        }),
        _nativeBackup({
          'favorites': [
            {'key': 'ok|1', 'name': '合法', 'createdAt': 'not-a-number'},
          ],
        }),
        _nativeBackup({
          'favorites': [
            {'name': '缺 key'},
          ],
        }),
        _nativeBackup({
          'history': [
            {'key': 'site|1', 'name': '历史', 'updatedAt': 'bad'},
          ],
        }),
        _nativeBackup({
          'history': [
            {'key': 'site|1', 'name': '历史', 'updatedAt': 100, 'positionMs': -5},
          ],
        }),
        _nativeBackup({
          'searchHistory': ['合法', 123],
        }),
      ];
      for (final raw in badFavorites) {
        final decision = decideBackupImport(
          rawBackupText: raw,
          overwriteConfirmed: true,
        );
        expect(decision.canImport, isFalse, reason: raw);
        expect(decision.hasCorrupted, isTrue);
        expect(
          decision.categories.any(
            (c) => c.action == BackupImportAction.rejectCorrupted,
          ),
          isTrue,
        );
      }
    });

    test('网盘账号：无有效凭据 / 非字符串 cookie / 混合条目拒绝；cookie 与 extra token 分别兼容', () {
      final noCredential = _nativeBackup({
        'driveAccounts': [
          {'provider': 'quark', 'cookie': ''},
        ],
      });
      final badType = _nativeBackup({
        'driveAccounts': [
          {'provider': 'quark', 'cookie': 123},
        ],
      });
      final mixed = _nativeBackup({
        'driveAccounts': [
          {'provider': 'quark', 'cookie': 'synthetic-cookie-value'},
          {'provider': 'uc', 'cookie': ''},
        ],
      });
      for (final raw in [noCredential, badType, mixed]) {
        final decision = decideBackupImport(
          rawBackupText: raw,
          overwriteConfirmed: true,
        );
        expect(decision.canImport, isFalse, reason: raw);
        expect(
          decision.byCategory('driveAccounts').action,
          BackupImportAction.rejectCorrupted,
        );
      }
      // 合法不同账号类型：cookie 型与 UC TV extra token 型。
      final valid = _nativeBackup({
        'driveAccounts': [
          {
            'provider': 'quark',
            'cookie': 'synthetic-cookie-value',
            'updatedAt': 1,
          },
          {
            'provider': 'uc',
            'cookie': '',
            'updatedAt': 2,
            'extra': {'token': 'synthetic-token', 'deviceId': 'dev-1'},
          },
        ],
      });
      final ok = decideBackupImport(
        rawBackupText: valid,
        overwriteConfirmed: true,
      );
      expect(ok.canImport, isTrue);
      expect(
        ok.byCategory('driveAccounts').action,
        BackupImportAction.replaceWithImported,
      );
    });

    test('Win-Box 令牌类型校验：非字符串拒绝，合法令牌替换，无令牌保留本地', () {
      final userConfig = {
        'sources': [
          {'key': 'synthetic-site', 'name': '合成站点'},
        ],
      };
      String winBox(Object tokens) => jsonEncode({
        'kind': 'win-box-backup',
        'app': 'win-box',
        'settings': {
          'userConfig': jsonEncode(userConfig),
          'driveTokens': tokens,
        },
      });
      // 非字符串令牌（数字 / 对象 / 空串）不得被转成字符串当凭据。
      for (final tokens in [
        {'quark': 12345},
        {
          'quark': {'token': 'nested'},
        },
        {'quark': '  '},
        {'quark': 'valid-string-token', 'uc': 999},
      ]) {
        final raw = winBox(tokens);
        final decision = decideBackupImport(
          rawBackupText: raw,
          overwriteConfirmed: true,
        );
        expect(decision.canImport, isFalse, reason: '$tokens');
        expect(
          decision.byCategory('driveAccounts').presence,
          BackupFieldPresence.corrupted,
        );
      }
      // 合法令牌。
      final validRaw = winBox({'quark': 'valid-string-token'});
      final ok = decideBackupImport(
        rawBackupText: validRaw,
        overwriteConfirmed: true,
      );
      expect(ok.canImport, isTrue);
      expect(
        ok.byCategory('driveAccounts').action,
        BackupImportAction.replaceWithImported,
      );
      expect(ok.byCategory('favorites').action, BackupImportAction.keepLocal);
      expect(ok.byCategory('history').action, BackupImportAction.keepLocal);
      expect(
        ok.byCategory('searchHistory').action,
        BackupImportAction.keepLocal,
      );
      // 无令牌与 user-config：四类保留本地。
      final noTokens = jsonEncode({
        'kind': 'win-box-backup',
        'app': 'win-box',
        'settings': {'userConfig': jsonEncode(userConfig)},
      });
      for (final raw in [noTokens, jsonEncode(userConfig)]) {
        final decision = decideBackupImport(
          rawBackupText: raw,
          overwriteConfirmed: true,
        );
        expect(decision.canImport, isTrue);
        for (final c in decision.categories) {
          expect(c.action, BackupImportAction.keepLocal, reason: c.category);
        }
      }
    });

    test('原生缺失/显式空/未来版本：缺失保留、显式空需确认、未来版本拒绝', () {
      final explicitEmpty = _nativeBackup({
        'favorites': [],
        'searchHistory': [],
      });
      final preview = decideBackupImport(
        rawBackupText: explicitEmpty,
        overwriteConfirmed: false,
      );
      expect(
        preview.byCategory('favorites').action,
        BackupImportAction.needsConfirmation,
      );
      final confirmed = decideBackupImport(
        rawBackupText: explicitEmpty,
        overwriteConfirmed: true,
      );
      expect(
        confirmed.byCategory('favorites').action,
        BackupImportAction.clearLocal,
      );
      expect(
        confirmed.byCategory('history').action,
        BackupImportAction.keepLocal,
      );
      expect(
        confirmed.byCategory('driveAccounts').action,
        BackupImportAction.keepLocal,
      );
      expect(confirmed.previewLines().join('\n'), contains('清空'));
      expect(confirmed.previewLines().join('\n'), contains('保留本地'));

      final future = jsonEncode({
        'kind': 'kniephos-backup',
        'version': 99,
        'favorites': [],
      });
      expect(() => BackupData.parse(future), throwsA(isA<FormatException>()));
      final futureDecision = decideBackupImport(
        rawBackupText: future,
        overwriteConfirmed: true,
      );
      expect(futureDecision.canImport, isFalse);

      // prepareBackupRestoreData：缺失/损坏移除键（保留本地），确认空写空列表。
      final normalized = BackupData.parse(explicitEmpty);
      final payload = prepareBackupRestoreData(
        normalizedData: normalized,
        decision: confirmed,
      );
      expect(payload.containsKey('history'), isFalse);
      expect(payload['favorites'], isEmpty);
      expect(payload.containsKey('driveAccounts'), isFalse);
    });
  });

  group('01C-2 A 两个入口共用流程驱动真实恢复与持久化重载（隔离 AppState）', () {
    test('普通入口确认：替换/保留/清空按预览执行，墓碑与重载仍生效；取消与损坏不改状态', () async {
      final app = await _newApp();
      await app.restoreBackupData(_baseline());
      final originalFavKey = app.favorites.single.key;

      final importRaw = _nativeBackup({
        'favorites': [
          {
            'key': 'site|imported-fav',
            'name': '导入收藏',
            'createdAt': 30,
            'updatedAt': 40,
          },
        ],
        // history 缺失 → 保留本地；searchHistory 显式空 → 确认后清空。
        'searchHistory': <String>[],
        'driveAccounts': [
          {
            'provider': 'quark',
            'cookie': 'imported-cookie-SECRET',
            'updatedAt': 9,
          },
        ],
      });

      // 取消：状态不变。
      var previewSeen = '';
      final cancelResult = await applyBackupRestore(
        app: app,
        rawText: importRaw,
        confirm: (preview) async {
          previewSeen = preview;
          return false;
        },
      );
      expect(cancelResult.outcome, BackupRestoreOutcome.cancelled);
      expect(app.favorites.single.key, originalFavKey);
      expect(app.searchHistory, ['本地搜索']);
      expect(previewSeen, contains('保留本地'));
      expect(previewSeen.contains('imported-cookie-SECRET'), isFalse);

      // 确认：预览不含凭据；应用后替换收藏/网盘、保留历史、清空搜索。
      var confirmPreview = '';
      final confirmResult = await applyBackupRestore(
        app: app,
        rawText: importRaw,
        confirm: (preview) async {
          confirmPreview = preview;
          return true;
        },
      );
      expect(confirmResult.outcome, BackupRestoreOutcome.imported);
      expect(confirmPreview, contains('收藏'));
      expect(confirmPreview, contains('替换'));
      expect(confirmPreview, contains('保留本地'));
      expect(confirmPreview, contains('清空'));
      expect(confirmPreview.contains('imported-cookie-SECRET'), isFalse);
      expect(confirmPreview.contains('local-cookie'), isFalse);

      expect(app.favorites.single.key, 'site|imported-fav');
      expect(app.history.map((e) => e.key), ['site|local-hist']);
      expect(app.searchHistory, isEmpty);
      expect(app.driveAccounts['quark']!.cookie, 'imported-cookie-SECRET');
      expect(
        app.historyTombstones.deletedVersions.containsKey('site|deleted-item'),
        isTrue,
      );

      // 重新加载结果（新 LocalStore 实例读同一隔离持久化空间）。
      final reloaded = await LocalStore.create();
      expect(reloaded.loadFavorites().single.key, 'site|imported-fav');
      expect(reloaded.loadHistory().map((e) => e.key), ['site|local-hist']);
      expect(reloaded.loadSearchHistory(), isEmpty);
      expect(
        reloaded.loadDriveAccounts()['quark']!.cookie,
        'imported-cookie-SECRET',
      );
      expect(
        reloaded.loadHistoryTombstones().deletedVersions.containsKey(
          'site|deleted-item',
        ),
        isTrue,
      );

      // 连续导入第二次：显式空再次确认仍清空，重复应用一致。
      final second = await applyBackupRestore(
        app: app,
        rawText: importRaw,
        confirm: (_) async => true,
      );
      expect(second.outcome, BackupRestoreOutcome.imported);
      expect(app.favorites.single.key, 'site|imported-fav');
      expect(app.searchHistory, isEmpty);

      // 损坏混合条目：确认回调都不会被调用，不写入任何部分。
      var confirmCalled = false;
      final corrupted = _nativeBackup({
        'favorites': [
          {'key': 'site|good', 'name': '好', 'createdAt': 1, 'updatedAt': 2},
          <String, dynamic>{},
        ],
        'searchHistory': ['被拒绝的词'],
      });
      final rejected = await applyBackupRestore(
        app: app,
        rawText: corrupted,
        confirm: (_) async {
          confirmCalled = true;
          return true;
        },
      );
      expect(rejected.outcome, BackupRestoreOutcome.rejected);
      expect(confirmCalled, isFalse);
      expect(app.favorites.single.key, 'site|imported-fav');
      expect(app.searchHistory, isEmpty);

      // 未来版本也拒绝。
      final future = jsonEncode({
        'kind': 'kniephos-backup',
        'version': 2,
        'favorites': [],
      });
      final futureResult = await applyBackupRestore(
        app: app,
        rawText: future,
        confirm: (_) async => true,
      );
      expect(futureResult.outcome, BackupRestoreOutcome.rejected);
    });

    test('沉浸入口共用流程：Win-Box 合法字符串令牌替换网盘，四类缺失保留并重载', () async {
      final app = await _newApp();
      await app.restoreBackupData(_baseline());
      final userConfig = {
        'sources': [
          {'key': 'synthetic-site', 'name': '合成站点'},
        ],
      };
      final winBoxRaw = jsonEncode({
        'kind': 'win-box-backup',
        'app': 'win-box',
        'settings': {
          'userConfig': jsonEncode(userConfig),
          'driveTokens': {'quark': 'winbox-token-SECRET'},
        },
      });
      var preview = '';
      final result = await applyBackupRestore(
        app: app,
        rawText: winBoxRaw,
        confirm: (p) async {
          preview = p;
          return true;
        },
      );
      expect(result.outcome, BackupRestoreOutcome.imported);
      expect(preview, contains('网盘账号'));
      expect(preview, contains('替换'));
      expect(preview, contains('保留本地'));
      expect(preview.contains('winbox-token-SECRET'), isFalse);
      expect(app.driveAccounts['quark']!.cookie, 'winbox-token-SECRET');
      expect(app.favorites.single.key, 'site|local-fav');
      expect(app.history.single.key, 'site|local-hist');
      expect(app.searchHistory, ['本地搜索']);
      final reloaded = await LocalStore.create();
      expect(
        reloaded.loadDriveAccounts()['quark']!.cookie,
        'winbox-token-SECRET',
      );
      expect(reloaded.loadFavorites().single.key, 'site|local-fav');
    });
  });

  group('01C-2 A 两个真实入口的确认弹窗（普通 AlertDialog / 沉浸确认）', () {
    Future<BackupRestoreResult> runDialog(
      WidgetTester tester,
      AppState app,
      String rawText, {
      required bool immersive,
      required bool confirm,
      required List<Map<String, dynamic>> executedPayloads,
      void Function(String dialogText)? onDialogText,
    }) async {
      final completer = Completer<BackupRestoreResult>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: FilledButton(
                  key: const Key('go'),
                  onPressed: () {
                    final future = immersive
                        ? restoreBackupImmersive(
                            context,
                            app,
                            rawText: rawText,
                            executeOverride: (payload) async {
                              executedPayloads.add(payload);
                            },
                          )
                        : restoreBackupNormal(
                            context,
                            app,
                            rawText: rawText,
                            executeOverride: (payload) async {
                              executedPayloads.add(payload);
                            },
                          );
                    unawaited(future.then(completer.complete));
                  },
                  child: const Text('导入'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('go')));
      await tester.pump(const Duration(milliseconds: 400));
      final dialog = find.byType(AlertDialog);
      if (dialog.evaluate().isNotEmpty) {
        final texts = tester
            .widgetList<Text>(
              find.descendant(of: dialog, matching: find.byType(Text)),
            )
            .map((t) => t.data ?? '')
            .join('\n');
        onDialogText?.call(texts);
        if (immersive) {
          await tester.tap(find.text(confirm ? '覆盖导入' : '取消').last);
        } else {
          await tester.tap(
            find.byKey(
              Key(confirm ? 'backup-import-confirm' : 'backup-import-cancel'),
            ),
          );
        }
        await tester.pump(const Duration(milliseconds: 400));
      }
      return completer.future;
    }

    testWidgets('普通入口弹窗：取消不执行、确认才执行且预览脱敏；损坏文件不弹窗', (tester) async {
      final app = await tester.runAsync(_newApp) ?? await _newApp();
      final payloads = <Map<String, dynamic>>[];
      final importRaw = _nativeBackup({
        'favorites': [
          {'key': 'site|fav', 'name': '导入收藏', 'createdAt': 1, 'updatedAt': 2},
        ],
        'searchHistory': <String>[],
        'driveAccounts': [
          {'provider': 'quark', 'cookie': 'dialog-cookie-SECRET'},
        ],
      });
      String? seen;
      final cancelResult = await runDialog(
        tester,
        app,
        importRaw,
        immersive: false,
        confirm: false,
        executedPayloads: payloads,
        onDialogText: (t) => seen = t,
      );
      expect(cancelResult.outcome, BackupRestoreOutcome.cancelled);
      expect(payloads, isEmpty);
      expect(seen, contains('收藏'));
      expect(seen, contains('保留本地'));
      expect(seen!, contains('清空'));
      expect(seen!.contains('dialog-cookie-SECRET'), isFalse);

      final confirmResult = await runDialog(
        tester,
        app,
        importRaw,
        immersive: false,
        confirm: true,
        executedPayloads: payloads,
      );
      expect(confirmResult.outcome, BackupRestoreOutcome.imported);
      expect(payloads, hasLength(1));
      expect(payloads.single['favorites'], hasLength(1));
      expect(payloads.single['searchHistory'], isEmpty);
      expect(payloads.single.containsKey('history'), isFalse);

      // 损坏文件：不弹窗、不执行。
      final corrupted = _nativeBackup({
        'driveAccounts': [
          {'provider': 'quark', 'cookie': 123},
        ],
      });
      var dialogShown = false;
      final rejected = await runDialog(
        tester,
        app,
        corrupted,
        immersive: false,
        confirm: true,
        executedPayloads: payloads,
        onDialogText: (_) => dialogShown = true,
      );
      expect(rejected.outcome, BackupRestoreOutcome.rejected);
      expect(dialogShown, isFalse);
      expect(payloads, hasLength(1));
    });

    test('D4 导入中途失败：实际偏好写入返回 false → 回滚内存与磁盘，重启仍为旧值，预览逐类说明一致', () async {
      final app = await _newApp();
      await app.restoreBackupData(_baseline());
      final oldFav = app.favorites.single.key;
      final oldSearch = List<String>.of(app.searchHistory);
      final oldCookie = app.driveAccounts['quark']!.cookie;
      final oldHistory = app.history.single.key;

      // 模拟实际偏好写入中途失败：收藏写入成功，历史写入返回 false。
      app.store.debugWriteHook = (key, write) async {
        if (key == LocalStore.kHistory) return false;
        return write();
      };
      int confirmCalls = 0;
      var previewSeen = '';
      final importRaw = _nativeBackup({
        'favorites': [
          {
            'key': 'site|new-fav',
            'name': '新收藏',
            'createdAt': 30,
            'updatedAt': 40,
          },
        ],
        'history': [
          {
            'key': 'site|new-hist',
            'name': '新历史',
            'updatedAt': 200,
            'positionMs': 9000,
            'durationMs': 100000,
          },
        ],
        'driveAccounts': [
          {'provider': 'quark', 'cookie': 'new-cookie-SECRET', 'updatedAt': 9},
        ],
        // searchHistory 与 historyTombstones 未提供 → 保留本地。
      });
      final result = await applyBackupRestore(
        app: app,
        rawText: importRaw,
        confirm: (preview) async {
          confirmCalls++;
          previewSeen = preview;
          return true;
        },
      );
      app.store.debugWriteHook = null;
      expect(confirmCalls, 1);
      expect(result.outcome, BackupRestoreOutcome.failed);
      expect(result.message, contains('已恢复导入前状态'));
      // 预览说明逐类结果，不笼统宣称覆盖全部历史/搜索。
      expect(previewSeen, contains('保留本地'));
      expect(previewSeen, contains('替换'));
      expect(previewSeen, contains('缺失或未提供'));
      expect(previewSeen.contains('new-cookie-SECRET'), isFalse);
      // 内存状态完全回到导入前（包括已成功写入的收藏）。
      expect(app.favorites.single.key, oldFav);
      expect(app.history.single.key, oldHistory);
      expect(app.searchHistory, oldSearch);
      expect(app.driveAccounts['quark']!.cookie, oldCookie);
      expect(app.historyTombstones.deletedVersions.keys, ['site|deleted-item']);
      // 磁盘重启后仍为旧值（不留下部分写入）。
      final reloaded = await LocalStore.create();
      expect(reloaded.loadFavorites().single.key, oldFav);
      expect(reloaded.loadHistory().single.key, oldHistory);
      expect(reloaded.loadSearchHistory(), oldSearch);
      expect(reloaded.loadDriveAccounts()['quark']!.cookie, oldCookie);
      expect(reloaded.loadHistoryTombstones().deletedVersions.keys, [
        'site|deleted-item',
      ]);
      expect(reloaded.loadProfiles(), isEmpty);

      // 重启 AppState 也读到旧数据。
      final restarted = await _newApp();
      expect(restarted.favorites, isEmpty);
      expect(restarted.history, isEmpty);
      // 正常再次导入成功（写入恢复正常）。
      await restarted.restoreBackupData(_baseline());
      expect(restarted.favorites.single.key, 'site|local-fav');
    });

    test('D4 导入中途失败（写入抛异常）：同样回滚并明确失败，不报告成功', () async {
      final app = await _newApp();
      await app.restoreBackupData(_baseline());
      app.store.debugWriteHook = (key, write) async {
        if (key == LocalStore.kFavorites) throw StateError('disk-fail');
        return write();
      };
      final importRaw = _nativeBackup({
        'profiles': [
          {
            'id': 'p-import',
            'name': '导入订阅',
            'url': '',
            'rawJson':
                '{"sites":[{"key":"s","type":1,"api":"https://e.invalid/a"}]}',
            'importedAt': DateTime(2026).toIso8601String(),
            'siteCount': 1,
            'liveCount': 0,
          },
        ],
        'favorites': [
          {
            'key': 'site|fail-fav',
            'name': '失败收藏',
            'createdAt': 1,
            'updatedAt': 2,
          },
        ],
      });
      final result = await applyBackupRestore(
        app: app,
        rawText: importRaw,
        confirm: (_) async => true,
      );
      app.store.debugWriteHook = null;
      expect(result.outcome, BackupRestoreOutcome.failed);
      expect(result.message, contains('已恢复导入前状态'));
      expect(app.profiles.any((p) => p.id == 'p-import'), isFalse);
      expect(app.favorites.single.key, 'site|local-fav');
      final reloaded = await LocalStore.create();
      expect(reloaded.loadProfiles(), isEmpty);
      expect(reloaded.loadFavorites().single.key, 'site|local-fav');
    });

    testWidgets('沉浸入口弹窗：确认后执行替换网盘，预览不显示明文令牌', (tester) async {
      final app = await tester.runAsync(_newApp) ?? await _newApp();
      final payloads = <Map<String, dynamic>>[];
      final userConfig = {
        'sources': [
          {'key': 'synthetic-site', 'name': '合成站点'},
        ],
      };
      final winBoxRaw = jsonEncode({
        'kind': 'win-box-backup',
        'app': 'win-box',
        'settings': {
          'userConfig': jsonEncode(userConfig),
          'driveTokens': {'quark': 'immersive-cookie-SECRET'},
        },
      });
      String? seen;
      final result = await runDialog(
        tester,
        app,
        winBoxRaw,
        immersive: true,
        confirm: true,
        executedPayloads: payloads,
        onDialogText: (t) => seen = t,
      );
      expect(result.outcome, BackupRestoreOutcome.imported);
      expect(seen, contains('网盘账号'));
      expect(seen, contains('替换'));
      expect(seen, contains('保留本地'));
      expect(seen!.contains('immersive-cookie-SECRET'), isFalse);
      expect(payloads, hasLength(1));
      expect(payloads.single['driveAccounts'], hasLength(1));
      expect(payloads.single.containsKey('favorites'), isFalse);
    });
  });
}
