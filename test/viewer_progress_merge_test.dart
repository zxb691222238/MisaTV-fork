import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/viewer/progress_merge.dart';

const _viewerA = ViewerId('viewer-a');
const _viewerB = ViewerId('viewer-b');

AuthorizationRegistry _authFor(List<ViewerId> viewers) {
  final auth = AuthorizationRegistry();
  for (final viewer in viewers) {
    auth.authorize(viewer, credentialRef: 'synthetic-ref-${viewer.value}');
  }
  return auth;
}

MediaTarget _target({
  String profile = 'sub-main',
  String site = 'site-alpha',
  String vod = '1001',
  int season = 1,
  int episode = 16,
  String version = 'standard',
}) => MediaTarget(
  source: SourceRef(
    profileId: ConfigProfileId(profile),
    siteKey: site,
    vodId: vod,
    sourceType: SourceType.cms,
  ),
  episode: EpisodeIdentity.regular(
    season: season,
    episode: episode,
    versionId: version,
  ),
);

MediaTarget _specialTarget() => MediaTarget(
  source: const SourceRef(
    profileId: ConfigProfileId('sub-main'),
    siteKey: 'site-alpha',
    vodId: '1001',
    sourceType: SourceType.cms,
  ),
  episode: const EpisodeIdentity.special(number: 1),
);

PlaybackSession _session({
  required String id,
  required ViewerId viewer,
  required MediaTarget target,
  int clearEpoch = 0,
  int recordGeneration = 0,
  int grantEpoch = 1,
  SessionMode mode = SessionMode.normal,
  bool explicitReplay = false,
}) => PlaybackSession(
  sessionId: id,
  viewerId: viewer,
  target: target,
  mode: mode,
  clearEpoch: clearEpoch,
  recordGeneration: recordGeneration,
  grantEpoch: grantEpoch,
  explicitReplay: explicitReplay,
);

PendingProgressEvent _event(
  PlaybackSession session, {
  required String id,
  required int seq,
  required int positionMs,
  int? clearEpoch,
  int? recordGeneration,
  int sentAtMs = 0,
  ViewerId? viewer,
  MediaTarget? target,
  String? sessionId,
}) => PendingProgressEvent(
  idempotencyId: id,
  sessionId: sessionId ?? session.sessionId,
  viewerId: viewer ?? session.viewerId,
  target: target ?? session.target,
  clearEpoch: clearEpoch ?? session.clearEpoch,
  recordGeneration: recordGeneration ?? session.recordGeneration,
  seq: seq,
  positionMs: positionMs,
  durationMs: 2700000,
  sentAtMs: sentAtMs,
);

void main() {
  group('C02 成员进度隔离与关联', () {
    test('C02 A、B 同片不同进度，同集跨源/跨季同集号/特别篇/不同剪辑版各自独立', () {
      final auth = _authFor(const [_viewerA, _viewerB]);
      var stateA = ViewerProgressState.initial(_viewerA);
      var stateB = ViewerProgressState.initial(_viewerB);
      final sharedTarget = _target();

      final sessionA = _session(
        id: 'A-1',
        viewer: _viewerA,
        target: sharedTarget,
      );
      stateA = openSessionState(state: stateA, session: sessionA);
      final mergedA = applyProgressEvent(
        state: stateA,
        session: sessionA,
        event: _event(sessionA, id: 'a-shared-1', seq: 1, positionMs: 300000),
        auth: auth,
      );
      expect(mergedA.decision.accepted, isTrue);
      stateA = mergedA.state;

      final sessionB = _session(
        id: 'B-1',
        viewer: _viewerB,
        target: sharedTarget,
      );
      stateB = openSessionState(state: stateB, session: sessionB);
      final mergedB = applyProgressEvent(
        state: stateB,
        session: sessionB,
        event: _event(sessionB, id: 'b-shared-1', seq: 1, positionMs: 900000),
        auth: auth,
      );
      expect(mergedB.decision.accepted, isTrue);
      stateB = mergedB.state;

      expect(stateA.records[sharedTarget.key]!.positionMs, 300000);
      expect(stateB.records[sharedTarget.key]!.positionMs, 900000);
      expect(stateA.viewerId, _viewerA);
      expect(stateB.viewerId, _viewerB);

      // 同一成员 A 的其它独立目标：跨源同集、两季第 16 集、特别篇、导演剪辑版。
      final variants = <String, MediaTarget>{
        'S2E16': _target(season: 2, episode: 16),
        'special': _specialTarget(),
        'director-cut': _target(version: 'director-cut'),
        'other-source': _target(site: 'site-beta', vod: '2002'),
      };
      final positions = <String, int>{
        'S2E16': 420000,
        'special': 60000,
        'director-cut': 750000,
        'other-source': 480000,
      };
      for (final entry in variants.entries) {
        final session = _session(
          id: 'A-${entry.key}',
          viewer: _viewerA,
          target: entry.value,
        );
        stateA = openSessionState(state: stateA, session: session);
        final result = applyProgressEvent(
          state: stateA,
          session: session,
          event: _event(
            session,
            id: 'a-${entry.key}-1',
            seq: 1,
            positionMs: positions[entry.key]!,
          ),
          auth: auth,
        );
        expect(result.decision.accepted, isTrue, reason: entry.key);
        stateA = result.state;
      }
      expect(stateA.records.length, 5);
      for (final entry in variants.entries) {
        expect(
          stateA.records[entry.value.key]!.positionMs,
          positions[entry.key],
          reason: entry.key,
        );
        expect(entry.value.key, isNot(sharedTarget.key));
      }
      // B 仍只有自己的那一条记录且进度不变。
      expect(stateB.records.length, 1);
      expect(stateB.records[sharedTarget.key]!.positionMs, 900000);
    });

    test('C02 拆分后原始进度仍可定位，人工拒绝状态不被自动翻转', () {
      final auth = _authFor(const [_viewerA]);
      final target = _target();
      var state = ViewerProgressState.initial(_viewerA);
      final session = _session(id: 'A-split', viewer: _viewerA, target: target);
      state = openSessionState(state: state, session: session);
      state = applyProgressEvent(
        state: state,
        session: session,
        event: _event(session, id: 'a-split-1', seq: 1, positionMs: 300000),
        auth: auth,
      ).state;
      expect(state.records[target.key]!.positionMs, 300000);

      final association = TitleAssociation(
        viewerId: _viewerA,
        canonicalTitleId: 'canonical-demo-2',
        source: target.source,
        episode: target.episode,
        updatedAtMs: 10,
      ).humanDecision(next: AssociationState.rejected, atMs: 20);
      final stillRejected = association.applyAutomaticSuggestion(
        suggested: AssociationState.candidate,
        evidence: AssociationEvidence.trustedMetadata,
        atMs: 30,
      );
      expect(stillRejected.state, AssociationState.rejected);
      final split = association.humanDecision(
        next: AssociationState.split,
        atMs: 40,
      );
      expect(split.originalTargetKey, target.key);
      // 拆分不改动进度表，按 originalTargetKey 仍可定位原来源进度。
      expect(state.records[split.originalTargetKey]!.positionMs, 300000);
      expect(
        splitProgressConflicts(
          sourcePositionMs: state.records[split.originalTargetKey]!.positionMs,
          canonicalPositionMs: 420000,
        ),
        isTrue,
      );
    });
  });

  group('C04 删除、清空与旧数据重放', () {
    test('C04 删除后时间更晚的旧事件不复活；需明确重播，新会话从头记录，其他成员不受影响', () {
      final auth = _authFor(const [_viewerA, _viewerB]);
      var stateA = ViewerProgressState.initial(_viewerA);
      var stateB = ViewerProgressState.initial(_viewerB);
      final target = _target();

      final sessionB = _session(id: 'B-keep', viewer: _viewerB, target: target);
      stateB = openSessionState(state: stateB, session: sessionB);
      stateB = applyProgressEvent(
        state: stateB,
        session: sessionB,
        event: _event(sessionB, id: 'b-keep-1', seq: 1, positionMs: 900000),
        auth: auth,
      ).state;
      final bSnapshot = stateB.records[target.key]!.positionMs;

      final session1 = _session(id: 'A-del', viewer: _viewerA, target: target);
      stateA = openSessionState(state: stateA, session: session1);
      stateA = applyProgressEvent(
        state: stateA,
        session: session1,
        event: _event(session1, id: 'a-del-1', seq: 1, positionMs: 300000),
        auth: auth,
      ).state;

      // 删除单条：代次提升 + 保留墓碑。
      stateA = deleteProgressRecordState(
        state: stateA,
        target: target,
        deletedBySessionId: 'delete:viewer-a',
        deletedAtMs: 500,
      );
      expect(stateA.records.containsKey(target.key), isFalse);
      expect(stateA.tombstones[target.key]!.recordGeneration, 1);
      expect(stateA.tombstones[target.key]!.deletedAtMs, 500);

      // 旧会话事件即使时间戳更晚也被拒绝。
      final lateOld = applyProgressEvent(
        state: stateA,
        session: session1,
        event: _event(
          session1,
          id: 'a-del-late-old',
          seq: 2,
          positionMs: 600000,
          sentAtMs: 999999999,
        ),
        auth: auth,
      );
      expect(lateOld.decision.outcome, ProgressOutcome.ignored);
      expect(lateOld.decision.reason, MergeReason.deletedTombstone);
      expect(lateOld.state.records.containsKey(target.key), isFalse);

      // 未明确重播的新会话（同代次但不允许重建）被拒绝。
      final sessionNoReplay = _session(
        id: 'A-no-replay',
        viewer: _viewerA,
        target: target,
        recordGeneration: stateA.generationOf(target),
      );
      stateA = openSessionState(state: stateA, session: sessionNoReplay);
      final rejectedReplay = applyProgressEvent(
        state: stateA,
        session: sessionNoReplay,
        event: _event(
          sessionNoReplay,
          id: 'a-no-replay-1',
          seq: 1,
          positionMs: 150000,
        ),
        auth: auth,
      );
      expect(rejectedReplay.decision.outcome, ProgressOutcome.ignored);
      expect(rejectedReplay.decision.reason, MergeReason.replayRequired);
      expect(rejectedReplay.state.records.containsKey(target.key), isFalse);

      // 明确重播的新会话从头创建记录，保留墓碑。
      final sessionReplay = _session(
        id: 'A-replay',
        viewer: _viewerA,
        target: target,
        recordGeneration: stateA.generationOf(target),
        explicitReplay: true,
      );
      stateA = openSessionState(state: stateA, session: sessionReplay);
      final acceptedReplay = applyProgressEvent(
        state: stateA,
        session: sessionReplay,
        event: _event(
          sessionReplay,
          id: 'a-replay-1',
          seq: 1,
          positionMs: 120000,
        ),
        auth: auth,
      );
      expect(acceptedReplay.decision.accepted, isTrue);
      stateA = acceptedReplay.state;
      expect(stateA.records[target.key]!.positionMs, 120000);
      expect(stateA.records[target.key]!.recordGeneration, 1);
      expect(stateA.tombstones[target.key]!.recordGeneration, 1);
      // 旧会话依旧失效，即使飞得更晚。
      final oldAgain = applyProgressEvent(
        state: stateA,
        session: session1,
        event: _event(
          session1,
          id: 'a-del-late-old-2',
          seq: 3,
          positionMs: 610000,
          sentAtMs: 1000000000,
        ),
        auth: auth,
      );
      expect(oldAgain.decision.reason, MergeReason.staleGeneration);
      expect(oldAgain.state.records[target.key]!.positionMs, 120000);
      // 其他成员数据不受影响。
      expect(stateB.records[target.key]!.positionMs, bSnapshot);
    });

    test('C04 清空后重放旧队列与旧同步包不复活；明确重播可从头记录，其他成员不受影响', () {
      final auth = _authFor(const [_viewerA, _viewerB]);
      var stateA = ViewerProgressState.initial(_viewerA);
      var stateB = ViewerProgressState.initial(_viewerB);
      final target = _target();

      final sessionB = _session(
        id: 'B-clear',
        viewer: _viewerB,
        target: target,
      );
      stateB = openSessionState(state: stateB, session: sessionB);
      stateB = applyProgressEvent(
        state: stateB,
        session: sessionB,
        event: _event(sessionB, id: 'b-clear-1', seq: 1, positionMs: 900000),
        auth: auth,
      ).state;

      final session1 = _session(
        id: 'A-clear',
        viewer: _viewerA,
        target: target,
      );
      stateA = openSessionState(state: stateA, session: session1);
      stateA = applyProgressEvent(
        state: stateA,
        session: session1,
        event: _event(session1, id: 'a-clear-1', seq: 1, positionMs: 300000),
        auth: auth,
      ).state;
      final oldBundle = exportViewerBundle(stateA, exportedAtMs: 123);
      expect(oldBundle.records.length, 1);

      // 清空成员 A 记录。
      final cleared = clearViewerState(state: stateA, clearedAtMs: 900);
      stateA = cleared;
      expect(stateA.clearEpoch, 1);
      expect(stateA.lastClearedAtMs, 900);
      expect(stateA.records, isEmpty);
      expect(stateA.tombstones, isEmpty);

      // 旧队列事件带旧清空代次。
      final queuedOld = applyProgressEvent(
        state: stateA,
        session: session1,
        event: _event(
          session1,
          id: 'a-clear-old-queue',
          seq: 2,
          positionMs: 320000,
          sentAtMs: 1000000000,
        ),
        auth: auth,
      );
      expect(queuedOld.decision.outcome, ProgressOutcome.ignored);
      expect(queuedOld.decision.reason, MergeReason.clearedStaleEpoch);
      expect(queuedOld.state.records, isEmpty);

      // 旧同步包带旧清空代次 → 拒绝，不复活。
      final importedOld = importViewerSyncBundle(
        state: stateA,
        bundle: oldBundle,
      );
      expect(importedOld.appliedRecords, 0);
      expect(importedOld.rejectedRecords, 1);
      expect(importedOld.reasons, contains(MergeReason.staleBundleClearEpoch));
      expect(importedOld.state.records, isEmpty);

      // 明确重播的新会话使用新清空代次，从头记录。
      final sessionReplay = _session(
        id: 'A-clear-replay',
        viewer: _viewerA,
        target: target,
        clearEpoch: stateA.clearEpoch,
        recordGeneration: stateA.generationOf(target),
        explicitReplay: true,
      );
      stateA = openSessionState(state: stateA, session: sessionReplay);
      final replayResult = applyProgressEvent(
        state: stateA,
        session: sessionReplay,
        event: _event(
          sessionReplay,
          id: 'a-clear-replay-1',
          seq: 1,
          positionMs: 5000,
        ),
        auth: auth,
      );
      expect(replayResult.decision.accepted, isTrue);
      stateA = replayResult.state;
      expect(stateA.records[target.key]!.positionMs, 5000);
      // 旧会话/旧队列事件仍被新清空代次拒绝。
      final stillOld = applyProgressEvent(
        state: stateA,
        session: session1,
        event: _event(
          session1,
          id: 'a-clear-old-2',
          seq: 3,
          positionMs: 400000,
        ),
        auth: auth,
      );
      expect(stillOld.decision.reason, MergeReason.clearedStaleEpoch);
      expect(stateA.records[target.key]!.positionMs, 5000);
      // 成员 B 不受 A 清空影响。
      expect(stateB.records[target.key]!.positionMs, 900000);
    });
  });

  group('C05 序号、乱序、时钟回拨、回拖与会话交接', () {
    test('C05 重复序号幂等、乱序按序号处理、时钟回拨不覆盖、主动回拖保留 120 秒', () {
      final auth = _authFor(const [_viewerA]);
      final target = _target();
      var state = ViewerProgressState.initial(_viewerA);
      final session = _session(id: 'A-seq', viewer: _viewerA, target: target);
      state = openSessionState(state: state, session: session);

      final first = applyProgressEvent(
        state: state,
        session: session,
        event: _event(
          session,
          id: 'seq-1',
          seq: 1,
          positionMs: 900000,
          sentAtMs: 10000,
        ),
        auth: auth,
      );
      expect(first.decision.accepted, isTrue);
      state = first.state;
      final replayFirst = applyProgressEvent(
        state: state,
        session: session,
        event: _event(
          session,
          id: 'seq-1',
          seq: 1,
          positionMs: 900000,
          sentAtMs: 10000,
        ),
        auth: auth,
      );
      expect(replayFirst.decision.outcome, ProgressOutcome.ignored);
      expect(replayFirst.decision.reason, MergeReason.duplicateIgnored);
      expect(identical(replayFirst.state, state), isTrue);

      // 时钟回拨 + 用户从 900 秒拖回 120 秒：按序号接受 120 秒，不取最大位置。
      final second = applyProgressEvent(
        state: state,
        session: session,
        event: _event(
          session,
          id: 'seq-2',
          seq: 2,
          positionMs: 120000,
          sentAtMs: 2000,
        ),
        auth: auth,
      );
      expect(second.decision.accepted, isTrue);
      state = second.state;
      expect(state.records[target.key]!.positionMs, 120000);
      expect(state.records[target.key]!.updatedAtMs, 2000);
      expect(state.records[target.key]!.lastSeq, 2);

      // 同一序号重复 ID → 幂等；不同 ID 同序号 → 稳定拒绝 staleSeq。
      final replaySecond = applyProgressEvent(
        state: state,
        session: session,
        event: _event(session, id: 'seq-2', seq: 2, positionMs: 120000),
        auth: auth,
      );
      expect(replaySecond.decision.reason, MergeReason.duplicateIgnored);
      final duplicateSeq = applyProgressEvent(
        state: state,
        session: session,
        event: _event(
          session,
          id: 'seq-2-other-id',
          seq: 2,
          positionMs: 130000,
        ),
        auth: auth,
      );
      expect(duplicateSeq.decision.outcome, ProgressOutcome.ignored);
      expect(duplicateSeq.decision.reason, MergeReason.staleSeq);
      expect(duplicateSeq.state.records[target.key]!.positionMs, 120000);

      // 跳号 → conflict seqGap（不前进、不改状态），补齐后继续。
      final gap = applyProgressEvent(
        state: state,
        session: session,
        event: _event(session, id: 'seq-4', seq: 4, positionMs: 126000),
        auth: auth,
      );
      expect(gap.decision.outcome, ProgressOutcome.conflict);
      expect(gap.decision.reason, MergeReason.seqGap);
      expect(gap.decision.message, contains('3'));
      expect(gap.state.records[target.key]!.positionMs, 120000);
      final third = applyProgressEvent(
        state: state,
        session: session,
        event: _event(session, id: 'seq-3', seq: 3, positionMs: 125000),
        auth: auth,
      );
      expect(third.decision.accepted, isTrue);
      state = third.state;
      final fourth = applyProgressEvent(
        state: state,
        session: session,
        event: _event(session, id: 'seq-4', seq: 4, positionMs: 126000),
        auth: auth,
      );
      expect(fourth.decision.accepted, isTrue);
      state = fourth.state;
      expect(state.records[target.key]!.positionMs, 126000);
      expect(state.records[target.key]!.lastSeq, 4);

      // 乱序批量：按同一会话序号排序后得到确定结果（最终 120 秒）。
      var batchState = ViewerProgressState.initial(_viewerA);
      final batchSession = _session(
        id: 'A-batch',
        viewer: _viewerA,
        target: target,
      );
      batchState = openSessionState(state: batchState, session: batchSession);
      final batchResults = applyProgressBatch(
        state: batchState,
        session: batchSession,
        events: [
          _event(
            batchSession,
            id: 'b-3',
            seq: 3,
            positionMs: 120000,
            sentAtMs: 3000,
          ),
          _event(
            batchSession,
            id: 'b-1',
            seq: 1,
            positionMs: 600000,
            sentAtMs: 1000,
          ),
          _event(
            batchSession,
            id: 'b-1',
            seq: 1,
            positionMs: 600000,
            sentAtMs: 1000,
          ),
          _event(
            batchSession,
            id: 'b-2',
            seq: 2,
            positionMs: 900000,
            sentAtMs: 2000,
          ),
        ],
        auth: auth,
      );
      final acceptedCount = batchResults
          .where((e) => e.decision.accepted)
          .length;
      final duplicateCount = batchResults
          .where((e) => e.decision.reason == MergeReason.duplicateIgnored)
          .length;
      expect(acceptedCount, 3);
      expect(duplicateCount, 1);
      final batchFinal = batchResults.last.state;
      expect(batchFinal.records[target.key]!.positionMs, 120000);
      expect(batchFinal.records[target.key]!.lastSeq, 3);

      // 非法数值事件明确返回 invalidPayload，不改状态。
      final invalid = applyProgressEvent(
        state: state,
        session: session,
        event: _event(session, id: 'bad-negative', seq: 5, positionMs: -1),
        auth: auth,
      );
      expect(invalid.decision.outcome, ProgressOutcome.ignored);
      expect(invalid.decision.reason, MergeReason.invalidPayload);
      expect(invalid.state.records[target.key]!.positionMs, 126000);
    });

    test('C05 新会话接管写入权拒绝旧会话晚到事件；未来代次明确冲突', () {
      final auth = _authFor(const [_viewerA]);
      final target = _target();
      var state = ViewerProgressState.initial(_viewerA);
      final oldSession = _session(
        id: 'A-old',
        viewer: _viewerA,
        target: target,
      );
      state = openSessionState(state: state, session: oldSession);
      state = applyProgressEvent(
        state: state,
        session: oldSession,
        event: _event(oldSession, id: 'old-1', seq: 1, positionMs: 600000),
        auth: auth,
      ).state;

      // 新会话打开同一目标并取得写入权。
      final newSession = _session(
        id: 'A-new',
        viewer: _viewerA,
        target: target,
      );
      state = openSessionState(state: state, session: newSession);
      final lateOld = applyProgressEvent(
        state: state,
        session: oldSession,
        event: _event(oldSession, id: 'old-2', seq: 2, positionMs: 700000),
        auth: auth,
      );
      expect(lateOld.decision.outcome, ProgressOutcome.ignored);
      expect(lateOld.decision.reason, MergeReason.sessionSuperseded);
      expect(lateOld.state.records[target.key]!.positionMs, 600000);

      final newFirst = applyProgressEvent(
        state: state,
        session: newSession,
        event: _event(newSession, id: 'new-1', seq: 1, positionMs: 800000),
        auth: auth,
      );
      expect(newFirst.decision.accepted, isTrue);
      state = newFirst.state;
      expect(state.records[target.key]!.positionMs, 800000);
      expect(state.records[target.key]!.writerSessionId, 'A-new');
      // 旧会话仍晚到 → 仍被拒绝。
      final oldAgain = applyProgressEvent(
        state: state,
        session: oldSession,
        event: _event(oldSession, id: 'old-3', seq: 3, positionMs: 850000),
        auth: auth,
      );
      expect(oldAgain.decision.reason, MergeReason.sessionSuperseded);

      // 未来清空代次 / 未来目标代次 → 明确 conflict 且不落库。
      final futureClearSession = _session(
        id: 'A-future-clear',
        viewer: _viewerA,
        target: target,
        clearEpoch: 5,
      );
      final futureClear = applyProgressEvent(
        state: state,
        session: futureClearSession,
        event: _event(
          futureClearSession,
          id: 'future-clear-1',
          seq: 1,
          positionMs: 1000,
        ),
        auth: auth,
      );
      expect(futureClear.decision.outcome, ProgressOutcome.conflict);
      expect(futureClear.decision.reason, MergeReason.futureClearEpoch);
      expect(futureClear.state.records[target.key]!.positionMs, 800000);

      final otherTarget = _target(site: 'site-beta', vod: '2002');
      final futureGenSession = _session(
        id: 'A-future-gen',
        viewer: _viewerA,
        target: otherTarget,
        recordGeneration: 1,
      );
      final futureGen = applyProgressEvent(
        state: state,
        session: futureGenSession,
        event: _event(
          futureGenSession,
          id: 'future-gen-1',
          seq: 1,
          positionMs: 1000,
        ),
        auth: auth,
      );
      expect(futureGen.decision.outcome, ProgressOutcome.conflict);
      expect(futureGen.decision.reason, MergeReason.futureGeneration);
      expect(futureGen.state.records.containsKey(otherTarget.key), isFalse);
    });
  });
}
