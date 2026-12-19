// 06C 服务器续播：本地/远端比较、用户选择与“本次播放”切集归属。
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/services/media/media_server_playback.dart';
import 'package:kniephos/services/media/media_server_service.dart';
import 'package:kniephos/services/media/media_server_sync_service.dart';

MediaServerLocalProgress _local({
  String itemId = 'item9',
  int positionMs = 300000,
  int durationMs = 600000,
  int updatedAtMs = 1000,
}) => MediaServerLocalProgress(
  itemId: itemId,
  positionMs: positionMs,
  durationMs: durationMs,
  played: positionMs >= durationMs * 0.95,
  updatedAtMs: updatedAtMs,
);

MediaServerRemoteProgress _remote({
  String itemId = 'item9',
  int positionMs = 300000,
  int durationMs = 600000,
  bool played = false,
  int updatedAtMs = 2000,
}) => MediaServerRemoteProgress(
  itemId: itemId,
  positionMs: positionMs,
  durationMs: durationMs,
  played: played,
  updatedAtMs: updatedAtMs,
);

void main() {
  test('远端更新时按远端恢复，本地更新时按本地恢复', () {
    final remote = _remote(updatedAtMs: 3000);
    final local = _local(positionMs: 120000, updatedAtMs: 1000);
    final decision = MediaServerSyncDecision(
      action: MediaServerSyncAction.pull,
      remote: remote,
      reason: '远端记录更新',
    );
    final plan = planMediaServerResume(decision: decision, local: local);
    expect(plan.action, MediaServerResumeAction.useRemote);
    expect(plan.positionMs, 300000);

    final pushDecision = MediaServerSyncDecision(
      action: MediaServerSyncAction.push,
      remote: remote,
      reason: '本地记录更新',
    );
    final localPlan = planMediaServerResume(
      decision: pushDecision,
      local: local.copyWithUpdatedAt(5000),
    );
    expect(localPlan.action, MediaServerResumeAction.useLocal);
    expect(localPlan.positionMs, 120000);
  });

  test('远端已看完、时间未知或两端冲突都要求用户选择', () {
    final playedRemote = _remote(
      positionMs: 600000,
      played: true,
      updatedAtMs: 3000,
    );
    final playedPlan = planMediaServerResume(
      decision: MediaServerSyncDecision(
        action: MediaServerSyncAction.choose,
        remote: playedRemote,
        reason: '远端已看完，请选择',
      ),
      local: _local(positionMs: 120000),
    );
    expect(playedPlan.action, MediaServerResumeAction.choose);
    expect(playedPlan.needsChoice, isTrue);

    final unknown = planMediaServerResume(
      decision: MediaServerSyncDecision(
        action: MediaServerSyncAction.choose,
        remote: _remote(positionMs: 90000, updatedAtMs: 0),
        reason: '时间未知',
      ),
      local: _local(positionMs: 120000, updatedAtMs: 0),
    );
    expect(unknown.action, MediaServerResumeAction.choose);

    final remoteZero = planMediaServerResume(
      decision: MediaServerSyncDecision(
        action: MediaServerSyncAction.pull,
        remote: _remote(positionMs: 0, updatedAtMs: 3000),
        reason: '远端更新',
      ),
      local: _local(positionMs: 120000),
    );
    expect(remoteZero.action, MediaServerResumeAction.fromStart);
    expect(remoteZero.positionMs, 0);
  });

  test('没有同步或两端一致时使用本地进度，已看完则从头', () {
    final local = _local(positionMs: 120000);
    final none = planMediaServerResume(
      decision: const MediaServerSyncDecision(
        action: MediaServerSyncAction.none,
        reason: '两端进度一致',
      ),
      local: local,
    );
    expect(none.action, MediaServerResumeAction.useLocal);
    expect(none.positionMs, 120000);

    final finished = planMediaServerResume(
      decision: const MediaServerSyncDecision(
        action: MediaServerSyncAction.none,
        reason: '两端一致',
      ),
      local: _local(positionMs: 600000),
    );
    expect(finished.action, MediaServerResumeAction.fromStart);

    final empty = planMediaServerResume(
      decision: const MediaServerSyncDecision(
        action: MediaServerSyncAction.none,
        reason: '没有进度',
      ),
      local: null,
    );
    expect(empty.action, MediaServerResumeAction.fromStart);
  });

  test('播放结束只取本次开始后写入的实际条目', () {
    final history = [
      const HistoryItem(
        key: 'media:server-1|item9',
        name: '第 1 集',
        updatedAt: 100,
        positionMs: 30000,
        durationMs: 600000,
      ),
      const HistoryItem(
        key: 'media:server-1|item10',
        name: '第 2 集',
        updatedAt: 2000,
        positionMs: 120000,
        durationMs: 600000,
      ),
    ];
    final outcome = resolveMediaServerPlaybackOutcome(
      history: history,
      serverId: 'server-1',
      itemIds: {'item9', 'item10'},
      startedAtMs: 1500,
    );
    expect(outcome, isNotNull);
    expect(outcome!.itemId, 'item10');
    expect(outcome.positionMs, 120000);
    expect(outcome.played, isFalse);
  });

  test('旧历史、其他服务器和其他条目都不算本次结束', () {
    final old = [
      const HistoryItem(
        key: 'media:server-1|item9',
        name: '第 1 集',
        updatedAt: 100,
        positionMs: 30000,
        durationMs: 600000,
      ),
      const HistoryItem(
        key: 'media:server-2|item10',
        name: '其他服务器',
        updatedAt: 3000,
        positionMs: 50000,
        durationMs: 600000,
      ),
    ];
    expect(
      resolveMediaServerPlaybackOutcome(
        history: old,
        serverId: 'server-1',
        itemIds: {'item9', 'item10'},
        startedAtMs: 1500,
      ),
      isNull,
    );
  });

  test('切集后以最后写入的条目为准，并识别已看完', () {
    final history = [
      const HistoryItem(
        key: 'media:server-1|item10',
        name: '第 2 集',
        updatedAt: 2000,
        positionMs: 10000,
        durationMs: 600000,
      ),
      const HistoryItem(
        key: 'media:server-1|item9',
        name: '第 1 集',
        updatedAt: 3000,
        positionMs: 600000,
        durationMs: 600000,
      ),
    ];
    final outcome = resolveMediaServerPlaybackOutcome(
      history: history,
      serverId: 'server-1',
      itemIds: {'item9', 'item10'},
      startedAtMs: 1500,
    );
    expect(outcome?.itemId, 'item9');
    expect(outcome?.played, isTrue);
  });

  test('切集后历史键仍是旧条目时，集名不符则拒绝归属', () {
    final history = [
      const HistoryItem(
        key: 'media:server-1|item9',
        name: '第 1 集',
        updatedAt: 3000,
        episodeName: '第 2 集',
        positionMs: 120000,
        durationMs: 600000,
      ),
    ];
    final outcome = resolveMediaServerPlaybackOutcome(
      history: history,
      serverId: 'server-1',
      itemIds: {'item9', 'item10'},
      startedAtMs: 1500,
      episodeLabels: const {'item9': '第 1 集', 'item10': '第 2 集'},
    );
    expect(outcome, isNull);

    final matched = resolveMediaServerPlaybackOutcome(
      history: [
        const HistoryItem(
          key: 'media:server-1|item10',
          name: '第 2 集',
          updatedAt: 3000,
          episodeName: '第 2 集',
          positionMs: 120000,
          durationMs: 600000,
        ),
      ],
      serverId: 'server-1',
      itemIds: {'item9', 'item10'},
      startedAtMs: 1500,
      episodeLabels: const {'item9': '第 1 集', 'item10': '第 2 集'},
    );
    expect(matched?.itemId, 'item10');
  });

  test('历史键与本地进度只按精确服务器条目读取', () {
    final history = [
      const HistoryItem(
        key: 'media:server-1|item9',
        name: '第 1 集',
        updatedAt: 1000,
        positionMs: 120000,
        durationMs: 600000,
      ),
    ];
    final local = localProgressOf(
      history,
      serverId: 'server-1',
      itemId: 'item9',
    );
    expect(local?.positionMs, 120000);
    expect(local?.played, isFalse);
    expect(
      localProgressOf(history, serverId: 'server-2', itemId: 'item9'),
      isNull,
    );
    expect(
      localProgressOf(history, serverId: 'server-1', itemId: 'item10'),
      isNull,
    );
  });
}

extension on MediaServerLocalProgress {
  MediaServerLocalProgress copyWithUpdatedAt(int updatedAtMs) =>
      MediaServerLocalProgress(
        itemId: itemId,
        positionMs: positionMs,
        durationMs: durationMs,
        played: played,
        updatedAtMs: updatedAtMs,
      );
}
