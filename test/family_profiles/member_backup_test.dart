// 成员个人备份：白名单、版本/错成员拒绝、旧格式迁移、去重、真实文件读回与预览。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/follow_center/follow_book.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/sync/history_sync.dart';
import 'package:kniephos/services/viewer/member_backup_service.dart';
import 'package:kniephos/ui/widgets/family_profiles/family_profiles.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FailingStore extends LocalStore {
  _FailingStore(super.prefs);

  @override
  Future<bool> writeHistoryRawForViewer(
    ViewerId viewer,
    List<HistoryItem> items,
  ) async => false;
}

MemberBackupDocument _doc({
  String memberId = 'c',
  List<Map<String, dynamic>>? favorites,
  List<Map<String, dynamic>>? history,
  List<Map<String, dynamic>>? events,
}) => MemberBackupDocument(
  memberId: memberId,
  exportedAtMs: 1700000000000,
  favorites:
      favorites ??
      [
        {
          'key': 'siteA|X',
          'vodId': 'X',
          'name': '合成剧',
          'sourceKey': 'siteA',
          'createdAtMs': 1,
          'updatedAtMs': 2,
        },
      ],
  history:
      history ??
      [
        {'key': 'siteA|X', 'name': '合成剧', 'positionMs': 1000, 'updatedAtMs': 2},
      ],
  deletedHistory: [
    {'key': 'siteA|Y', 'deletedAtMs': 3},
  ],
  episodeStates: [
    {
      'key': 'siteA|X|S1E1',
      'workId': 'X',
      'episodeId': 'S1E1',
      'watched': true,
      'positionMs': 1000,
      'updatedAtMs': 2,
    },
  ],
  bookmarks: [
    {'workId': 'X', 'episodeId': 'S1E1', 'positionMs': 500, 'createdAtMs': 4},
  ],
  followBook: {'works': <String>[], 'groups': <String>[]},
  viewingEvents:
      events ??
      [
        {
          'id': 'v1',
          'memberId': memberId,
          'profileId': 'p1',
          'workId': 'X',
          'episodeId': 'S1E1',
          'sessionId': 's1',
          'startedAtMs': 1700000000000,
          'endedAtMs': 1700000010000,
          'activeMs': 10000,
          'utcOffsetMinutes': 480,
          'source': 'player',
          'incognito': false,
        },
      ],
);

class _FileMemberStore {
  _FileMemberStore(this.dir);

  final Directory dir;
  final Map<String, Map<String, List<Map<String, dynamic>>>> data = {};

  File _file(String memberId) => File('${dir.path}/$memberId.json');

  Future<void> write(MemberBackupDocument doc) async {
    await _file(doc.memberId).writeAsString(jsonEncode(doc.toJson()));
  }

  Future<MemberBackupDocument?> read(String memberId) async {
    final file = _file(memberId);
    if (!await file.exists()) return null;
    final result = MemberBackupDocument.parse(
      jsonDecode(await file.readAsString()),
      expectedMemberId: memberId,
    );
    return result.document;
  }

  Future<void> apply(MemberBackupDocument doc, {bool fail = false}) async {
    if (fail) throw StateError('injected-write-failure');
    final next = doc.deduped();
    final bucket = data.putIfAbsent(
      doc.memberId,
      () => <String, List<Map<String, dynamic>>>{},
    );
    void merge(
      String list,
      List<Map<String, dynamic>> incoming,
      String Function(Map<String, dynamic>) keyOf,
    ) {
      final current = bucket.putIfAbsent(list, () => <Map<String, dynamic>>[]);
      final byKey = <String, Map<String, dynamic>>{
        for (final item in current) keyOf(item): item,
      };
      for (final item in incoming) {
        byKey[keyOf(item)] = item;
      }
      bucket[list] = byKey.values.toList(growable: false);
    }

    merge('favorites', next.favorites, (item) => '${item['key']}');
    merge('history', next.history, (item) => '${item['key']}');
    merge('episodeStates', next.episodeStates, (item) => '${item['key']}');
    merge(
      'bookmarks',
      next.bookmarks,
      (item) =>
          '${item['workId']}|${item['episodeId']}|'
          '${item['positionMs']}',
    );
    merge('viewingEvents', next.viewingEvents, (item) => '${item['id']}');
  }

  int count(String memberId, String list) => data[memberId]?[list]?.length ?? 0;
}

void main() {
  group('MemberBackupDocument', () {
    test('完整往返与预览计数', () {
      final doc = _doc();
      final parsed = MemberBackupDocument.parse(
        jsonDecode(jsonEncode(doc.toJson())),
        expectedMemberId: 'c',
      );
      expect(parsed.ok, isTrue);
      expect(parsed.recoveredLegacy, isFalse);
      final back = parsed.document!;
      expect(back.favorites, hasLength(1));
      expect(back.history, hasLength(1));
      expect(back.deletedHistory, hasLength(1));
      expect(back.episodeStates, hasLength(1));
      expect(back.bookmarks, hasLength(1));
      expect(back.viewingEvents, hasLength(1));
      final preview = back.preview();
      expect(preview.favorites, 1);
      expect(preview.viewingEvents, 1);
      expect(preview.categories.map((c) => c.label), contains('逐集状态'));
      expect(preview.notes.join(), contains('不会自动授权系统通知'));
    });

    test('错成员、未知版本、损坏与受保护字段拒绝', () {
      expect(
        MemberBackupDocument.parse(
          _doc().toJson(),
          expectedMemberId: 'other',
        ).reason,
        contains('成员'),
      );
      final versioned = _doc().toJson()..['version'] = 99;
      expect(
        MemberBackupDocument.parse(versioned, expectedMemberId: 'c').ok,
        isFalse,
      );
      expect(
        MemberBackupDocument.parse('not-a-map', expectedMemberId: 'c').ok,
        isFalse,
      );
      final withToken = _doc().toJson();
      (withToken['lists'] as Map)['favorites'] = [
        {'key': 'siteA|X', 'name': '合成剧', 'token': 'secret'},
      ];
      expect(
        MemberBackupDocument.parse(withToken, expectedMemberId: 'c').reason,
        contains('受保护'),
      );
      final otherMemberEvent = _doc(
        events: [
          {
            'id': 'v1',
            'memberId': 'other',
            'profileId': 'p1',
            'workId': 'X',
            'startedAtMs': 1700000000000,
            'endedAtMs': 1700000010000,
            'activeMs': 10000,
            'utcOffsetMinutes': 480,
            'source': 'player',
            'incognito': false,
          },
        ],
      ).toJson();
      expect(
        MemberBackupDocument.parse(
          otherMemberEvent,
          expectedMemberId: 'c',
        ).reason,
        contains('其他成员'),
      );
      final extraTop = _doc().toJson()..['downloads'] = <String>[];
      expect(
        MemberBackupDocument.parse(extraTop, expectedMemberId: 'c').ok,
        isFalse,
      );
    });

    test('旧格式升级两次结果一致', () {
      final legacy = {
        'memberId': 'c',
        'exportedAtMs': 1,
        'favorites': [
          {'key': 'siteA|X', 'vodId': 'X', 'name': '合成剧'},
        ],
        'history': [
          {'key': 'siteA|X', 'name': '合成剧', 'positionMs': 1},
        ],
      };
      final first = MemberBackupDocument.parse(legacy, expectedMemberId: 'c');
      expect(first.ok, isTrue);
      expect(first.recoveredLegacy, isTrue);
      final second = MemberBackupDocument.parse(
        first.document!.toJson(),
        expectedMemberId: 'c',
      );
      expect(second.ok, isTrue);
      expect(second.recoveredLegacy, isFalse);
      expect(second.document!.favorites, hasLength(1));
      expect(second.document!.history, hasLength(1));
    });

    test('导入去重不重复计数', () {
      final doc = _doc(
        favorites: [
          {'key': 'siteA|X', 'name': '旧'},
          {'key': 'siteA|X', 'name': '新'},
        ],
        history: [
          {'key': 'siteA|X', 'name': '旧'},
          {'key': 'siteA|X', 'name': '新'},
        ],
        events: [
          {
            'id': 'v1',
            'memberId': 'c',
            'profileId': 'p1',
            'workId': 'X',
            'startedAtMs': 1700000000000,
            'endedAtMs': 1700000010000,
            'activeMs': 10000,
            'utcOffsetMinutes': 480,
            'source': 'player',
            'incognito': false,
          },
          {
            'id': 'v1',
            'memberId': 'c',
            'profileId': 'p1',
            'workId': 'X',
            'startedAtMs': 1700000000000,
            'endedAtMs': 1700000010000,
            'activeMs': 10000,
            'utcOffsetMinutes': 480,
            'source': 'player',
            'incognito': false,
          },
        ],
      );
      final deduped = doc.deduped();
      expect(deduped.favorites, hasLength(1));
      expect(deduped.history, hasLength(1));
      expect(deduped.viewingEvents, hasLength(1));
      // 后写入的同键条目保留。
      expect(deduped.favorites.single['name'], '新');
    });
  });

  group('隔离文件恢复', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('misatv-member-backup-');
    });
    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    test('导出非当前成员、写出文件、新建存储读回并逐键比对', () async {
      final source = _FileMemberStore(dir);
      final doc = _doc(memberId: 'c');
      await source.write(doc);
      await source.apply(doc);
      await source.apply(_doc(memberId: 'a'));

      final restored = _FileMemberStore(dir);
      final readBack = await restored.read('c');
      expect(readBack, isNotNull);
      await restored.apply(readBack!);
      expect(restored.count('c', 'favorites'), 1);
      expect(restored.count('c', 'history'), 1);
      expect(restored.count('c', 'episodeStates'), 1);
      expect(restored.count('c', 'bookmarks'), 1);
      expect(restored.count('c', 'viewingEvents'), 1);
      expect(restored.count('a', 'favorites'), 0, reason: '新建存储只恢复所选成员');
      expect(source.count('a', 'favorites'), 1, reason: '其他成员独立');
      expect(restored.count('c', 'favorites'), source.count('c', 'favorites'));
    });

    test('重复导入、删后恢复与故障注入不留下半写', () async {
      final store = _FileMemberStore(dir);
      await store.write(_doc());
      await store.apply(_doc());
      await store.apply(_doc());
      expect(store.count('c', 'favorites'), 1);
      expect(store.count('c', 'viewingEvents'), 1);

      final before = Map<String, int>.from({
        'favorites': store.count('c', 'favorites'),
        'history': store.count('c', 'history'),
      });
      try {
        await store.apply(_doc(), fail: true);
      } catch (_) {
        // 故障注入后原数据保持不变。
      }
      expect(store.count('c', 'favorites'), before['favorites']);
      expect(store.count('c', 'history'), before['history']);

      store.data.remove('c');
      expect(store.count('c', 'favorites'), 0);
      await store.apply(_doc());
      expect(store.count('c', 'favorites'), 1);
    });
  });

  group('FamilyMemberBackupPreviewPanel', () {
    Widget wrap(Widget child) => MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

    testWidgets('旧进度包文案与确认结果', (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        wrap(
          FamilyMemberBackupPreviewPanel(
            preview: _doc().preview(),
            importing: true,
            legacyProgressBundle: true,
            tv: false,
            onConfirm: () async {
              calls++;
              return false;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('不是完整个人备份'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const Key('family-member-backup-confirm')),
      );
      await tester.tap(find.byKey(const Key('family-member-backup-confirm')));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.text('未执行：已取消或校验未通过。'), findsOneWidget);
      expect(find.textContaining('已提交给主程序'), findsNothing);
    });
  });

  group('成员备份服务：删除版本、清空与订阅归属', () {
    const ViewerId target = ViewerId('viewer-c');
    const ViewerId other = ViewerId('viewer-d');
    const String subA = 'subA';
    const String subB = 'subB';
    late SharedPreferences prefs;
    late LocalStore store;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      prefs = await SharedPreferences.getInstance();
      store = LocalStore(prefs);
    });

    HistoryItem historyItem(String key, int at, {String name = '合成剧'}) =>
        HistoryItem(
          key: key,
          name: name,
          updatedAt: at,
          sourceKey: 's',
          vodId: key.split('|').last,
        );

    String version(int at, String eventId) =>
        HistorySyncVersion.of(updatedAt: at, eventId: eventId);

    Future<void> writeHistory(List<HistoryItem> items) =>
        store.writeHistoryRawForViewer(target, items);

    Future<void> writeTombs(HistoryTombstones tombstones) =>
        store.writeHistoryTombstonesRawForViewer(target, tombstones);

    FollowBook readBook(ViewerId viewer, String slot) {
      final raw = store.readFollowBooksDocRawForViewer(viewer);
      expect(raw, isNotNull);
      final doc = jsonDecode(raw!) as Map<String, dynamic>;
      return FollowBook.fromJson(
        jsonDecode(doc[slot] as String) as Map<String, dynamic>,
      );
    }

    test('单删、清空与重播后恢复旧包按版本收敛', () async {
      await writeHistory([historyItem('s|1', 1000), historyItem('s|2', 2000)]);
      final service = MemberBackupService(store, subscriptionId: subA);
      final oldPackage = service.build(target, nowMs: 3000);

      // 单删 s|2（版本晚于导出）。
      await writeHistory([historyItem('s|1', 1000)]);
      await writeTombs(
        HistoryTombstones(deletedVersions: {'s|2': version(3000, 'zz:1')}),
      );
      var result = await service.restore(oldPackage, target: target);
      expect(result.ok, isTrue);
      expect(
        store.loadHistoryForViewer(target).map((item) => item.key),
        <String>['s|1'],
      );
      expect(
        store.loadHistoryTombstonesForViewer(target).deletedVersions['s|2'],
        version(3000, 'zz:1'),
      );

      // 清空后恢复旧包：零条，清空版本不得被旧包抹掉。
      await writeHistory(<HistoryItem>[]);
      await writeTombs(HistoryTombstones(clearVersion: version(4000, 'zz:2')));
      result = await service.restore(oldPackage, target: target);
      expect(result.ok, isTrue);
      expect(store.loadHistoryForViewer(target), isEmpty);
      expect(
        store.loadHistoryTombstonesForViewer(target).clearVersion,
        version(4000, 'zz:2'),
      );

      // 重新播放 s|1（5000）后再次恢复旧包：保留新记录。
      await writeHistory([historyItem('s|1', 5000)]);
      result = await service.restore(oldPackage, target: target);
      expect(result.history, 1);
      expect(store.loadHistoryForViewer(target).single.updatedAt, 5000);
    });

    test('新包删除信息进干净库后再导入旧包不复活', () async {
      await writeHistory([historyItem('s|1', 1000), historyItem('s|2', 2000)]);
      final service = MemberBackupService(store, subscriptionId: subA);
      final oldPackage = service.build(target, nowMs: 3000);

      await writeHistory([historyItem('s|1', 1000)]);
      await writeTombs(
        HistoryTombstones(deletedVersions: {'s|2': version(3000, 'zz:3')}),
      );
      final newPackage = service.build(target, nowMs: 4000);
      expect(
        newPackage.deletedHistory.single['deletedVersion'],
        version(3000, 'zz:3'),
      );

      await writeHistory(<HistoryItem>[]);
      await writeTombs(HistoryTombstones.empty);
      var result = await service.restore(newPackage, target: target);
      expect(result.ok, isTrue);
      expect(result.history, 1);
      expect(
        store.loadHistoryTombstonesForViewer(target).deletedVersions['s|2'],
        version(3000, 'zz:3'),
      );

      result = await service.restore(oldPackage, target: target);
      expect(result.ok, isTrue);
      expect(
        store.loadHistoryForViewer(target).map((item) => item.key),
        <String>['s|1'],
      );
      expect(
        store
            .loadHistoryTombstonesForViewer(target)
            .deletedVersions
            .containsKey('s|2'),
        isTrue,
      );
    });

    test('同毫秒删除按事件序号生效，下一毫秒更新可覆盖', () async {
      final service = MemberBackupService(store, subscriptionId: subA);
      final sameMsDelete = MemberBackupDocument(
        memberId: target.value,
        exportedAtMs: 2000,
        favorites: const [],
        history: [
          {
            'key': 's|1',
            'name': '旧',
            'updatedAtMs': 1000,
            'version': version(1000, 'aa:1'),
          },
        ],
        deletedHistory: [
          {'key': 's|1', 'deletedVersion': version(1000, 'zz:9')},
        ],
        episodeStates: const [],
        bookmarks: const [],
      );
      var result = await service.restore(sameMsDelete, target: target);
      expect(result.ok, isTrue);
      expect(store.loadHistoryForViewer(target), isEmpty);
      expect(
        store.loadHistoryTombstonesForViewer(target).deletedVersions['s|1'],
        version(1000, 'zz:9'),
      );

      final nextMs = MemberBackupDocument(
        memberId: target.value,
        exportedAtMs: 3000,
        favorites: const [],
        history: [
          {
            'key': 's|1',
            'name': '新',
            'updatedAtMs': 1001,
            'version': version(1001, 'aa:2'),
          },
        ],
        deletedHistory: [
          {'key': 's|1', 'deletedVersion': version(1000, 'zz:9')},
        ],
        episodeStates: const [],
        bookmarks: const [],
      );
      result = await service.restore(nextMs, target: target);
      expect(result.ok, isTrue);
      expect(store.loadHistoryForViewer(target).single.updatedAt, 1001);
    });

    test('追剧分组回到导出订阅，不写当前订阅', () async {
      final bookA = FollowBook.empty().createGroup(id: 'ga', name: 'A组', at: 1);
      final bookB = FollowBook.empty().createGroup(id: 'gb', name: 'B组', at: 2);
      final bookD = FollowBook.empty().createGroup(id: 'gd', name: 'D组', at: 3);
      await store.writeFollowBookRawForViewer(
        target,
        subA,
        jsonEncode(bookA.toJson()),
      );
      await store.writeFollowBookRawForViewer(
        target,
        subB,
        jsonEncode(bookB.toJson()),
      );
      await store.writeFollowBookRawForViewer(
        other,
        subA,
        jsonEncode(bookD.toJson()),
      );

      final exporter = MemberBackupService(store, subscriptionId: subA);
      final doc = exporter.build(target, nowMs: 10);
      expect(doc.subscriptionId, subA);
      expect(doc.followBook, isNotNull);

      // 本地 A 组被改名，活动订阅切到 B 后再恢复。
      await store.writeFollowBookRawForViewer(
        target,
        subA,
        jsonEncode(
          FollowBook.empty()
              .createGroup(id: 'ga2', name: 'A2组', at: 4)
              .toJson(),
        ),
      );
      final restorer = MemberBackupService(store, subscriptionId: subB);
      final result = await restorer.restore(doc, target: target);
      expect(result.ok, isTrue);
      expect(result.followRestored, isTrue);

      final restoredA = readBook(target, subA);
      expect(
        restoredA.groups.map((group) => group.name),
        containsAll(<String>['A组', 'A2组']),
      );
      final untouchedB = readBook(target, subB);
      expect(untouchedB.groups.single.name, 'B组');
      final untouchedD = readBook(other, subA);
      expect(untouchedD.groups.single.name, 'D组');
    });

    test('旧包缺订阅归属时跳过分组，不套用当前订阅', () async {
      final book = FollowBook.empty().createGroup(id: 'ga', name: 'A组', at: 1);
      await store.writeFollowBookRawForViewer(
        target,
        subA,
        jsonEncode(book.toJson()),
      );
      final doc = MemberBackupService(
        store,
        subscriptionId: subA,
      ).build(target, nowMs: 2);
      final map = doc.toJson()
        ..['version'] = 1
        ..remove('subscriptionId')
        ..remove('historyClearVersion');
      final parsed = MemberBackupDocument.parse(
        map,
        expectedMemberId: target.value,
      );
      expect(parsed.ok, isTrue);
      final before = store.readFollowBooksDocRawForViewer(target);
      final result = await MemberBackupService(
        store,
        subscriptionId: subB,
      ).restore(parsed.document!, target: target);
      expect(result.ok, isTrue);
      expect(result.followRestored, isFalse);
      expect(result.followSkipped, isTrue);
      expect(store.readFollowBooksDocRawForViewer(target), before);
    });

    test('旧包删除版本丢失时跳过并避免同键复活', () async {
      final v1 = <String, dynamic>{
        'format': kMemberBackupFormat,
        'version': 1,
        'memberId': target.value,
        'exportedAtMs': 1,
        'lists': {
          'history': [
            {'key': 's|1', 'name': '一', 'updatedAtMs': 1000},
            {'key': 's|2', 'name': '二', 'updatedAtMs': 2000},
          ],
          'deletedHistory': [
            {'key': 's|2', 'deletedAtMs': 0},
          ],
        },
      };
      final parsed = MemberBackupDocument.parse(
        v1,
        expectedMemberId: target.value,
      );
      expect(parsed.ok, isTrue);
      expect(parsed.document!.preview().deletionVersionsMissing, 1);
      final result = await MemberBackupService(store)
          .restore(parsed.document!, target: target);
      expect(result.ok, isTrue);
      expect(result.deletionsSkipped, 1);
      expect(
        store.loadHistoryForViewer(target).map((item) => item.key),
        <String>['s|1'],
      );
    });

    test('写入失败整批回滚，其他成员不受影响', () async {
      await writeHistory([historyItem('s|1', 1000)]);
      await store.writeFavoritesForViewer(other, <FavoriteItem>[
        FavoriteItem(
          key: 'o|1',
          name: '他人收藏',
          createdAt: 1,
          updatedAt: 1,
          vodId: '1',
        ),
      ]);
      final doc = MemberBackupDocument(
        memberId: target.value,
        exportedAtMs: 2000,
        favorites: [
          {'key': 's|9', 'name': '备份收藏', 'vodId': '9'},
        ],
        history: [
          {'key': 's|2', 'name': '备份历史', 'updatedAtMs': 2000},
        ],
        deletedHistory: const [],
        episodeStates: const [],
        bookmarks: const [],
      );
      final failing = _FailingStore(prefs);
      final result = await MemberBackupService(failing)
          .restore(doc, target: target);
      expect(result.ok, isFalse);
      expect(result.reason, contains('已回滚'));
      expect(
        failing.loadHistoryForViewer(target).map((item) => item.key),
        <String>['s|1'],
      );
      expect(failing.loadFavoritesForViewer(target), isEmpty);
      expect(failing.loadFavoritesForViewer(other).single.key, 'o|1');
    });

    test('真实文件写出读回与重复导入', () async {
      await writeHistory([historyItem('s|1', 1000)]);
      await store.writeFavoritesForViewer(target, <FavoriteItem>[
        FavoriteItem(
          key: 's|1',
          name: '合成剧',
          createdAt: 1,
          updatedAt: 1000,
          vodId: '1',
        ),
      ]);
      final service = MemberBackupService(store, subscriptionId: subA);
      final doc = service.build(target, nowMs: 2000);
      final dir = await Directory.systemTemp.createTemp('misatv-05-backup-');
      try {
        final file = File('${dir.path}/member.json');
        await file.writeAsString(jsonEncode(doc.toJson()));
        final parsed = MemberBackupDocument.parse(
          jsonDecode(await file.readAsString()),
          expectedMemberId: target.value,
        );
        expect(parsed.ok, isTrue);
        await writeHistory(<HistoryItem>[]);
        await writeTombs(HistoryTombstones.empty);
        await store.writeFavoritesForViewer(target, <FavoriteItem>[]);
        var result = await service.restore(parsed.document!, target: target);
        expect(result.ok, isTrue);
        result = await service.restore(parsed.document!, target: target);
        expect(result.ok, isTrue);
        expect(store.loadHistoryForViewer(target), hasLength(1));
        expect(store.loadFavoritesForViewer(target), hasLength(1));
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('备份文本不含媒体路径、凭据或临时地址', () {
      final raw = jsonEncode(_doc().toJson());
      expect(raw, isNot(contains('password')));
      expect(raw, isNot(contains('token')));
      expect(raw, isNot(contains('playUrl')));
      expect(raw, isNot(contains('C:\\\\')));
      expect(raw, isNot(contains('http://')));
      expect(raw, isNot(contains('https://')));
    });

    test('媒体库索引、服务器令牌与同步队列不进入备份，恢复也不改动它们', () async {
      final target = ViewerId('c');
      final indexRaw = jsonEncode({
        'schemaVersion': 2,
        'libraryId': 'local',
        'entries': [
          {
            'resourceRef': 'r1',
            'fileKey': 'root|Dune.mkv',
            'rootKey': 'root',
            'path': 'C:/Users/me/Videos/Dune.mkv',
            'workId': 'library:local:w1',
            'versionId': 'v1',
          },
        ],
        'corrections': <Object>[],
        'aliases': <String, String>{},
        'updatedAtMs': 1,
      });
      await store.writeRawMeta('kniephos.mediaLibrary.index.local', indexRaw);
      await store.writeRawMeta(
        'kniephos.mediaServer.sync.document',
        jsonEncode({
          'schemaVersion': 1,
          'queues': [
            {
              'binding': {
                'bindingId': 'bind-1',
                'memberId': target.value,
                'serverId': 'server-1',
                'serverUserId': 'u1',
              },
              'enabled': true,
              'pending': <Object>[],
              'delivered': <Object>[],
            },
          ],
          'statuses': <Object>[],
          'pulled': <Object>[],
        }),
      );
      await prefs.setString(
        'kniephos.mediaServers',
        jsonEncode([
          {
            'id': 'server-1',
            'kind': 'jellyfin',
            'name': '家里',
            'baseUrl': 'http://192.168.1.5:8096',
            'apiKey': 'secret-token',
            'userId': 'u1',
          },
        ]),
      );

      final service = MemberBackupService(store);
      final doc = service.build(target, nowMs: 1000);
      final raw = jsonEncode(doc.toJson());
      expect(raw, isNot(contains('C:/')));
      expect(raw, isNot(contains('Videos')));
      expect(raw, isNot(contains('secret-token')));
      expect(raw, isNot(contains('192.168.1.5')));
      expect(raw, isNot(contains('mediaLibrary.index')));
      expect(raw, isNot(contains('mediaServer.sync')));

      final result = await service.restore(doc, target: target);
      expect(result.ok, isTrue);
      expect(store.readRawMeta('kniephos.mediaLibrary.index.local'), indexRaw);
      expect(
        prefs.getString('kniephos.mediaServers'),
        contains('secret-token'),
      );
      expect(
        store.readRawMeta('kniephos.mediaServer.sync.document'),
        contains('bind-1'),
      );
    });
  });
}
