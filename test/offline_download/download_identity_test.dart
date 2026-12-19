import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/video_download.dart';
import 'package:kniephos/models/video_download_record.dart';
import 'package:kniephos/services/download/download_identity.dart';

VideoDownloadRecord _record({
  String id = 'r1',
  String memberId = '',
  DownloadOwnership? ownership,
  String workId = '',
  String episodeToken = '',
  String? versionId,
  DownloadResourceKind kind = DownloadResourceKind.offlineCopy,
  DownloadVerification verification = DownloadVerification.unverified,
  String filePath = '',
  String url = 'https://a.example.com/x.mp4',
  bool persistSource = true,
  int schemaVersion = 2,
}) => VideoDownloadRecord(
  id: id,
  title: '剧集 $id',
  url: url,
  sourceUrl: url,
  memberId: memberId,
  ownership:
      ownership ??
      (memberId.isEmpty
          ? DownloadOwnership.legacyUnowned
          : DownloadOwnership.member),
  scopeKind: 'subscription',
  subscriptionId: 'sub1',
  workId: workId,
  episodeToken: episodeToken,
  versionId: versionId,
  resourceKind: kind,
  verification: verification,
  filePath: filePath,
  persistSource: persistSource,
  schemaVersion: schemaVersion,
);

void main() {
  group('可信剧集 token', () {
    test('接受 S-E17 / S2-E1 / SP1:- / D20261218', () {
      expect(isTrustedEpisodeToken('S-E17'), isTrue);
      expect(isTrustedEpisodeToken('S2-E1'), isTrue);
      expect(isTrustedEpisodeToken('SP1:-'), isTrue);
      expect(isTrustedEpisodeToken('D20261218'), isTrue);
    });

    test('拒绝 IDX 下标、空串与标题/路径', () {
      expect(isTrustedEpisodeToken('IDX17'), isFalse);
      expect(isTrustedEpisodeToken('IDX:17'), isFalse);
      expect(isTrustedEpisodeToken(''), isFalse);
      expect(isTrustedEpisodeToken('第17集'), isFalse);
      expect(isTrustedEpisodeToken('S-E'), isFalse);
      expect(isTrustedEpisodeToken('/path/S-E17.mp4'), isFalse);
    });
  });

  group('下载请求身份校验', () {
    const valid = DownloadRequestIdentity(
      memberId: 'm1',
      scopeKind: 'subscription',
      subscriptionId: 'sub1',
      workId: 'sourceA|vod123',
      episodeToken: 'S-E17',
      versionId: 'v1',
    );

    test('合法身份通过', () {
      expect(valid.validate(), isNull);
    });

    test('缺成员 / 范围非法 / 订阅缺范围 / 媒体库缺范围 / 身份不可信均拒绝', () {
      expect(
        const DownloadRequestIdentity(
          memberId: '',
          scopeKind: 'subscription',
          subscriptionId: 'sub1',
          workId: 'sourceA|vod123',
          episodeToken: 'S-E17',
        ).validate(),
        isNotNull,
      );
      expect(
        const DownloadRequestIdentity(
          memberId: 'm1',
          scopeKind: 'unknown',
          workId: 'w',
          episodeToken: 'S-E1',
        ).validate(),
        isNotNull,
      );
      expect(
        const DownloadRequestIdentity(
          memberId: 'm1',
          scopeKind: 'subscription',
          workId: 'sourceA|vod123',
          episodeToken: 'S-E1',
        ).validate(),
        isNotNull,
      );
      expect(
        const DownloadRequestIdentity(
          memberId: 'm1',
          scopeKind: 'mediaLibrary',
          workId: 'library:l1:w1',
          episodeToken: 'S-E1',
        ).validate(),
        isNotNull,
      );
      expect(
        const DownloadRequestIdentity(
          memberId: 'm1',
          scopeKind: 'subscription',
          subscriptionId: 'sub1',
          workId: 'sourceA|vod123',
          episodeToken: 'IDX17',
        ).validate(),
        isNotNull,
      );
      expect(
        const DownloadRequestIdentity(
          memberId: 'm1',
          scopeKind: 'mediaServer',
          mediaScopeId: 'srv1',
          workId: 'server:s1:item1',
          episodeToken: 'S-E1',
        ).validate(),
        isNull,
      );
      expect(
        const DownloadRequestIdentity(
          memberId: 'm1',
          scopeKind: 'mediaLibrary',
          mediaScopeId: 'lib1',
          workId: 'library:lib1:w1',
          episodeToken: 'S-E1',
        ).validate(),
        isNull,
      );
    });
  });

  group('旧记录迁移', () {
    test('旧记录补齐版本与归属，不复制任务、不删文件、保持字段', () {
      final legacy = _record(
        id: 'old1',
        memberId: '',
        ownership: DownloadOwnership.legacyUnowned,
        schemaVersion: 1,
        persistSource: true,
        filePath: '/tmp/a.mp4',
      );
      legacy.headers['Referer'] = 'https://a.example.com';
      final first = migrateLegacyDownloadRecords([legacy]);
      expect(first.migratedCount, 1);
      expect(first.unownedCount, 1);
      expect(first.changed, isTrue);
      expect(first.records.length, 1);
      expect(identical(first.records.single, legacy), isTrue);
      expect(legacy.schemaVersion, 2);
      expect(legacy.ownership, DownloadOwnership.legacyUnowned);
      expect(legacy.persistSource, isTrue);
      expect(legacy.filePath, '/tmp/a.mp4');
      expect(legacy.headers['Referer'], 'https://a.example.com');

      // 重复迁移幂等：不新增/删除记录、不再改动、不改 id。
      final second = migrateLegacyDownloadRecords(first.records);
      expect(second.migratedCount, 0);
      expect(second.changed, isFalse);
      expect(second.records.length, 1);
      expect(second.records.single.id, 'old1');
    });

    test('带成员 id 的旧记录转为有归属；新格式记录保持不变', () {
      final withMember = _record(
        id: 'old2',
        memberId: 'm1',
        ownership: DownloadOwnership.legacyUnowned,
        schemaVersion: 1,
      );
      final migrated = migrateLegacyDownloadRecords([withMember]);
      expect(migrated.records.single.ownership, DownloadOwnership.member);
      expect(migrated.records.single.memberId, 'm1');
      expect(migrated.unownedCount, 0);

      final current = _record(
        id: 'new1',
        memberId: 'm2',
        workId: 'sourceA|vod1',
        episodeToken: 'S-E1',
      );
      final again = migrateLegacyDownloadRecords([current]);
      expect(again.changed, isFalse);
      expect(again.migratedCount, 0);
      expect(again.records.single.id, 'new1');
    });
  });

  group('成员可见性与去重键', () {
    final records = [
      _record(id: 'a', memberId: 'm1', workId: 's|1', episodeToken: 'S-E1'),
      _record(id: 'b', memberId: 'm2', workId: 's|2', episodeToken: 'S-E2'),
      _record(id: 'old', memberId: '', workId: '', episodeToken: ''),
    ];

    test('只显示当前成员的任务；儿童看不到未归属旧任务', () {
      final m1 = visibleDownloadRecords(
        records,
        memberId: 'm1',
        isChild: false,
        allowUnowned: true,
      );
      expect(m1.owned.map((r) => r.id), ['a']);
      expect(m1.legacyUnowned.map((r) => r.id), ['old']);

      final child = visibleDownloadRecords(
        records,
        memberId: 'm1',
        isChild: true,
        allowUnowned: true,
      );
      expect(child.owned.map((r) => r.id), ['a']);
      expect(child.legacyUnowned, isEmpty);

      final noUnowned = visibleDownloadRecords(
        records,
        memberId: 'm1',
        isChild: false,
      );
      expect(noUnowned.legacyUnowned, isEmpty);
    });

    test('异步完成时复核当前成员', () {
      final owned = records[0];
      expect(
        recordVisibleToMember(owned, activeMemberId: 'm1', isChild: true),
        isTrue,
      );
      expect(
        recordVisibleToMember(owned, activeMemberId: 'm2', isChild: false),
        isFalse,
      );
      final old = records[2];
      expect(
        recordVisibleToMember(
          old,
          activeMemberId: 'm1',
          isChild: false,
          allowUnowned: true,
        ),
        isTrue,
      );
      expect(
        recordVisibleToMember(
          old,
          activeMemberId: 'm1',
          isChild: true,
          allowUnowned: true,
        ),
        isFalse,
      );
    });

    test('identityKey 区分成员/范围/作品/集/版本，不依赖标题或地址', () {
      final base = _record(
        id: 'k1',
        memberId: 'm1',
        workId: 's|1',
        episodeToken: 'S-E17',
        versionId: 'v1',
      );
      final same = _record(
        id: 'k2',
        memberId: 'm1',
        workId: 's|1',
        episodeToken: 'S-E17',
        versionId: 'v1',
        url: 'https://other.example.com/y.m3u8',
      );
      expect(base.identityKey, same.identityKey);
      expect(base.identityKey, contains('m1|subscription|sub1'));
      expect(base.identityKey, contains('s|1|S-E17|v1'));

      final otherMember = _record(
        id: 'k3',
        memberId: 'm2',
        workId: 's|1',
        episodeToken: 'S-E17',
        versionId: 'v1',
      );
      expect(otherMember.identityKey, isNot(base.identityKey));
      final otherEpisode = _record(
        id: 'k4',
        memberId: 'm1',
        workId: 's|1',
        episodeToken: 'S-E18',
        versionId: 'v1',
      );
      expect(otherEpisode.identityKey, isNot(base.identityKey));
      final otherVersion = _record(
        id: 'k5',
        memberId: 'm1',
        workId: 's|1',
        episodeToken: 'S-E17',
        versionId: 'v2',
      );
      expect(otherVersion.identityKey, isNot(base.identityKey));
      final unowned = _record(
        id: 'k6',
        memberId: '',
        workId: '',
        episodeToken: '',
      );
      expect(unowned.identityKey, '');
    });

    test('只有完成且校验通过的文件才可离线播放', () {
      final record = _record(
        id: 'p1',
        memberId: 'm1',
        filePath: '/tmp/a.mp4',
        verification: DownloadVerification.verified,
      );
      expect(record.offlinePlayable, isFalse);
      record.status = VideoDownloadStatus.completed;
      expect(record.offlinePlayable, isTrue);
      record.verification = DownloadVerification.failed;
      expect(record.offlinePlayable, isFalse);
      record.verification = DownloadVerification.unverified;
      expect(record.offlinePlayable, isFalse);
    });

    test('persistSource=false 时 JSON 不落地址与请求头，但可按身份恢复', () {
      final record = _record(
        id: 's1',
        memberId: 'm1',
        workId: 'sourceA|vod1',
        episodeToken: 'S-E17',
        versionId: 'v1',
        persistSource: false,
        kind: DownloadResourceKind.offlineCopy,
      );
      record.headers['Cookie'] = 'secret=1';
      record.url = 'https://cdn.example.com/signed?token=abc';
      final json = record.toJson();
      expect(json.containsKey('url'), isFalse);
      expect(json.containsKey('sourceUrl'), isFalse);
      expect(json.containsKey('headers'), isFalse);
      expect(json.toString(), isNot(contains('secret=1')));
      expect(json.toString(), isNot(contains('token=abc')));

      final restored = VideoDownloadRecord.fromJson(json);
      expect(restored, isNotNull);
      expect(restored!.memberId, 'm1');
      expect(restored.workId, 'sourceA|vod1');
      expect(restored.episodeToken, 'S-E17');
      expect(restored.versionId, 'v1');
      expect(restored.persistSource, isFalse);
      expect(restored.url, isEmpty);
      expect(restored.headers, isEmpty);
    });
  });
}
