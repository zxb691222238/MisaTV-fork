import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/viewer/progress_merge.dart';

class _SampleRecord {
  const _SampleRecord({
    required this.viewer,
    required this.target,
    required this.positionMs,
    required this.title,
  });

  final ViewerId viewer;
  final MediaTarget target;
  final int positionMs;
  final String title;
}

List<_SampleRecord> _loadSample() {
  final raw = File('test/fixtures/viewer_progress_sample.json')
      .readAsStringSync();
  final root = Map<String, dynamic>.from(jsonDecode(raw) as Map);
  final list = root['records'] as List;
  return list.map((entry) {
    final map = Map<String, dynamic>.from(entry as Map);
    final source = Map<String, dynamic>.from(map['source'] as Map);
    final episode = Map<String, dynamic>.from(map['episode'] as Map);
    final site = source['site'] as String;
    final vod = source['vod'] as String;
    final type = SourceType.values.firstWhere(
      (e) => e.name == source['type'],
      orElse: () => SourceType.unknown,
    );
    final subscription = source['subscription'];
    final SourceRef sourceRef;
    if (subscription is String && subscription.isNotEmpty) {
      sourceRef = SourceRef(
        profileId: ConfigProfileId(subscription),
        siteKey: site,
        vodId: vod,
        sourceType: type,
      );
    } else {
      sourceRef = SourceRef.fromLegacyKey('$site|$vod', sourceType: type);
    }
    final version = (episode['version'] ?? 'standard') as String;
    final EpisodeIdentity episodeIdentity;
    if (episode.containsKey('season')) {
      episodeIdentity = EpisodeIdentity.regular(
        season: episode['season'] as int,
        episode: episode['episode'] as int,
        versionId: version,
      );
    } else if (episode.containsKey('special')) {
      episodeIdentity = EpisodeIdentity.special(
        number: episode['special'] as int,
        versionId: version,
      );
    } else {
      episodeIdentity = EpisodeIdentity.movie(versionId: version);
    }
    return _SampleRecord(
      viewer: ViewerId(map['viewer'] as String),
      target: MediaTarget(source: sourceRef, episode: episodeIdentity),
      positionMs: map['positionMs'] as int,
      title: map['title'] as String,
    );
  }).toList();
}

_SampleRecord _byTitle(List<_SampleRecord> sample, String keyword) =>
    sample.firstWhere((e) => e.title.contains(keyword));

void main() {
  group('C01 身份与结构化序列化', () {
    test('C01 旧订阅 ID 与成员 ID 同文仍保持不同类型且不相等', () {
      const viewer = ViewerId('viewer-default');
      const profile = ConfigProfileId('viewer-default');
      expect(viewer.value, profile.value);
      const Object viewerObject = viewer;
      const Object profileObject = profile;
      expect(viewerObject == profileObject, isFalse);
      expect(viewer, ViewerId.defaultMember);
      expect(viewer.isDefaultMember, isTrue);
      expect(const ViewerId('viewer-a').isDefaultMember, isFalse);
      expect(
        const ConfigProfileId('sub-main'),
        const ConfigProfileId('sub-main'),
      );
      expect(
        const ConfigProfileId('sub-main'),
        isNot(const ConfigProfileId('sub-backup')),
      );
    });

    test('C01 两个订阅站点与影片同号互不串，结构化往返保持差异', () {
      const mainSource = SourceRef(
        profileId: ConfigProfileId('sub-main'),
        siteKey: 'site-alpha',
        vodId: '1001',
        sourceType: SourceType.cms,
      );
      const backupSource = SourceRef(
        profileId: ConfigProfileId('sub-backup'),
        siteKey: 'site-alpha',
        vodId: '1001',
        sourceType: SourceType.cms,
      );
      expect(mainSource, isNot(backupSource));
      expect(mainSource.encodeKey(), isNot(backupSource.encodeKey()));
      final decodedMain = SourceRef.tryDecodeKey(mainSource.encodeKey());
      final decodedBackup = SourceRef.tryDecodeKey(backupSource.encodeKey());
      expect(decodedMain, mainSource);
      expect(decodedBackup, backupSource);
      expect(decodedMain, isNot(decodedBackup));
      final fromJsonMain = SourceRef.tryFromJson(
        jsonDecode(jsonEncode(mainSource.toJson())),
      );
      expect(fromJsonMain, mainSource);
      expect(fromJsonMain!.profileId, const ConfigProfileId('sub-main'));
      const ep = EpisodeIdentity.regular(season: 1, episode: 16);
      final targetMain = MediaTarget(source: mainSource, episode: ep);
      final targetBackup = MediaTarget(source: backupSource, episode: ep);
      expect(targetMain.key, isNot(targetBackup.key));
      expect(
        MediaTarget.tryFromJson(jsonDecode(jsonEncode(targetMain.toJson()))),
        targetMain,
      );
    });

    test('C01 含分隔符的 ID 与旧 key 经结构化编码无损往返、不猜订阅', () {
      const weird = SourceRef(
        profileId: ConfigProfileId('sub|main=1%'),
        siteKey: 'site|x=1%?',
        vodId: 'vod|a=b;c&d',
        sourceType: SourceType.drive,
      );
      final key = weird.encodeKey();
      expect(SourceRef.tryDecodeKey(key), weird);
      final roundJson = SourceRef.tryFromJson(
        jsonDecode(jsonEncode(weird.toJson())),
      );
      expect(roundJson, weird);

      const legacyRaw = 'site-alpha|vod|with|pipes=1%2';
      final legacy = SourceRef.fromLegacyKey(
        legacyRaw,
        sourceType: SourceType.cms,
      );
      expect(legacy.profileId, isNull);
      expect(legacy.hasKnownProfile, isFalse);
      expect(legacy.legacyRawKey, legacyRaw);
      expect(legacy.siteKey, 'site-alpha');
      expect(legacy.vodId, 'vod|with|pipes=1%2');
      final legacyRound = SourceRef.tryDecodeKey(legacy.encodeKey());
      expect(legacyRound, legacy);
      expect(legacyRound!.legacyRawKey, legacyRaw);
      // 普通旧 key 文本不会被误当成结构化编码。
      expect(SourceRef.tryDecodeKey(legacyRaw), isNull);
      // 缺失上下文的旧来源不与任何已知订阅来源相等。
      const known = SourceRef(
        profileId: ConfigProfileId('sub-main'),
        siteKey: 'site-alpha',
        vodId: 'vod|with|pipes=1%2',
        sourceType: SourceType.cms,
      );
      expect(known, isNot(legacy));
      expect(known.encodeKey(), isNot(legacy.encodeKey()));
    });

    test('C01 样本中缺失订阅旧记录不套用当前订阅且保持独立', () {
      final sample = _loadSample();
      final legacy = _byTitle(sample, '缺订阅上下文');
      final main = _byTitle(sample, '跨源同集');
      expect(legacy.target.source.profileId, isNull);
      expect(legacy.target.source.hasKnownProfile, isFalse);
      expect(legacy.target.source.legacyRawKey, 'site-alpha|1001');
      expect(main.target.source.profileId, const ConfigProfileId('sub-main'));
      expect(legacy.target, isNot(main.target));
      expect(legacy.target.key, isNot(main.target.key));
      expect(
        legacy.target.source.encodeKey(),
        isNot(main.target.source.encodeKey()),
      );
    });
  });

  group('C02 剧集身份、匿名样本与关联状态', () {
    test('C02 匿名样本：两来源同集、两季第 16 集、特别篇、不同剪辑版各自独立', () {
      final sample = _loadSample();
      expect(sample.length, 8);
      final s1e16 = sample[0];
      final s2e16 = sample[1];
      final special = sample[2];
      final directorCut = sample[3];
      final otherSource = sample[4];
      final viewerB = sample[5];
      final backupSub = sample[6];
      final legacyUnknown = sample[7];

      // 两个来源同集：剧集身份相同，但来源/目标不同。
      expect(otherSource.target.episode, s1e16.target.episode);
      expect(otherSource.target.source, isNot(s1e16.target.source));
      expect(otherSource.target.key, isNot(s1e16.target.key));

      // 两季第 16 集不同。
      expect(s2e16.target.episode, isNot(s1e16.target.episode));
      expect(s2e16.target.key, isNot(s1e16.target.key));
      expect(s1e16.target.episode.toString(), 'S1E16@standard');
      expect(s2e16.target.episode.toString(), 'S2E16@standard');

      // 特别篇与正片第 16 集不同。
      expect(special.target.episode, isNot(s1e16.target.episode));
      expect(special.target.episode.kind, EpisodeKind.special);
      expect(special.target.key, isNot(s1e16.target.key));

      // 不同剪辑版不同。
      expect(directorCut.target.episode, isNot(s1e16.target.episode));
      expect(directorCut.target.episode.versionId, 'director-cut');
      expect(directorCut.target.key, isNot(s1e16.target.key));

      // 同站点同影片号、不同订阅上下文不同。
      expect(backupSub.target.episode, s1e16.target.episode);
      expect(backupSub.target.source, isNot(s1e16.target.source));
      expect(backupSub.target.key, isNot(s1e16.target.key));

      // 缺订阅旧记录保持未知上下文，且不与已知订阅相等。
      expect(legacyUnknown.target.source.hasKnownProfile, isFalse);
      expect(legacyUnknown.target.key, isNot(s1e16.target.key));

      // A/B 同目标下成员不同：成员维度独立。
      expect(viewerB.target, s1e16.target);
      expect(viewerB.viewer, isNot(s1e16.viewer));
      final compositeKeys = sample
          .map((e) => '${e.viewer.value}::${e.target.key}')
          .toSet();
      expect(compositeKeys.length, 8);
      final targetKeys = sample.map((e) => e.target.key).toSet();
      expect(targetKeys.length, 7);
      // 样本进度与时长只作字段保存，不参与剧集身份推断。
      expect(s1e16.positionMs, 300000);
      expect(viewerB.positionMs, 900000);
    });

    test('C02 剧集身份只接受显式字段，缺失季/集不推断', () {
      const explicit = EpisodeIdentity.regular(season: 1, episode: 16);
      expect(
        explicit.encodeKey(),
        EpisodeIdentity.regular(season: 1, episode: 16).encodeKey(),
      );
      expect(
        EpisodeIdentity.tryFromJson({
          'kind': 'regular',
          'season': 1,
          'episode': 16,
          'version': 'standard',
        }),
        explicit,
      );
      // 缺季：保留为未知季（不补第 1 季、不推断）；缺集仍拒绝。
      final unknownSeason = EpisodeIdentity.tryFromJson({
        'kind': 'regular',
        'episode': 16,
        'version': 'standard',
      });
      expect(unknownSeason, isNotNull);
      expect(unknownSeason!.seasonNumber, isNull);
      expect(unknownSeason, isNot(explicit));
      expect(
        EpisodeIdentity.tryFromJson({
          'kind': 'regular',
          'season': 1,
          'version': 'standard',
        }),
        isNull,
      );
      // 版本缺失默认 standard，但特别篇/正片类型不能混淆。
      expect(
        EpisodeIdentity.tryFromJson({
          'kind': 'regular',
          'season': 1,
          'episode': 16,
        }),
        explicit,
      );
      expect(
        EpisodeIdentity.tryFromJson({
          'kind': 'special',
          'season': 1,
          'episode': 16,
          'version': 'standard',
        }),
        isNull,
      );
      expect(
        const EpisodeIdentity.special(number: 1).encodeKey(),
        isNot(explicit.encodeKey()),
      );
      expect(
        const EpisodeIdentity.movie().encodeKey(),
        isNot(const EpisodeIdentity.special(number: 1).encodeKey()),
      );
      expect(EpisodeIdentity.tryDecodeKey(explicit.encodeKey()), explicit);
    });

    test('C02 拒绝状态不自动翻转，可信元数据只生成候选，拆分保留原始进度定位', () {
      final sample = _loadSample();
      final record = sample.first;
      final initial = TitleAssociation(
        viewerId: record.viewer,
        canonicalTitleId: 'canonical-demo-1',
        source: record.target.source,
        episode: record.target.episode,
        updatedAtMs: 100,
      );
      expect(initial.state, AssociationState.candidate);
      expect(initial.decidedBy, AssociationEvidence.weakEvidence);

      // 弱证据不自动跳转。
      final weak = initial.applyAutomaticSuggestion(
        suggested: AssociationState.confirmed,
        evidence: AssociationEvidence.weakEvidence,
        atMs: 110,
      );
      expect(weak.state, AssociationState.candidate);
      expect(weak.decidedBy, AssociationEvidence.weakEvidence);

      // 可信元数据只能生成候选，不能直接确认。
      final candidate = initial.applyAutomaticSuggestion(
        suggested: AssociationState.candidate,
        evidence: AssociationEvidence.trustedMetadata,
        atMs: 120,
      );
      expect(candidate.state, AssociationState.candidate);
      expect(candidate.decidedBy, AssociationEvidence.trustedMetadata);
      final autoConfirm = initial.applyAutomaticSuggestion(
        suggested: AssociationState.confirmed,
        evidence: AssociationEvidence.trustedMetadata,
        atMs: 130,
      );
      expect(autoConfirm.state, AssociationState.candidate);

      // 人工拒绝后，任何自动建议都不能翻转。
      final rejected = initial.humanDecision(
        next: AssociationState.rejected,
        atMs: 140,
      );
      expect(rejected.state, AssociationState.rejected);
      expect(rejected.decidedBy, AssociationEvidence.human);
      final afterAutoCandidate = rejected.applyAutomaticSuggestion(
        suggested: AssociationState.candidate,
        evidence: AssociationEvidence.trustedMetadata,
        atMs: 150,
      );
      expect(afterAutoCandidate.state, AssociationState.rejected);
      final afterWeak = rejected.applyAutomaticSuggestion(
        suggested: AssociationState.confirmed,
        evidence: AssociationEvidence.weakEvidence,
        atMs: 160,
      );
      expect(afterWeak.state, AssociationState.rejected);

      // 拆分保留原始目标键，原来源进度可按该键定位。
      final split = candidate.humanDecision(
        next: AssociationState.split,
        atMs: 170,
      );
      expect(split.state, AssociationState.split);
      expect(split.originalTargetKey, record.target.key);
      final progressByTarget = <String, int>{
        record.target.key: record.positionMs,
      };
      expect(progressByTarget[split.originalTargetKey], record.positionMs);
      expect(
        splitProgressConflicts(
          sourcePositionMs: record.positionMs,
          canonicalPositionMs: record.positionMs + 5000,
        ),
        isTrue,
      );
      expect(
        splitProgressConflicts(
          sourcePositionMs: record.positionMs,
          canonicalPositionMs: record.positionMs,
        ),
        isFalse,
      );
      expect(
        splitProgressConflicts(
          sourcePositionMs: record.positionMs,
          canonicalPositionMs: null,
        ),
        isFalse,
      );

      // 审计只在本地且不含地址字段。
      final audit = split.toAuditJson();
      expect(audit['localOnly'], isTrue);
      expect(audit['containsAddress'], isFalse);
      expect(audit.keys.where((k) => k.toLowerCase().contains('url')), isEmpty);
      final auditText = jsonEncode(audit);
      expect(auditText.contains('http://'), isFalse);
      expect(auditText.contains('https://'), isFalse);
    });

    test('默认成员与家长限制规则', () {
      const defaultMember = ViewerProfile(
        id: ViewerId.defaultMember,
        displayName: '默认成员',
      );
      expect(defaultMember.isDefaultMember, isTrue);
      expect(defaultMember.canDelete, isFalse);
      expect(defaultMember.avatarAssetKey, 'avatar_builtin_default');
      final renamed = defaultMember.rename('爸爸');
      expect(renamed.displayName, '爸爸');
      expect(renamed.id, ViewerId.defaultMember);
      expect(renamed.canDelete, isFalse);

      const child = ViewerProfile(
        id: ViewerId('viewer-kid'),
        displayName: '儿童成员',
        kind: ViewerKind.child,
      );
      expect(child.canDelete, isTrue);
      expect(
        child.requiresParentalVerification(
          leavingChildProfile: true,
          relaxingFilter: false,
        ),
        isTrue,
      );
      expect(
        child.requiresParentalVerification(
          leavingChildProfile: false,
          relaxingFilter: true,
        ),
        isTrue,
      );
      expect(
        child.requiresParentalVerification(
          leavingChildProfile: false,
          relaxingFilter: false,
        ),
        isFalse,
      );
      expect(
        defaultMember.requiresParentalVerification(
          leavingChildProfile: true,
          relaxingFilter: true,
        ),
        isFalse,
      );

      const deviceMinimum = ParentalRestriction(
        maxRating: 16,
        allowDownloads: false,
        allowSearch: false,
      );
      const memberTighter = ParentalRestriction(
        maxRating: 12,
        allowDownloads: true,
      );
      const childTighter = ViewerProfile(
        id: ViewerId('viewer-kid'),
        displayName: '儿童成员',
        kind: ViewerKind.child,
        memberRestriction: memberTighter,
      );
      final effectiveTighter = childTighter.effectiveRestriction(deviceMinimum);
      expect(effectiveTighter.maxRating, 12);
      expect(effectiveTighter.allowDownloads, isFalse);
      expect(effectiveTighter.allowSearch, isFalse);
      // 成员尝试放宽设备限制无效：仍受设备最低要求约束。
      const memberLooser = ParentalRestriction(
        maxRating: 18,
        allowDownloads: true,
        allowSearch: true,
      );
      const childLooser = ViewerProfile(
        id: ViewerId('viewer-kid'),
        displayName: '儿童成员',
        kind: ViewerKind.child,
        memberRestriction: memberLooser,
      );
      final effectiveLooser = childLooser.effectiveRestriction(deviceMinimum);
      expect(effectiveLooser.maxRating, 16);
      expect(effectiveLooser.allowDownloads, isFalse);
      expect(effectiveLooser.allowSearch, isFalse);

      // 旧默认成员沿用原有权限，新成员默认无权。
      final noLegacyAuth = AuthorizationRegistry();
      expect(noLegacyAuth.isAuthorized(ViewerId.defaultMember), isFalse);
      final legacyAuth = AuthorizationRegistry(authorizeLegacyDefault: true);
      expect(legacyAuth.isAuthorized(ViewerId.defaultMember), isTrue);
      expect(legacyAuth.isAuthorized(ViewerId('viewer-new')), isFalse);
      expect(
        legacyAuth.credentialRefOf(ViewerId.defaultMember),
        'legacy-default-grant',
      );
    });
  });
}
