import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/backup_data.dart';
import 'package:kniephos/services/viewer/backup_import_policy.dart';

const Map<String, dynamic> _syntheticSource = {
  'key': 'synthetic-site-1',
  'name': '合成站点',
  'type': 0,
  'api': 1,
  'searchable': 1,
  'quickSearch': 1,
  'filterable': 1,
};

Map<String, List<dynamic>> _localData() => {
  'favorites': [
    {'key': 'local|fav-1', 'name': '本地收藏'},
  ],
  'history': [
    {
      'key': 'local|hist-1',
      'name': '本地历史',
      'updatedAt': 123,
      'positionMs': 456,
    },
  ],
  'searchHistory': ['本地搜索词'],
  'driveAccounts': [
    {'provider': 'quark', 'cookie': 'local-synthetic-cookie'},
  ],
};

void _expectIntact(
  Map<String, List<dynamic>> actual,
  Map<String, List<dynamic>> expected,
) {
  for (final category in kBackupProtectedCategories) {
    expect(actual[category], expected[category], reason: category);
  }
}

void main() {
  group('C10 备份导入决策与真实旧解析行为', () {
    test('C10 Win-Box 无令牌与仅 user-config：真实解析补空列表，但决策保留四类本地数据', () {
      final local = _localData();
      final userConfigMap = {
        'sources': [_syntheticSource],
        'lives': <dynamic>[],
        'ui': {'activeSourceKey': 'synthetic-site-1'},
      };

      // 情形一：Win-Box 备份，driveTokens 为空对象（无令牌）。
      final winBoxEmptyTokens = jsonEncode({
        'kind': 'win-box-backup',
        'app': 'win-box',
        'settings': {
          'userConfig': jsonEncode(userConfigMap),
          'driveTokens': <String, dynamic>{},
        },
      });
      // 情形二：Win-Box 备份，完全没有 driveTokens 字段。
      final winBoxNoTokensField = jsonEncode({
        'kind': 'win-box-backup',
        'app': 'win-box',
        'settings': {'userConfig': jsonEncode(userConfigMap)},
      });
      for (final raw in [winBoxEmptyTokens, winBoxNoTokensField]) {
        // 真实旧解析函数：归一化结果把四类都补成空列表。
        final normalized = BackupData.parse(raw);
        expect(normalized['favorites'], isA<List>());
        expect(normalized['favorites'], isEmpty);
        expect(normalized['history'], isA<List>());
        expect(normalized['history'], isEmpty);
        expect(normalized['searchHistory'], isA<List>());
        expect(normalized['searchHistory'], isEmpty);
        expect(normalized['driveAccounts'], isA<List>());
        expect(normalized['driveAccounts'], isEmpty);

        // 决策层在归一化前按来源格式识别：四类全部缺失 → 保留本地，即使确认覆盖。
        final decision = decideBackupImport(
          rawBackupText: raw,
          overwriteConfirmed: true,
        );
        expect(decision.format, BackupImportFormat.winBoxBackup);
        for (final category in kBackupProtectedCategories) {
          final item = decision.byCategory(category);
          expect(item.presence, BackupFieldPresence.missing, reason: category);
          expect(item.action, BackupImportAction.keepLocal, reason: category);
        }
        final once = applyBackupImportDecision(
          localData: local,
          decision: decision,
        );
        _expectIntact(once, local);

        // 重复导入仍不改变本地。
        final repeated = applyBackupImportDecision(
          localData: once,
          decision: decideBackupImport(
            rawBackupText: raw,
            overwriteConfirmed: true,
          ),
        );
        _expectIntact(repeated, local);
      }

      // 情形三：只有 user-config（直接文件与 user-config 包裹），真实解析同样补空列表。
      final directUserConfig = jsonEncode(userConfigMap);
      final wrappedUserConfig = jsonEncode({
        'user-config': jsonEncode(userConfigMap),
      });
      for (final raw in [directUserConfig, wrappedUserConfig]) {
        final normalized = BackupData.parse(raw);
        expect(normalized['favorites'], isEmpty);
        expect(normalized['history'], isEmpty);
        expect(normalized['searchHistory'], isEmpty);
        expect(normalized['driveAccounts'], isEmpty);

        final decision = decideBackupImport(
          rawBackupText: raw,
          overwriteConfirmed: true,
        );
        expect(decision.format, BackupImportFormat.winBoxUserConfig);
        for (final category in kBackupProtectedCategories) {
          final item = decision.byCategory(category);
          expect(item.presence, BackupFieldPresence.missing, reason: category);
          expect(item.action, BackupImportAction.keepLocal, reason: category);
        }
        final applied = applyBackupImportDecision(
          localData: local,
          decision: decision,
        );
        _expectIntact(applied, local);
        final repeated = applyBackupImportDecision(
          localData: applied,
          decision: decideBackupImport(
            rawBackupText: raw,
            overwriteConfirmed: true,
          ),
        );
        _expectIntact(repeated, local);
      }
    });

    test('C10 原生备份明确空列表：未确认保留本地，确认覆盖才清空对应项', () {
      final local = _localData();
      final rawAllEmpty = jsonEncode({
        'kind': 'kniephos-backup',
        'version': 1,
        'exportedAt': '2026-12-18T00:00:00',
        'profiles': <dynamic>[],
        'favorites': <dynamic>[],
        'history': <dynamic>[],
        'searchHistory': <dynamic>[],
        'driveAccounts': <dynamic>[],
      });
      final parsed = BackupData.parse(rawAllEmpty);
      expect(parsed['favorites'], isEmpty);
      expect(parsed['history'], isEmpty);
      expect(parsed['searchHistory'], isEmpty);
      expect(parsed['driveAccounts'], isEmpty);

      // 未确认覆盖：不清理本地。
      final unconfirmed = decideBackupImport(
        rawBackupText: rawAllEmpty,
        overwriteConfirmed: false,
      );
      expect(unconfirmed.format, BackupImportFormat.nativeMisa);
      for (final category in kBackupProtectedCategories) {
        final item = unconfirmed.byCategory(category);
        expect(item.presence, BackupFieldPresence.explicitEmpty);
        expect(item.action, BackupImportAction.needsConfirmation);
      }
      final kept = applyBackupImportDecision(
        localData: local,
        decision: unconfirmed,
      );
      _expectIntact(kept, local);

      // 明确确认覆盖：原生显式空列表语义保留 → 清空四类。
      final confirmed = decideBackupImport(
        rawBackupText: rawAllEmpty,
        overwriteConfirmed: true,
      );
      for (final category in kBackupProtectedCategories) {
        final item = confirmed.byCategory(category);
        expect(item.presence, BackupFieldPresence.explicitEmpty);
        expect(item.action, BackupImportAction.clearLocal);
      }
      final cleared = applyBackupImportDecision(
        localData: local,
        decision: confirmed,
      );
      for (final category in kBackupProtectedCategories) {
        expect(cleared[category], isEmpty, reason: category);
      }
      // 重复导入仍保持清空且结果一致。
      final clearedAgain = applyBackupImportDecision(
        localData: cleared,
        decision: decideBackupImport(
          rawBackupText: rawAllEmpty,
          overwriteConfirmed: true,
        ),
      );
      expect(clearedAgain, cleared);

      // 原生备份只有 favorites 显式为空，其余字段缺失：只清 favorites。
      final rawPartial = jsonEncode({
        'kind': 'kniephos-backup',
        'version': 1,
        'favorites': <dynamic>[],
      });
      final partialDecision = decideBackupImport(
        rawBackupText: rawPartial,
        overwriteConfirmed: true,
      );
      expect(
        partialDecision.byCategory('favorites').presence,
        BackupFieldPresence.explicitEmpty,
      );
      expect(
        partialDecision.byCategory('favorites').action,
        BackupImportAction.clearLocal,
      );
      for (final category in ['history', 'searchHistory', 'driveAccounts']) {
        expect(
          partialDecision.byCategory(category).presence,
          BackupFieldPresence.missing,
          reason: category,
        );
        expect(
          partialDecision.byCategory(category).action,
          BackupImportAction.keepLocal,
          reason: category,
        );
      }
      final partialApplied = applyBackupImportDecision(
        localData: local,
        decision: partialDecision,
      );
      expect(partialApplied['favorites'], isEmpty);
      for (final category in ['history', 'searchHistory', 'driveAccounts']) {
        expect(partialApplied[category], local[category], reason: category);
      }
    });

    test('C10 原生备份字段损坏时即使确认覆盖也拒绝清空或替换', () {
      final local = _localData();
      final rawCorrupted = jsonEncode({
        'kind': 'kniephos-backup',
        'version': 1,
        'favorites': 'not-a-list',
        'history': [123, 'bad'],
        'searchHistory': {'oops': true},
        'driveAccounts': [
          {'provider': ''},
        ],
      });
      // 真实解析函数不校验这些字段，原样返回；决策层必须识别损坏。
      final parsed = BackupData.parse(rawCorrupted);
      expect(parsed['favorites'], 'not-a-list');

      final decision = decideBackupImport(
        rawBackupText: rawCorrupted,
        overwriteConfirmed: true,
      );
      for (final category in kBackupProtectedCategories) {
        final item = decision.byCategory(category);
        expect(item.presence, BackupFieldPresence.corrupted, reason: category);
        expect(
          item.action,
          BackupImportAction.rejectCorrupted,
          reason: category,
        );
      }
      final applied = applyBackupImportDecision(
        localData: local,
        decision: decision,
      );
      _expectIntact(applied, local);
      final repeated = applyBackupImportDecision(
        localData: applied,
        decision: decideBackupImport(
          rawBackupText: rawCorrupted,
          overwriteConfirmed: true,
        ),
      );
      _expectIntact(repeated, local);
    });

    test('C10 Win-Box 有有效令牌且确认覆盖时只替换账号，个人数据仍保留', () {
      final local = _localData();
      final raw = jsonEncode({
        'kind': 'win-box-backup',
        'app': 'win-box',
        'settings': {
          'userConfig': jsonEncode({
            'sources': [_syntheticSource],
            'lives': <dynamic>[],
          }),
          'driveTokens': {'quark': 'synthetic-new-cookie'},
        },
      });
      final normalized = BackupData.parse(raw);
      final normalizedAccounts = normalized['driveAccounts'] as List;
      expect(normalizedAccounts.length, 1);
      expect(normalizedAccounts.single['provider'], 'quark');
      expect(normalizedAccounts.single['cookie'], 'synthetic-new-cookie');
      // 旧解析仍为其它三类补空列表。
      expect(normalized['favorites'], isEmpty);
      expect(normalized['history'], isEmpty);
      expect(normalized['searchHistory'], isEmpty);

      final decision = decideBackupImport(
        rawBackupText: raw,
        overwriteConfirmed: true,
      );
      expect(
        decision.byCategory('driveAccounts').presence,
        BackupFieldPresence.present,
      );
      expect(
        decision.byCategory('driveAccounts').action,
        BackupImportAction.replaceWithImported,
      );
      for (final category in ['favorites', 'history', 'searchHistory']) {
        expect(
          decision.byCategory(category).presence,
          BackupFieldPresence.missing,
          reason: category,
        );
        expect(
          decision.byCategory(category).action,
          BackupImportAction.keepLocal,
          reason: category,
        );
      }
      final applied = applyBackupImportDecision(
        localData: local,
        decision: decision,
      );
      expect(applied['driveAccounts'], [
        {'provider': 'quark', 'cookie': 'synthetic-new-cookie'},
      ]);
      for (final category in ['favorites', 'history', 'searchHistory']) {
        expect(applied[category], local[category], reason: category);
      }
      // 再重复导入一致。
      final repeated = applyBackupImportDecision(
        localData: applied,
        decision: decideBackupImport(
          rawBackupText: raw,
          overwriteConfirmed: true,
        ),
      );
      expect(repeated, applied);

      // 未确认时不替换账号。
      final unconfirmed = decideBackupImport(
        rawBackupText: raw,
        overwriteConfirmed: false,
      );
      expect(
        unconfirmed.byCategory('driveAccounts').action,
        BackupImportAction.needsConfirmation,
      );
      final kept = applyBackupImportDecision(
        localData: local,
        decision: unconfirmed,
      );
      _expectIntact(kept, local);
    });
  });
}
