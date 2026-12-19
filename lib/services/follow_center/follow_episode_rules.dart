/// Pure rules for the MISA 04B follow center: update baselines, per-work
/// summaries, continue targets, auto-archive and trusted update events.
library;

import 'follow_book.dart';
import 'follow_models.dart';

/// How the primary "continue" action of a work should behave.
enum FollowContinueKind {
  /// Resume an unfinished trusted episode at its saved position.
  resume,

  /// Open the next unwatched regular episode from the beginning.
  nextUnwatched,

  /// The user must choose explicitly (open detail with `episodeId == null`).
  choice,

  /// All regular episodes watched while the show is not reliably ended.
  caughtUp,

  /// All regular episodes watched and the show is reliably ended.
  completed,
}

/// Why a work cannot be auto-continued and needs an explicit choice.
enum FollowChoiceReason {
  none,
  noTrustedEpisodes,
  untrustedEpisodes,
  missingOrder,
  duplicateOrder,
  orderGap,
  conflictingEpisode,
  progressConflict,
  progressUnavailable,
  nextUnavailable,
}

/// Result of the primary continue action for one work.
class FollowContinueTarget {
  const FollowContinueTarget({
    required this.kind,
    this.episodeId,
    this.episodeLabel,
    this.startMs = 0,
    this.reason = FollowChoiceReason.none,
    required this.message,
  });

  final FollowContinueKind kind;

  /// Target episode id for [FollowContinueKind.resume] /
  /// [FollowContinueKind.nextUnwatched]; `null` otherwise.
  final String? episodeId;
  final String? episodeLabel;
  final int startMs;
  final FollowChoiceReason reason;

  /// Short Chinese label suitable for buttons or status text.
  final String message;

  /// Whether tapping the action should open [episodeId] via `onOpen`.
  bool get canOpen =>
      kind == FollowContinueKind.resume ||
      kind == FollowContinueKind.nextUnwatched;

  /// Whether tapping the action should call `onOpen(workId, null, 0)`.
  bool get needsChoice => kind == FollowContinueKind.choice;

  /// Whether the show is fully watched (caught up or ended).
  bool get isFinished =>
      kind == FollowContinueKind.caughtUp ||
      kind == FollowContinueKind.completed;
}

/// Immutable summary of one work snapshot against a [FollowBook].
class FollowWorkSummary {
  const FollowWorkSummary({
    required this.work,
    required this.explicitStatus,
    required this.effectiveStatus,
    required this.groupId,
    required this.autoArchived,
    required this.trustedRegular,
    required this.regularUntrusted,
    required this.specials,
    required this.watchedCount,
    required this.unwatchedCount,
    required this.countsReliable,
    required this.availableUpTo,
    required this.lastSeen,
    required this.lastSeenIsProgress,
    required this.lastSeenAmbiguous,
    required this.progressCandidates,
    required this.sequenceIssue,
    required this.caughtUp,
    required this.endedReliably,
    required this.allWatchedClean,
    required this.target,
  });

  final FollowWork work;
  final FollowStatus? explicitStatus;
  final FollowStatus effectiveStatus;
  final String? groupId;

  /// True when [effectiveStatus] became [FollowStatus.completed] purely via
  /// the `autoArchiveEnded` preference (no explicit completed status).
  final bool autoArchived;

  /// Trusted regular episodes, de-duplicated by id and sorted by trusted
  /// order (unknown orders keep input order at the end).
  final List<FollowEpisode> trustedRegular;

  /// Regular episodes whose identity is not trusted (or whose id is empty).
  final List<FollowEpisode> regularUntrusted;

  /// Non-regular episodes (specials, trailers, extras).
  final List<FollowEpisode> specials;

  final int watchedCount;

  /// Number of trusted regular episodes not marked watched, or `null` when the
  /// count cannot be known reliably (no trusted identity or untrusted regular
  /// episodes exist). Never a fake zero.
  final int? unwatchedCount;

  /// True when [unwatchedCount] is a reliable count.
  final bool countsReliable;

  /// Highest-order trusted regular episode that is currently available.
  final FollowEpisode? availableUpTo;

  /// Last seen episode (unfinished progress first, otherwise latest watched).
  final FollowEpisode? lastSeen;

  /// Whether [lastSeen] refers to an unfinished in-progress episode.
  final bool lastSeenIsProgress;

  /// True when watch evidence exists but cannot be ordered unambiguously.
  final bool lastSeenAmbiguous;

  /// All trusted regular episodes with unfinished progress.
  final List<FollowEpisode> progressCandidates;

  /// Non-null when the trusted regular sequence is not clean enough for
  /// automatic next-episode selection / caught-up / archive decisions.
  final FollowChoiceReason? sequenceIssue;

  final bool caughtUp;
  final bool endedReliably;

  /// All trusted regular episodes are watched and the sequence is clean.
  final bool allWatchedClean;

  final FollowContinueTarget target;
}

/// Compares the current episode snapshot with the remembered baseline.
///
/// * Only trusted, available, regular episodes with a non-empty id are
///   eligible. Duplicate lines with the same id count once.
/// * On the first run (`initialized == false`) nothing is reported as new;
///   [nextKnown] records the baseline.
/// * Missing source data, empty details and temporarily unavailable episodes
///   never remove ids from [nextKnown], so a restored episode is not reported
///   again.
({Set<String> nextKnown, Set<String> added}) compareFollowEpisodes({
  required Set<String> known,
  required FollowWork current,
  required bool initialized,
}) {
  final eligible = <String>{};
  for (final episode in current.episodes) {
    if (episode.id.trim().isEmpty) continue;
    if (!episode.trusted || !episode.regular || !episode.available) continue;
    eligible.add(episode.id);
  }
  final nextKnown = <String>{...known, ...eligible};
  final added = initialized ? eligible.difference(known) : const <String>{};
  return (
    nextKnown: Set<String>.unmodifiable(nextKnown),
    added: Set<String>.unmodifiable(added),
  );
}

/// Runs one production-style update scan for a work: compares the baseline,
/// stores the union baseline, and records trusted new-episode events.
///
/// A can call this in its real update check. The returned [FollowBook] should
/// be persisted by the host; existing events are never duplicated.
({FollowBook book, Set<String> added, List<FollowUpdateEvent> events})
scanFollowUpdates({
  required FollowBook book,
  required FollowWork work,
  required DateTime now,
}) {
  final known = book.baselineFor(work.id);
  final initialized = book.hasBaseline(work.id);
  final result = compareFollowEpisodes(
    known: known,
    current: work,
    initialized: initialized,
  );
  final nowMs = now.millisecondsSinceEpoch;
  var next = book.updateBaseline(work.id, result.nextKnown, at: nowMs);
  if (result.added.isEmpty) {
    return (
      book: next,
      added: const <String>{},
      events: const <FollowUpdateEvent>[],
    );
  }
  final byId = <String, FollowEpisode>{};
  for (final episode in work.episodes) {
    if (episode.id.isNotEmpty) byId.putIfAbsent(episode.id, () => episode);
  }
  final events = <FollowUpdateEvent>[];
  for (final id in result.added) {
    final episode = byId[id];
    if (episode == null) continue;
    events.add(
      FollowUpdateEvent(
        workId: work.id,
        episodeId: id,
        detectedAt: nowMs,
        scheduledAt: episode.scheduledAt?.millisecondsSinceEpoch,
        estimated: episode.estimated,
      ),
    );
  }
  next = next.recordUpdateEvents(events);
  return (
    book: next,
    added: result.added,
    events: List<FollowUpdateEvent>.unmodifiable(events),
  );
}

class _CombinedEpisode {
  const _CombinedEpisode({required this.episode, required this.orderConflict});

  final FollowEpisode episode;
  final bool orderConflict;
}

class _ProgressPick {
  const _ProgressPick({this.episode, this.ambiguous = false});

  final FollowEpisode? episode;
  final bool ambiguous;
}

/// Builds the full rule summary for one work.
FollowWorkSummary summarizeFollowWork({
  required FollowWork work,
  required FollowBook book,
}) {
  final trustedRaw = <FollowEpisode>[];
  final untrustedRegular = <FollowEpisode>[];
  final specials = <FollowEpisode>[];

  for (final episode in work.episodes) {
    if (!episode.regular) {
      specials.add(episode);
      continue;
    }
    if (episode.trusted && episode.id.trim().isNotEmpty) {
      trustedRaw.add(episode);
    } else {
      untrustedRegular.add(episode);
    }
  }

  // De-duplicate trusted regular episodes by id (same episode across lines).
  final byId = <String, List<FollowEpisode>>{};
  for (final episode in trustedRaw) {
    byId.putIfAbsent(episode.id, () => []).add(episode);
  }
  final combined = <_CombinedEpisode>[];
  for (final group in byId.values) {
    combined.add(_combineSameId(group));
  }

  // Order the combined episodes: known orders ascending, unknown orders after.
  final indexed = <(int, _CombinedEpisode)>[
    for (var i = 0; i < combined.length; i++) (i, combined[i]),
  ];
  indexed.sort((a, b) {
    final orderA = a.$2.episode.order;
    final orderB = b.$2.episode.order;
    if (orderA != null && orderB != null) {
      final byOrder = orderA.compareTo(orderB);
      if (byOrder != 0) return byOrder;
      return a.$1.compareTo(b.$1);
    }
    if (orderA != null) return -1;
    if (orderB != null) return 1;
    return a.$1.compareTo(b.$1);
  });
  final trusted = <FollowEpisode>[for (final item in indexed) item.$2.episode];

  // Sequence diagnostics.
  var idOrderConflict = false;
  for (final item in combined) {
    if (item.orderConflict) idOrderConflict = true;
  }
  var anyMissingOrder = false;
  for (final episode in trusted) {
    if (episode.order == null) anyMissingOrder = true;
  }
  final orders = <int, List<String>>{};
  for (final episode in trusted) {
    final order = episode.order;
    if (order == null) continue;
    orders.putIfAbsent(order, () => []).add(episode.id);
  }
  var duplicateOrder = false;
  for (final ids in orders.values) {
    if (ids.length > 1) duplicateOrder = true;
  }
  var orderGap = false;
  final sortedOrders = orders.keys.toList()..sort();
  for (var i = 1; i < sortedOrders.length; i++) {
    if (sortedOrders[i] != sortedOrders[i - 1] + 1) {
      orderGap = true;
      break;
    }
  }

  FollowChoiceReason? sequenceIssue;
  if (trusted.isEmpty) {
    sequenceIssue = untrustedRegular.isNotEmpty
        ? FollowChoiceReason.untrustedEpisodes
        : FollowChoiceReason.noTrustedEpisodes;
  } else if (idOrderConflict) {
    sequenceIssue = FollowChoiceReason.conflictingEpisode;
  } else if (untrustedRegular.isNotEmpty) {
    sequenceIssue = FollowChoiceReason.untrustedEpisodes;
  } else if (anyMissingOrder) {
    sequenceIssue = FollowChoiceReason.missingOrder;
  } else if (duplicateOrder) {
    sequenceIssue = FollowChoiceReason.duplicateOrder;
  } else if (orderGap) {
    sequenceIssue = FollowChoiceReason.orderGap;
  }

  // Counts.
  final countsReliable = trusted.isNotEmpty && untrustedRegular.isEmpty;
  final watchedCount = trusted.where((e) => e.watched == true).length;
  final int? unwatchedCount = countsReliable
      ? trusted.where((e) => e.watched != true).length
      : null;

  // Available up to.
  FollowEpisode? availableUpTo;
  final availableTrusted = trusted.where((e) => e.available).toList();
  if (availableTrusted.isNotEmpty) {
    var computable = true;
    final seenOrders = <int>{};
    for (final episode in availableTrusted) {
      final order = episode.order;
      if (order == null || !seenOrders.add(order)) {
        computable = false;
        break;
      }
    }
    if (computable) {
      for (final item in combined) {
        if (item.orderConflict && item.episode.available) {
          computable = false;
          break;
        }
      }
    }
    if (computable) {
      availableUpTo = availableTrusted.reduce(
        (a, b) => (a.order! >= b.order!) ? a : b,
      );
    }
  }

  // Progress candidates.
  final progressCandidates = trusted
      .where((e) => _hasPartialProgress(e))
      .toList(growable: false);
  final progressPick = _pickProgress(progressCandidates);

  // Last seen.
  FollowEpisode? lastSeen;
  var lastSeenIsProgress = false;
  var lastSeenAmbiguous = false;
  if (progressCandidates.isNotEmpty) {
    lastSeenIsProgress = true;
    if (progressPick.ambiguous) {
      lastSeenAmbiguous = true;
    } else {
      lastSeen = progressPick.episode;
    }
  } else {
    final watchedEpisodes = trusted.where((e) => e.watched == true).toList();
    if (watchedEpisodes.isNotEmpty) {
      final withTime = watchedEpisodes
          .where((e) => e.lastPlayedAt != null)
          .toList();
      if (withTime.isNotEmpty) {
        final latest = _latestTime(withTime);
        final top = withTime.where((e) => e.lastPlayedAt == latest).toList();
        if (top.length == 1) {
          lastSeen = top.first;
        } else if (top.every((e) => e.order != null) &&
            top.map((e) => e.order).toSet().length == top.length) {
          lastSeen = top.reduce((a, b) => a.order! >= b.order! ? a : b);
        } else {
          lastSeenAmbiguous = true;
        }
      } else {
        final ordersUnique =
            watchedEpisodes.every((e) => e.order != null) &&
            watchedEpisodes.map((e) => e.order).toSet().length ==
                watchedEpisodes.length;
        if (ordersUnique) {
          lastSeen = watchedEpisodes.reduce(
            (a, b) => a.order! >= b.order! ? a : b,
          );
        } else {
          lastSeenAmbiguous = true;
        }
      }
    }
  }

  // Target.
  final endedReliably = work.ended == true;
  final allWatchedClean =
      sequenceIssue == null &&
      countsReliable &&
      trusted.isNotEmpty &&
      trusted.every((e) => e.watched == true);

  FollowContinueTarget target;
  if (progressCandidates.isNotEmpty) {
    if (progressPick.ambiguous) {
      target = _choiceTarget(
        FollowChoiceReason.progressConflict,
        '有多条观看进度，请选择要继续的剧集',
      );
    } else {
      final chosen = progressPick.episode!;
      final chosenCombined = combined.firstWhere(
        (item) => item.episode.id == chosen.id,
      );
      final chosenOrderDuplicated =
          chosen.order != null && (orders[chosen.order]?.length ?? 0) > 1;
      if (chosenCombined.orderConflict) {
        target = _choiceTarget(
          FollowChoiceReason.conflictingEpisode,
          '剧集版本信息冲突，请明确选择',
        );
      } else if (chosenOrderDuplicated) {
        target = _choiceTarget(
          FollowChoiceReason.duplicateOrder,
          '剧集顺序冲突，请明确选择',
        );
      } else if (!chosen.available) {
        target = _choiceTarget(
          FollowChoiceReason.progressUnavailable,
          '上次观看的剧集当前不可用，请选择剧集',
        );
      } else {
        target = FollowContinueTarget(
          kind: FollowContinueKind.resume,
          episodeId: chosen.id,
          episodeLabel: chosen.label,
          startMs: chosen.positionMs,
          message: '继续观看 ${chosen.label}',
        );
      }
    }
  } else if (sequenceIssue != null) {
    target = _choiceTarget(sequenceIssue, _sequenceMessage(sequenceIssue));
  } else if (trusted.every((e) => e.watched == true)) {
    if (endedReliably) {
      target = FollowContinueTarget(
        kind: FollowContinueKind.completed,
        message: '已完结，共 ${trusted.length} 集',
      );
    } else {
      target = const FollowContinueTarget(
        kind: FollowContinueKind.caughtUp,
        message: '已追平，等待更新',
      );
    }
  } else {
    final next = trusted.firstWhere((e) => e.watched != true);
    if (next.available) {
      target = FollowContinueTarget(
        kind: FollowContinueKind.nextUnwatched,
        episodeId: next.id,
        episodeLabel: next.label,
        startMs: 0,
        message: '继续观看 ${next.label}',
      );
    } else {
      target = _choiceTarget(
        FollowChoiceReason.nextUnavailable,
        '下一集当前不可用，请选择剧集',
      );
    }
  }

  // Effective status + auto archive.
  final explicit = book.explicitStatusFor(work.id);
  var effective = explicit;
  if (effective == null) {
    final hasEvidence = watchedCount > 0 || progressCandidates.isNotEmpty;
    effective = hasEvidence ? FollowStatus.watching : FollowStatus.wantToWatch;
  }
  var autoArchived = false;
  if (book.autoArchiveEnded &&
      endedReliably &&
      allWatchedClean &&
      effective == FollowStatus.watching) {
    effective = FollowStatus.completed;
    autoArchived = explicit != FollowStatus.completed;
  }

  return FollowWorkSummary(
    work: work,
    explicitStatus: explicit,
    effectiveStatus: effective,
    groupId: book.groupIdFor(work.id),
    autoArchived: autoArchived,
    trustedRegular: List<FollowEpisode>.unmodifiable(trusted),
    regularUntrusted: List<FollowEpisode>.unmodifiable(untrustedRegular),
    specials: List<FollowEpisode>.unmodifiable(specials),
    watchedCount: watchedCount,
    unwatchedCount: unwatchedCount,
    countsReliable: countsReliable,
    availableUpTo: availableUpTo,
    lastSeen: lastSeen,
    lastSeenIsProgress: lastSeenIsProgress,
    lastSeenAmbiguous: lastSeenAmbiguous,
    progressCandidates: progressCandidates,
    sequenceIssue: sequenceIssue,
    caughtUp: target.kind == FollowContinueKind.caughtUp,
    endedReliably: endedReliably,
    allWatchedClean: allWatchedClean,
    target: target,
  );
}

bool _hasPartialProgress(FollowEpisode episode) {
  if (episode.watched == true) return false;
  if (episode.durationMs <= 0) return false;
  if (episode.positionMs <= 0) return false;
  return episode.positionMs < episode.durationMs;
}

DateTime _latestTime(List<FollowEpisode> episodes) {
  var latest = episodes.first.lastPlayedAt!;
  for (final episode in episodes.skip(1)) {
    final time = episode.lastPlayedAt!;
    if (time.isAfter(latest)) latest = time;
  }
  return latest;
}

_ProgressPick _pickProgress(List<FollowEpisode> candidates) {
  if (candidates.isEmpty) return const _ProgressPick();
  if (candidates.length == 1) return _ProgressPick(episode: candidates.first);
  // Multiple candidates need complete, distinct timestamps.
  for (final candidate in candidates) {
    if (candidate.lastPlayedAt == null) {
      return const _ProgressPick(ambiguous: true);
    }
  }
  final latest = _latestTime(candidates);
  final top = candidates.where((e) => e.lastPlayedAt == latest).toList();
  if (top.length != 1) return const _ProgressPick(ambiguous: true);
  return _ProgressPick(episode: top.first);
}

_CombinedEpisode _combineSameId(List<FollowEpisode> group) {
  if (group.length == 1) {
    return _CombinedEpisode(episode: group.first, orderConflict: false);
  }
  final nonNullOrders = <int>{};
  for (final episode in group) {
    final order = episode.order;
    if (order != null) nonNullOrders.add(order);
  }
  final orderConflict = nonNullOrders.length > 1;
  int? order;
  for (final episode in group) {
    if (episode.order != null) {
      order = episode.order;
      break;
    }
  }
  final available = group.any((e) => e.available);
  bool? watched;
  if (group.any((e) => e.watched == true)) {
    watched = true;
  } else if (group.any((e) => e.watched == false)) {
    watched = false;
  }
  String label = '';
  for (final episode in group) {
    if (episode.label.trim().isNotEmpty) {
      label = episode.label;
      break;
    }
  }
  // Progress: use the line with trusted partial progress and latest time.
  FollowEpisode? progressSource;
  for (final episode in group) {
    if (episode.durationMs > 0 && episode.positionMs > 0) {
      final current = progressSource;
      if (current == null) {
        progressSource = episode;
      } else {
        final currentTime = current.lastPlayedAt;
        final nextTime = episode.lastPlayedAt;
        if (nextTime != null &&
            (currentTime == null || nextTime.isAfter(currentTime))) {
          progressSource = episode;
        }
      }
    }
  }
  DateTime? lastPlayedAt;
  for (final episode in group) {
    final time = episode.lastPlayedAt;
    if (time != null && (lastPlayedAt == null || time.isAfter(lastPlayedAt))) {
      lastPlayedAt = time;
    }
  }
  DateTime? scheduledAt;
  var estimated = false;
  for (final episode in group) {
    if (episode.scheduledAt != null) {
      scheduledAt = episode.scheduledAt;
      estimated = episode.estimated;
      break;
    }
  }
  final result = (
    id: group.first.id,
    label: label.isEmpty ? group.first.label : label,
    order: order,
    regular: true,
    trusted: true,
    available: available,
    watched: watched,
    positionMs: progressSource?.positionMs ?? 0,
    durationMs: progressSource?.durationMs ?? 0,
    lastPlayedAt: lastPlayedAt,
    scheduledAt: scheduledAt,
    estimated: estimated,
  );
  return _CombinedEpisode(episode: result, orderConflict: orderConflict);
}

FollowContinueTarget _choiceTarget(FollowChoiceReason reason, String message) {
  return FollowContinueTarget(
    kind: FollowContinueKind.choice,
    reason: reason,
    message: message,
  );
}

String _sequenceMessage(FollowChoiceReason reason) {
  return switch (reason) {
    FollowChoiceReason.noTrustedEpisodes => '暂无可信剧集信息，请进入详情选择',
    FollowChoiceReason.untrustedEpisodes => '有身份待确认的剧集，请明确选择',
    FollowChoiceReason.missingOrder => '剧集顺序未知，请明确选择',
    FollowChoiceReason.duplicateOrder => '剧集顺序冲突，请明确选择',
    FollowChoiceReason.orderGap => '正片集数不连续，请明确选择',
    FollowChoiceReason.conflictingEpisode => '剧集版本信息冲突，请明确选择',
    FollowChoiceReason.progressConflict => '有多条观看进度，请选择要继续的剧集',
    FollowChoiceReason.progressUnavailable => '上次观看的剧集当前不可用，请选择剧集',
    FollowChoiceReason.nextUnavailable => '下一集当前不可用，请选择剧集',
    FollowChoiceReason.none => '请选择剧集',
  };
}
