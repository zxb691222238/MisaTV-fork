import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/viewer/progress_merge.dart';
import 'package:kniephos/services/viewer/progress_service.dart';

const _viewerA = ViewerId('viewer-a');
const _viewerB = ViewerId('viewer-b');
const _viewerC = ViewerId('viewer-c');

MediaTarget _target({
  String profile = 'sub-main',
  String site = 'site-alpha',
  String vod = '1001',
}) => MediaTarget(
  source: SourceRef(
    profileId: ConfigProfileId(profile),
    siteKey: site,
    vodId: vod,
    sourceType: SourceType.cms,
  ),
  episode: const EpisodeIdentity.regular(season: 1, episode: 16),
);

PendingProgressEvent _event(
  PlaybackSession session, {
  required String id,
  required int seq,
  required int positionMs,
}) => PendingProgressEvent(
  idempotencyId: id,
  sessionId: session.sessionId,
  viewerId: session.viewerId,
  target: session.target,
  clearEpoch: session.clearEpoch,
  recordGeneration: session.recordGeneration,
  seq: seq,
  positionMs: positionMs,
  durationMs: 2700000,
);

void main() {
  group('C03 切换成员与撤权', () {
    test('C03 A 播放后切到 B，A 迟到增量不写 B；撤权后拒绝，B 数据始终不变', () {
      final auth = AuthorizationRegistry()
        ..authorize(_viewerA, credentialRef: 'ref-a')
        ..authorize(_viewerB, credentialRef: 'ref-b');
      final service = ViewerProgressService(auth: auth);
      service.registerLocalViewer(_viewerA);
      service.registerLocalViewer(_viewerB);
      service.registerLocalViewer(_viewerC);
      final target = _target();

      service.activeViewerId = _viewerA;
      final sessionA = service.openSession(
        sessionId: 'A-1',
        viewerId: _viewerA,
        target: target,
        authorizationRef: 'ref-a',
      );
      final firstA = service.submitEvent(
        sessionA,
        _event(sessionA, id: 'a-1', seq: 1, positionMs: 100000),
      );
      expect(firstA.accepted, isTrue);
      expect(service.stateOf(_viewerA).records[target.key]!.positionMs, 100000);

      // 界面切到成员 B，并让 B 播放同一目标。
      service.activeViewerId = _viewerB;
      final sessionB = service.openSession(
        sessionId: 'B-1',
        viewerId: _viewerB,
        target: target,
        authorizationRef: 'ref-b',
      );
      final firstB = service.submitEvent(
        sessionB,
        _event(sessionB, id: 'b-1', seq: 1, positionMs: 200000),
      );
      expect(firstB.accepted, isTrue);
      expect(service.stateOf(_viewerB).records[target.key]!.positionMs, 200000);

      // A 的迟到增量在活动成员是 B 时到达：按打开时会话归属写入 A，不写 B。
      final lateA = service.submitEvent(
        sessionA,
        _event(sessionA, id: 'a-2', seq: 2, positionMs: 150000),
      );
      expect(lateA.accepted, isTrue);
      expect(service.stateOf(_viewerA).records[target.key]!.positionMs, 150000);
      expect(service.stateOf(_viewerB).records[target.key]!.positionMs, 200000);

      // 撤销 A 授权：旧会话被拒，B 数据始终不变。
      auth.revoke(_viewerA);
      final revokedA = service.submitEvent(
        sessionA,
        _event(sessionA, id: 'a-3', seq: 3, positionMs: 160000),
      );
      expect(revokedA.outcome, ProgressOutcome.ignored);
      expect(revokedA.reason, MergeReason.sessionRevoked);
      expect(service.stateOf(_viewerA).records[target.key]!.positionMs, 150000);
      expect(service.stateOf(_viewerB).records[target.key]!.positionMs, 200000);

      // 伪造/过期成员字段的事件也不能写到 B。
      final forged = service.submitEvent(
        sessionA,
        PendingProgressEvent(
          idempotencyId: 'forged-b',
          sessionId: sessionA.sessionId,
          viewerId: _viewerB,
          target: target,
          clearEpoch: sessionA.clearEpoch,
          recordGeneration: sessionA.recordGeneration,
          seq: 4,
          positionMs: 1,
          durationMs: 2700000,
        ),
      );
      expect(forged.outcome, ProgressOutcome.ignored);
      expect(forged.reason, MergeReason.wrongViewer);
      expect(service.stateOf(_viewerB).records[target.key]!.positionMs, 200000);

      // 新成员默认无权：未授权成员会话事件被拒且不落库。
      final sessionC = service.openSession(
        sessionId: 'C-1',
        viewerId: _viewerC,
        target: target,
      );
      final deniedC = service.submitEvent(
        sessionC,
        _event(sessionC, id: 'c-1', seq: 1, positionMs: 1000),
      );
      expect(deniedC.outcome, ProgressOutcome.ignored);
      expect(deniedC.reason, MergeReason.unauthorized);
      expect(service.stateOf(_viewerC).records, isEmpty);

      // 旧默认成员沿用原权限的模型：默认成员授权后会话可写。
      final legacyAuth = AuthorizationRegistry(authorizeLegacyDefault: true);
      expect(legacyAuth.isAuthorized(ViewerId.defaultMember), isTrue);
      expect(legacyAuth.isAuthorized(_viewerA), isFalse);
    });
  });

  group('C06 主窗口不可用、重启重放与损坏事件', () {
    test('C06 子窗口只入队正式状态不变；已应用未确认重启重放只生效一次', () {
      final auth = AuthorizationRegistry()
        ..authorize(_viewerA, credentialRef: 'ref-a');
      final storage = InMemoryViewerStorage();
      final service = ViewerProgressService(storage: storage, auth: auth);
      service.registerLocalViewer(_viewerA);
      final target = _target();

      final child = service.registerChildSession(
        sessionId: 'child-1',
        viewerId: _viewerA,
        target: target,
      );
      expect(storage.viewers, isEmpty);
      expect(storage.pendingQueue, isEmpty);

      final event = _event(child, id: 'ev-1', seq: 1, positionMs: 500000);
      final queued = service.enqueueChildIncrement(child, event);
      expect(queued.outcome, ProgressOutcome.accepted);
      expect(queued.message, 'queuedForMainWindow');
      expect(storage.pendingQueue.length, 1);
      // 待处理事件只含必要标识和进度，不含原始地址/令牌。
      final raw = storage.pendingQueue.single;
      expect(
        raw.keys.toSet().difference(PendingProgressEvent.jsonKeys.toSet()),
        isEmpty,
      );
      final rawText = raw.toString().toLowerCase();
      expect(rawText.contains('http://'), isFalse);
      expect(rawText.contains('https://'), isFalse);
      expect(rawText.contains('cookie'), isFalse);
      expect(rawText.contains('token'), isFalse);
      expect(rawText.contains('url'), isFalse);
      // 子窗口没有写正式成员状态。
      expect(storage.viewers, isEmpty);
      expect(storage.sessions, isEmpty);

      // 主窗口不可用：不重放、不修改状态。
      final unavailable = service.replayPendingQueue(
        mainWindowAvailable: false,
      );
      expect(unavailable.ran, isFalse);
      expect(unavailable.pendingAfter, 1);
      expect(storage.viewers, isEmpty);

      // 模拟重启 1：已应用但未确认（acknowledge=false）→ 正式状态生效一次，队列保留。
      final restarted1 = ViewerProgressService(storage: storage, auth: auth);
      final firstReplay = restarted1.replayPendingQueue(acknowledge: false);
      expect(firstReplay.ran, isTrue);
      expect(firstReplay.accepted, 1);
      expect(firstReplay.pendingAfter, 1);
      expect(
        restarted1.stateOf(_viewerA).records[target.key]!.positionMs,
        500000,
      );
      expect(restarted1.stateOf(_viewerA).appliedEventIds.length, 1);

      // 模拟重启 2：再次重放 → 幂等忽略，只生效一次。
      final restarted2 = ViewerProgressService(storage: storage, auth: auth);
      final secondReplay = restarted2.replayPendingQueue(acknowledge: true);
      expect(secondReplay.accepted, 0);
      expect(secondReplay.ignored, 1);
      expect(secondReplay.pendingAfter, 0);
      expect(
        secondReplay.decisions.single.reason,
        MergeReason.duplicateIgnored,
      );
      expect(
        restarted2.stateOf(_viewerA).records[target.key]!.positionMs,
        500000,
      );
      expect(restarted2.stateOf(_viewerA).appliedEventIds.length, 1);
      expect(storage.pendingQueue, isEmpty);

      // 队列清空后再重放无副作用。
      final thirdReplay = restarted2.replayPendingQueue(acknowledge: true);
      expect(thirdReplay.accepted, 0);
      expect(thirdReplay.ignored, 0);
      expect(thirdReplay.pendingAfter, 0);
      expect(
        restarted2.stateOf(_viewerA).records[target.key]!.positionMs,
        500000,
      );
    });

    test('C06 损坏事件隔离不阻塞其他会话，合法进度仍被应用', () {
      final auth = AuthorizationRegistry()
        ..authorize(_viewerA, credentialRef: 'ref-a')
        ..authorize(_viewerB, credentialRef: 'ref-b');
      final storage = InMemoryViewerStorage();
      final service = ViewerProgressService(storage: storage, auth: auth);
      service.registerLocalViewer(_viewerA);
      service.registerLocalViewer(_viewerB);
      final targetA = _target();
      final targetB = _target(site: 'site-beta', vod: '2002');

      final childA = service.registerChildSession(
        sessionId: 'child-a',
        viewerId: _viewerA,
        target: targetA,
      );
      final childB = service.registerChildSession(
        sessionId: 'child-b',
        viewerId: _viewerB,
        target: targetB,
      );
      service.enqueueChildIncrement(
        childA,
        _event(childA, id: 'a-1', seq: 1, positionMs: 111000),
      );
      service.enqueueChildIncrement(
        childB,
        _event(childB, id: 'b-1', seq: 1, positionMs: 222000),
      );

      // 模拟队列中出现损坏/结构不合法事件。
      storage.pendingQueue.insert(0, {
        'idempotencyId': 'bad-1',
        'sessionId': 'child-a',
        'seq': 'oops',
      });
      storage.pendingQueue.add({'broken': true});
      expect(PendingProgressEvent.tryFromJson({'broken': true}), isNull);
      expect(
        PendingProgressEvent.tryFromJson({
          'idempotencyId': 'bad-1',
          'sessionId': 'child-a',
          'seq': 'oops',
        }),
        isNull,
      );

      final summary = service.replayPendingQueue(mainWindowAvailable: true);
      expect(summary.ran, isTrue);
      expect(summary.quarantined, 2);
      expect(summary.accepted, 2);
      expect(summary.pendingAfter, 0);
      expect(storage.quarantined.length, 2);
      // 两个会话都生效，损坏项没有阻塞它们。
      expect(
        service.stateOf(_viewerA).records[targetA.key]!.positionMs,
        111000,
      );
      expect(
        service.stateOf(_viewerB).records[targetB.key]!.positionMs,
        222000,
      );
    });
  });

  group('C07 临时/无痕会话不落盘', () {
    test('C07 临时与无痕会话遇断线、退出、流转：各类持久化输出与队列均为空', () {
      // 实际覆盖接口：openSession / registerChildSession / submitEvent /
      // enqueueChildIncrement / transferSession / closeSession /
      // replayPendingQueue / exportBundle / stateOf 以及内存存储字段。
      // 未覆盖：真实 LocalStore、shared_preferences、磁盘、网络与窗口通道。
      for (final mode in [SessionMode.temporary, SessionMode.incognito]) {
        final auth = AuthorizationRegistry()
          ..authorize(_viewerA, credentialRef: 'ref-a');
        final storage = InMemoryViewerStorage();
        final service = ViewerProgressService(storage: storage, auth: auth);
        service.registerLocalViewer(_viewerA);
        final target = _target();

        final session = service.openSession(
          sessionId: 'ephemeral-${mode.name}',
          viewerId: _viewerA,
          target: target,
          mode: mode,
        );
        final child = service.registerChildSession(
          sessionId: 'ephemeral-child-${mode.name}',
          viewerId: _viewerA,
          target: target,
          mode: mode,
        );
        expect(session.isEphemeral, isTrue);
        expect(storage.sessions, isEmpty);
        expect(storage.childSessions, isEmpty);

        final event = _event(
          session,
          id: 'eph-${mode.name}-1',
          seq: 1,
          positionMs: 120000,
        );
        final childEvent = _event(
          child,
          id: 'eph-child-${mode.name}-1',
          seq: 1,
          positionMs: 120000,
        );

        final submitted = service.submitEvent(session, event);
        expect(submitted.outcome, ProgressOutcome.ignored);
        expect(submitted.reason, MergeReason.ephemeralNotPersisted);
        final enqueued = service.enqueueChildIncrement(child, childEvent);
        expect(enqueued.outcome, ProgressOutcome.ignored);
        expect(enqueued.reason, MergeReason.ephemeralNotPersisted);

        final transfer = service.transferSession(
          session: session,
          recipient: _viewerA,
          explicitlyBound: true,
          event: event,
        );
        expect(transfer.delivered, isFalse);
        expect(transfer.persisted, isFalse);
        expect(transfer.reason, MergeReason.ephemeralNotPersisted);
        expect(transfer.event, isNull);

        // 断线 / 退出。
        service.closeSession(session);
        service.closeSession(child);
        final replay = service.replayPendingQueue(mainWindowAvailable: true);
        expect(replay.accepted, 0);
        expect(replay.ignored, 0);
        expect(replay.pendingAfter, 0);

        final bundle = service.exportBundle(_viewerA);
        expect(bundle.records, isEmpty);
        expect(bundle.tombstones, isEmpty);
        final state = service.stateOf(_viewerA);
        expect(state.records, isEmpty);
        expect(state.tombstones, isEmpty);
        expect(state.writerSessions, isEmpty);
        expect(state.sessionLastSeq, isEmpty);
        expect(state.appliedEventIds, isEmpty);
        expect(storage.viewers, isEmpty);
        expect(storage.sessions, isEmpty);
        expect(storage.childSessions, isEmpty);
        expect(storage.pendingQueue, isEmpty);
        expect(storage.quarantined, isEmpty);
        expect(storage.transferDeliveries, isEmpty);
        expect(storage.pendingUnknownMemberBundles, isEmpty);
      }
    });

    test('C07 普通会话流转只有显式绑定且回给发起成员才落盘', () {
      final auth = AuthorizationRegistry()
        ..authorize(_viewerA, credentialRef: 'ref-a');
      final storage = InMemoryViewerStorage();
      final service = ViewerProgressService(storage: storage, auth: auth);
      service.registerLocalViewer(_viewerA);
      final target = _target();
      final session = service.openSession(
        sessionId: 'normal-transfer',
        viewerId: _viewerA,
        target: target,
      );
      final event = _event(session, id: 'normal-1', seq: 1, positionMs: 120000);

      final unbound = service.transferSession(
        session: session,
        recipient: _viewerA,
        explicitlyBound: false,
        event: event,
      );
      expect(unbound.delivered, isFalse);
      expect(unbound.persisted, isFalse);
      expect(unbound.reason, MergeReason.notPaired);
      expect(service.stateOf(_viewerA).records, isEmpty);

      final wrongRecipient = service.transferSession(
        session: session,
        recipient: _viewerB,
        explicitlyBound: true,
        event: event,
      );
      expect(wrongRecipient.delivered, isFalse);
      expect(wrongRecipient.persisted, isFalse);
      expect(wrongRecipient.reason, MergeReason.notPaired);
      expect(service.stateOf(_viewerA).records, isEmpty);

      final delivered = service.transferSession(
        session: session,
        recipient: _viewerA,
        explicitlyBound: true,
        event: event,
      );
      expect(delivered.delivered, isTrue);
      expect(delivered.persisted, isTrue);
      expect(delivered.reason, MergeReason.accepted);
      expect(service.stateOf(_viewerA).records[target.key]!.positionMs, 120000);
      expect(storage.transferDeliveries.length, 1);
      expect(storage.transferDeliveries.single['viewerId'], 'viewer-a');
    });
  });
}
