/// Pure episode rules: update baseline, continue targets, counts, caught-up
/// vs ended, auto archive and trusted update events.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';

import 'follow_harness.dart';

void main() {
  final t0 = DateTime(2026, 12, 18, 10, 0);

  group('compareFollowEpisodes', () {
    test('first baseline never reports old episodes as new', () {
      final work = followWork(
        id: 'w1',
        title: '剧',
        episodes: <FollowEpisode>[
          ep(id: 'e1', order: 1),
          ep(id: 'e1', order: 1), // duplicate line
          ep(id: 'e2', order: 2, regular: false), // special
          ep(id: 'e3', order: 3, trusted: false), // untrusted identity
          ep(id: 'e4', order: 4, available: false), // temporarily unavailable
        ],
      );
      final first = compareFollowEpisodes(
        known: const <String>{},
        current: work,
        initialized: false,
      );
      expect(first.nextKnown, <String>{'e1'});
      expect(first.added, isEmpty);

      final withNew = followWork(
        id: 'w1',
        title: '剧',
        episodes: <FollowEpisode>[
          ...work.episodes,
          ep(id: 'e5', order: 5),
          ep(id: 'e5', order: 5), // duplicate line counts once
        ],
      );
      final second = compareFollowEpisodes(
        known: first.nextKnown,
        current: withNew,
        initialized: true,
      );
      expect(second.added, <String>{'e5'});
      expect(second.nextKnown, <String>{'e1', 'e5'});
    });

    test('only trusted available regular episodes can be added', () {
      final work = followWork(
        id: 'w1',
        title: '剧',
        episodes: <FollowEpisode>[
          ep(id: 'e1', order: 1),
          ep(id: 's1', order: 2, regular: false),
          ep(id: 'u1', order: 3, trusted: false),
          ep(id: 'n1', order: 4, available: false),
          ep(id: 'e1', order: 1, available: false), // duplicate id, other line
        ],
      );
      final result = compareFollowEpisodes(
        known: const <String>{},
        current: work,
        initialized: true,
      );
      expect(result.added, <String>{'e1'});
      expect(result.nextKnown, <String>{'e1'});
    });

    test(
      'missing source and temporary removal never clear memory or re-add',
      () {
        final work = followWork(
          id: 'w1',
          title: '剧',
          episodes: <FollowEpisode>[
            ep(id: 'e1', order: 1),
            ep(id: 'e2', order: 2),
            ep(id: 'e3', order: 3),
          ],
        );
        final baseline = compareFollowEpisodes(
          known: const <String>{},
          current: work,
          initialized: false,
        );
        expect(baseline.nextKnown, <String>{'e1', 'e2', 'e3'});

        // Missing source / empty details: memory preserved, nothing added.
        final empty = followWork(id: 'w1', title: '剧', episodes: const []);
        final missing = compareFollowEpisodes(
          known: baseline.nextKnown,
          current: empty,
          initialized: true,
        );
        expect(missing.nextKnown, <String>{'e1', 'e2', 'e3'});
        expect(missing.added, isEmpty);

        // Episode temporarily unavailable: memory preserved.
        final removed = followWork(
          id: 'w1',
          title: '剧',
          episodes: <FollowEpisode>[
            ep(id: 'e1', order: 1),
            ep(id: 'e2', order: 2),
            ep(id: 'e3', order: 3, available: false),
          ],
        );
        final duringRemoval = compareFollowEpisodes(
          known: missing.nextKnown,
          current: removed,
          initialized: true,
        );
        expect(duringRemoval.nextKnown, <String>{'e1', 'e2', 'e3'});
        expect(duringRemoval.added, isEmpty);

        // Restored: still not reported as new.
        final restored = compareFollowEpisodes(
          known: duringRemoval.nextKnown,
          current: work,
          initialized: true,
        );
        expect(restored.nextKnown, <String>{'e1', 'e2', 'e3'});
        expect(restored.added, isEmpty);
      },
    );

    test(
      'note edits, reversed order, duplicate lines and specials are not new',
      () {
        final work = followWork(
          id: 'w1',
          title: '剧',
          episodes: <FollowEpisode>[
            ep(id: 'e1', order: 1),
            ep(id: 'e2', order: 2),
            ep(id: 'e3', order: 3),
          ],
        );
        final known = compareFollowEpisodes(
          known: const <String>{},
          current: work,
          initialized: false,
        ).nextKnown;
        final changed = followWork(
          id: 'w1',
          title: '剧（新备注）',
          episodes: <FollowEpisode>[
            ep(id: 'e3', order: 3, label: '第3集 改备注'),
            ep(id: 'e2', order: 2),
            ep(id: 'e1', order: 1),
            ep(id: 'e3', order: 3), // duplicate line
            ep(id: 'sp1', order: 4, regular: false), // new special
          ],
        );
        final result = compareFollowEpisodes(
          known: known,
          current: changed,
          initialized: true,
        );
        expect(result.added, isEmpty);
        expect(result.nextKnown, <String>{'e1', 'e2', 'e3'});
      },
    );

    test(
      'season two, another profile and another subscription are independent',
      () {
        final season1 = followWork(
          id: 'w1-s1',
          title: '剧 第一季',
          episodes: numberedEpisodes(1, 16, prefix: 's1e'),
        );
        final season2 = followWork(
          id: 'w1-s2',
          title: '剧 第二季',
          episodes: <FollowEpisode>[
            ...numberedEpisodes(1, 15, prefix: 's2e'),
            ep(id: 's2e16', order: 16, watched: false),
          ],
        );
        final s1Known = compareFollowEpisodes(
          known: const <String>{},
          current: season1,
          initialized: false,
        ).nextKnown;
        // A new profile / subscription starts from an empty book: baseline, no new.
        final s2First = compareFollowEpisodes(
          known: const <String>{},
          current: season2,
          initialized: false,
        );
        expect(s2First.added, isEmpty);
        expect(s2First.nextKnown, hasLength(16));
        expect(s1Known.contains('s2e16'), isFalse);

        // Season 2 gets episode 17: independent from season 1's memory.
        final s2Updated = followWork(
          id: 'w1-s2',
          title: '剧 第二季',
          episodes: <FollowEpisode>[
            ...season2.episodes,
            ep(id: 's2e17', order: 17),
          ],
        );
        final s2Second = compareFollowEpisodes(
          known: s2First.nextKnown,
          current: s2Updated,
          initialized: true,
        );
        expect(s2Second.added, <String>{'s2e17'});
        // Another book for season 1 does not see season 2's new episode.
        final s1Again = compareFollowEpisodes(
          known: s1Known,
          current: season1,
          initialized: true,
        );
        expect(s1Again.added, isEmpty);
      },
    );
  });

  group('summaries: continue target and counts', () {
    test(
      '16 watched while airing -> caught up; new episode -> next unwatched',
      () {
        final allWatched = summarizeFollowWork(
          work: sampleSixteen(watched: true, ended: false),
          book: FollowBook.empty(),
        );
        expect(allWatched.caughtUp, isTrue);
        expect(allWatched.allWatchedClean, isTrue);
        expect(allWatched.unwatchedCount, 0);
        expect(allWatched.watchedCount, 16);
        expect(allWatched.target.kind, FollowContinueKind.caughtUp);
        expect(allWatched.target.message, '已追平，等待更新');
        expect(allWatched.effectiveStatus, FollowStatus.watching);
        expect(allWatched.lastSeen?.id, 'e16');
        expect(allWatched.availableUpTo?.id, 'e16');
        expect(allWatched.endedReliably, isFalse);

        final with17 = sampleSixteen(
          watched: true,
          ended: false,
          extra: <FollowEpisode>[ep(id: 'e17', order: 17)],
        );
        final summary = summarizeFollowWork(
          work: with17,
          book: FollowBook.empty(),
        );
        expect(summary.caughtUp, isFalse);
        expect(summary.unwatchedCount, 1);
        expect(summary.availableUpTo?.id, 'e17');
        expect(summary.target.kind, FollowContinueKind.nextUnwatched);
        expect(summary.target.episodeId, 'e17');
        expect(summary.target.startMs, 0);
        expect(summary.lastSeen?.id, 'e16');

        final partial = sampleSixteen(
          watched: true,
          ended: false,
          extra: <FollowEpisode>[
            ep(
              id: 'e17',
              order: 17,
              positionMs: 600000,
              durationMs: 2700000,
              lastPlayedAt: t0,
            ),
          ],
        );
        final resumed = summarizeFollowWork(
          work: partial,
          book: FollowBook.empty(),
        );
        expect(resumed.target.kind, FollowContinueKind.resume);
        expect(resumed.target.episodeId, 'e17');
        expect(resumed.target.startMs, 600000);
        expect(resumed.lastSeen?.id, 'e17');
        expect(resumed.lastSeenIsProgress, isTrue);
        expect(resumed.unwatchedCount, 1);
        expect(resumed.effectiveStatus, FollowStatus.watching);
      },
    );

    test('watched -> unwatched immediately fixes count and target', () {
      final allWatched = sampleSixteen(watched: true, ended: false);
      final unwatched16 = summarizeFollowWork(
        work: followWork(
          id: allWatched.id,
          title: allWatched.title,
          ended: false,
          episodes: <FollowEpisode>[
            for (final episode in allWatched.episodes)
              if (episode.id == 'e16')
                ep(
                  id: 'e16',
                  order: 16,
                  watched: false,
                  positionMs: 2700000,
                  durationMs: 2700000,
                )
              else
                episode,
          ],
        ),
        book: FollowBook.empty(),
      );
      expect(unwatched16.caughtUp, isFalse);
      expect(unwatched16.unwatchedCount, 1);
      expect(unwatched16.watchedCount, 15);
      expect(unwatched16.target.kind, FollowContinueKind.nextUnwatched);
      expect(unwatched16.target.episodeId, 'e16');
      expect(unwatched16.target.startMs, 0);
      expect(unwatched16.lastSeen?.id, 'e15');
    });

    test(
      'multiple progress candidates prefer latest lastPlayedAt, else choice',
      () {
        FollowWork workWithProgress({
          DateTime? t5,
          DateTime? t7,
          bool e7Available = true,
        }) {
          return sampleSixteen(
            watchedFor: (order) => order <= 4 ? true : null,
            ended: false,
            extra: <FollowEpisode>[],
          ).let((base) {
            return followWork(
              id: base.id,
              title: base.title,
              ended: false,
              episodes: <FollowEpisode>[
                for (final episode in base.episodes)
                  if (episode.order == 5)
                    ep(
                      id: 'e5',
                      order: 5,
                      positionMs: 300000,
                      durationMs: 2700000,
                      lastPlayedAt: t5,
                    )
                  else if (episode.order == 7)
                    ep(
                      id: 'e7',
                      order: 7,
                      positionMs: 900000,
                      durationMs: 2700000,
                      lastPlayedAt: t7,
                      available: e7Available,
                    )
                  else
                    episode,
              ],
            );
          });
        }

        final later7 = summarizeFollowWork(
          work: workWithProgress(
            t5: DateTime(2026, 12, 17, 20),
            t7: DateTime(2026, 12, 18, 9),
          ),
          book: FollowBook.empty(),
        );
        expect(later7.target.kind, FollowContinueKind.resume);
        expect(later7.target.episodeId, 'e7');
        expect(later7.target.startMs, 900000);
        expect(later7.lastSeen?.id, 'e7');
        expect(later7.progressCandidates, hasLength(2));

        final later5 = summarizeFollowWork(
          work: workWithProgress(
            t5: DateTime(2026, 12, 18, 9),
            t7: DateTime(2026, 12, 17, 20),
          ),
          book: FollowBook.empty(),
        );
        expect(later5.target.episodeId, 'e5');

        final missingTimes = summarizeFollowWork(
          work: workWithProgress(),
          book: FollowBook.empty(),
        );
        expect(missingTimes.target.kind, FollowContinueKind.choice);
        expect(missingTimes.target.reason, FollowChoiceReason.progressConflict);
        expect(missingTimes.lastSeen, isNull);
        expect(missingTimes.lastSeenAmbiguous, isTrue);

        final sameTime = summarizeFollowWork(
          work: workWithProgress(
            t5: DateTime(2026, 12, 18, 9),
            t7: DateTime(2026, 12, 18, 9),
          ),
          book: FollowBook.empty(),
        );
        expect(sameTime.target.reason, FollowChoiceReason.progressConflict);

        final oneMissing = summarizeFollowWork(
          work: workWithProgress(t7: DateTime(2026, 12, 18, 9)),
          book: FollowBook.empty(),
        );
        expect(oneMissing.target.reason, FollowChoiceReason.progressConflict);

        final unavailable = summarizeFollowWork(
          work: workWithProgress(
            t5: DateTime(2026, 12, 17, 20),
            t7: DateTime(2026, 12, 18, 9),
            e7Available: false,
          ),
          book: FollowBook.empty(),
        );
        expect(unavailable.target.kind, FollowContinueKind.choice);
        expect(
          unavailable.target.reason,
          FollowChoiceReason.progressUnavailable,
        );
      },
    );

    test(
      'missing identity, missing order, conflicts and gaps require a choice',
      () {
        // No trusted episodes at all.
        final untrustedOnly = summarizeFollowWork(
          work: followWork(
            id: 'w1',
            title: '剧',
            episodes: <FollowEpisode>[
              ep(id: 'u1', order: 1, trusted: false),
              ep(id: 'u2', order: 2, trusted: false),
            ],
          ),
          book: FollowBook.empty(),
        );
        expect(untrustedOnly.target.kind, FollowContinueKind.choice);
        expect(
          untrustedOnly.target.reason,
          FollowChoiceReason.untrustedEpisodes,
        );
        expect(untrustedOnly.unwatchedCount, isNull);
        expect(untrustedOnly.countsReliable, isFalse);
        expect(untrustedOnly.availableUpTo, isNull);
        expect(untrustedOnly.effectiveStatus, FollowStatus.wantToWatch);

        // Empty / specials-only.
        final empty = summarizeFollowWork(
          work: followWork(id: 'w1', title: '剧', episodes: const []),
          book: FollowBook.empty(),
        );
        expect(empty.target.kind, FollowContinueKind.choice);
        expect(empty.target.reason, FollowChoiceReason.noTrustedEpisodes);
        expect(empty.unwatchedCount, isNull);

        final specialsOnly = summarizeFollowWork(
          work: followWork(
            id: 'w1',
            title: '剧',
            episodes: <FollowEpisode>[ep(id: 's1', order: 1, regular: false)],
          ),
          book: FollowBook.empty(),
        );
        expect(
          specialsOnly.target.reason,
          FollowChoiceReason.noTrustedEpisodes,
        );
        expect(specialsOnly.unwatchedCount, isNull);

        // Missing order.
        final missingOrder = summarizeFollowWork(
          work: followWork(
            id: 'w1',
            title: '剧',
            episodes: <FollowEpisode>[
              ep(id: 'e1', order: null, watched: true),
              ep(id: 'e2', order: null),
            ],
          ),
          book: FollowBook.empty(),
        );
        expect(missingOrder.target.kind, FollowContinueKind.choice);
        expect(missingOrder.target.reason, FollowChoiceReason.missingOrder);
        expect(missingOrder.unwatchedCount, 1);
        expect(missingOrder.availableUpTo, isNull);

        // Duplicate order between different ids.
        final duplicateOrder = summarizeFollowWork(
          work: followWork(
            id: 'w1',
            title: '剧',
            episodes: <FollowEpisode>[
              ep(id: 'e1', order: 1, watched: true),
              ep(id: 'e2', order: 1),
            ],
          ),
          book: FollowBook.empty(),
        );
        expect(duplicateOrder.target.reason, FollowChoiceReason.duplicateOrder);
        expect(duplicateOrder.availableUpTo, isNull);

        // Gap: 1, 2, 4.
        final gap = summarizeFollowWork(
          work: followWork(
            id: 'w1',
            title: '剧',
            ended: true,
            episodes: <FollowEpisode>[
              ep(id: 'e1', order: 1, watched: true),
              ep(id: 'e2', order: 2, watched: true),
              ep(id: 'e4', order: 4, watched: true),
            ],
          ),
          book: FollowBook.empty().withPreferences(
            autoArchiveEnded: true,
            at: 1,
          ),
        );
        expect(gap.target.kind, FollowContinueKind.choice);
        expect(gap.target.reason, FollowChoiceReason.orderGap);
        expect(gap.caughtUp, isFalse);
        expect(gap.allWatchedClean, isFalse);
        expect(gap.autoArchived, isFalse);
        expect(gap.effectiveStatus, FollowStatus.watching);

        // Next unwatched is unavailable: never jump ahead to a later episode.
        final nextUnavailable = summarizeFollowWork(
          work: followWork(
            id: 'w1',
            title: '剧',
            episodes: <FollowEpisode>[
              ep(id: 'e1', order: 1, watched: true),
              ep(id: 'e2', order: 2, watched: true),
              ep(id: 'e3', order: 3, available: false),
              ep(id: 'e4', order: 4),
            ],
          ),
          book: FollowBook.empty(),
        );
        expect(nextUnavailable.target.kind, FollowContinueKind.choice);
        expect(
          nextUnavailable.target.reason,
          FollowChoiceReason.nextUnavailable,
        );
        expect(nextUnavailable.unwatchedCount, 2);
        expect(nextUnavailable.availableUpTo?.id, 'e4');
      },
    );

    test(
      'untrusted regular episodes make counts unknown and block caught-up',
      () {
        final summary = summarizeFollowWork(
          work: followWork(
            id: 'w1',
            title: '剧',
            ended: false,
            episodes: <FollowEpisode>[
              ...numberedEpisodes(1, 16, watched: true),
              ep(id: 'u17', order: 17, trusted: false),
            ],
          ),
          book: FollowBook.empty(),
        );
        expect(summary.countsReliable, isFalse);
        expect(summary.unwatchedCount, isNull);
        expect(summary.watchedCount, 16);
        expect(summary.target.kind, FollowContinueKind.choice);
        expect(summary.target.reason, FollowChoiceReason.untrustedEpisodes);
        expect(summary.caughtUp, isFalse);
        expect(summary.regularUntrusted, hasLength(1));

        // Trusted progress still resumes even if another untrusted regular exists.
        final withProgress = summarizeFollowWork(
          work: followWork(
            id: 'w1',
            title: '剧',
            episodes: <FollowEpisode>[
              ep(id: 'e1', order: 1, positionMs: 1000, durationMs: 10000),
              ep(id: 'u2', order: 2, trusted: false),
            ],
          ),
          book: FollowBook.empty(),
        );
        expect(withProgress.target.kind, FollowContinueKind.resume);
        expect(withProgress.target.episodeId, 'e1');
        expect(withProgress.unwatchedCount, isNull);
      },
    );

    test(
      'duplicate lines with the same id count once and combine evidence',
      () {
        final work = followWork(
          id: 'w1',
          title: '剧',
          episodes: <FollowEpisode>[
            ...numberedEpisodes(1, 16, watched: true),
            ep(id: 'e17', order: 17, available: false),
            ep(id: 'e17', order: 17, available: true),
            ep(id: 'e17', order: 17, watched: true, available: true),
          ],
        );
        final summary = summarizeFollowWork(
          work: work,
          book: FollowBook.empty(),
        );
        expect(summary.trustedRegular, hasLength(17));
        expect(summary.watchedCount, 17);
        expect(summary.unwatchedCount, 0);
        expect(summary.caughtUp, isTrue);
        expect(summary.target.kind, FollowContinueKind.caughtUp);

        // Same id with conflicting orders is an identity conflict.
        final conflict = summarizeFollowWork(
          work: followWork(
            id: 'w1',
            title: '剧',
            episodes: <FollowEpisode>[
              ep(id: 'e1', order: 1),
              ep(id: 'e1', order: 2),
            ],
          ),
          book: FollowBook.empty(),
        );
        expect(conflict.sequenceIssue, FollowChoiceReason.conflictingEpisode);
        expect(conflict.target.kind, FollowContinueKind.choice);
        expect(conflict.target.reason, FollowChoiceReason.conflictingEpisode);
        expect(conflict.availableUpTo, isNull);
      },
    );

    test('specials are excluded from counts and never block caught up', () {
      final summary = summarizeFollowWork(
        work: followWork(
          id: 'w1',
          title: '剧',
          ended: false,
          episodes: <FollowEpisode>[
            ep(id: 'e1', order: 1, watched: true),
            ep(id: 'e2', order: 2, watched: true),
            ep(id: 'sp1', order: 3, regular: false),
            ep(id: 'sp2', order: 4, regular: false, watched: false),
          ],
        ),
        book: FollowBook.empty(),
      );
      expect(summary.trustedRegular, hasLength(2));
      expect(summary.specials, hasLength(2));
      expect(summary.unwatchedCount, 0);
      expect(summary.caughtUp, isTrue);
      expect(summary.target.kind, FollowContinueKind.caughtUp);
    });

    test('watched last-seen uses lastPlayedAt, then order', () {
      final work = followWork(
        id: 'w1',
        title: '剧',
        episodes: <FollowEpisode>[
          ep(
            id: 'e1',
            order: 1,
            watched: true,
            lastPlayedAt: DateTime(2026, 12, 18, 9),
          ),
          ep(
            id: 'e2',
            order: 2,
            watched: true,
            lastPlayedAt: DateTime(2026, 12, 18, 10),
          ),
          ep(
            id: 'e3',
            order: 3,
            watched: true,
            lastPlayedAt: DateTime(2026, 12, 17, 8),
          ),
        ],
        ended: false,
      );
      final summary = summarizeFollowWork(work: work, book: FollowBook.empty());
      expect(summary.lastSeen?.id, 'e2');
      expect(summary.lastSeenIsProgress, isFalse);
      expect(summary.caughtUp, isTrue);
    });
  });

  group('status derivation, ended and auto archive', () {
    test(
      'caught up vs ended are separate; archive needs evidence and pref',
      () {
        final caughtUp = summarizeFollowWork(
          work: sampleSixteen(watched: true, ended: false),
          book: FollowBook.empty().withPreferences(
            autoArchiveEnded: true,
            at: 1,
          ),
        );
        expect(caughtUp.caughtUp, isTrue);
        expect(caughtUp.endedReliably, isFalse);
        expect(caughtUp.autoArchived, isFalse);
        expect(caughtUp.effectiveStatus, FollowStatus.watching);
        expect(caughtUp.target.kind, FollowContinueKind.caughtUp);

        final endedNoPref = summarizeFollowWork(
          work: sampleSixteen(watched: true, ended: true),
          book: FollowBook.empty(),
        );
        expect(endedNoPref.endedReliably, isTrue);
        expect(endedNoPref.caughtUp, isFalse);
        expect(endedNoPref.target.kind, FollowContinueKind.completed);
        expect(endedNoPref.autoArchived, isFalse);
        expect(endedNoPref.effectiveStatus, FollowStatus.watching);

        final endedArchived = summarizeFollowWork(
          work: sampleSixteen(watched: true, ended: true),
          book: FollowBook.empty().withPreferences(
            autoArchiveEnded: true,
            at: 1,
          ),
        );
        expect(endedArchived.endedReliably, isTrue);
        expect(endedArchived.autoArchived, isTrue);
        expect(endedArchived.effectiveStatus, FollowStatus.completed);
        expect(endedArchived.target.kind, FollowContinueKind.completed);

        // Unknown ended (null) is not reliable evidence.
        final unknownEnded = summarizeFollowWork(
          work: sampleSixteen(watched: true, ended: null),
          book: FollowBook.empty().withPreferences(
            autoArchiveEnded: true,
            at: 1,
          ),
        );
        expect(unknownEnded.caughtUp, isTrue);
        expect(unknownEnded.autoArchived, isFalse);
        expect(unknownEnded.effectiveStatus, FollowStatus.watching);

        // Explicit dropped is respected; auto archive never overrides it.
        final dropped = summarizeFollowWork(
          work: sampleSixteen(watched: true, ended: true),
          book: FollowBook.empty()
              .withPreferences(autoArchiveEnded: true, at: 1)
              .setWorkStatus('w1', FollowStatus.dropped, at: 2),
        );
        expect(dropped.effectiveStatus, FollowStatus.dropped);
        expect(dropped.autoArchived, isFalse);
        expect(dropped.target.kind, FollowContinueKind.completed);

        // Explicit want-to-watch with progress stays explicit.
        final want = summarizeFollowWork(
          work: sampleSixteen(watchedFor: (order) => order == 1 ? true : null),
          book: FollowBook.empty().setWorkStatus(
            'w1',
            FollowStatus.wantToWatch,
            at: 1,
          ),
        );
        expect(want.effectiveStatus, FollowStatus.wantToWatch);
        expect(want.target.kind, FollowContinueKind.nextUnwatched);
      },
    );

    test('derived status: progress -> watching, otherwise want to watch', () {
      final fresh = summarizeFollowWork(
        work: sampleSixteen(),
        book: FollowBook.empty(),
      );
      expect(fresh.effectiveStatus, FollowStatus.wantToWatch);
      expect(fresh.explicitStatus, isNull);
      expect(fresh.target.kind, FollowContinueKind.nextUnwatched);
      expect(fresh.target.episodeId, 'e1');
      expect(fresh.unwatchedCount, 16);

      final partial = summarizeFollowWork(
        work: followWork(
          id: 'w1',
          title: '剧',
          episodes: <FollowEpisode>[
            ep(id: 'e1', order: 1, positionMs: 1000, durationMs: 10000),
          ],
        ),
        book: FollowBook.empty(),
      );
      expect(partial.effectiveStatus, FollowStatus.watching);
      expect(partial.target.kind, FollowContinueKind.resume);

      final explicitCompleted = summarizeFollowWork(
        work: sampleSixteen(),
        book: FollowBook.empty().setWorkStatus(
          'w1',
          FollowStatus.completed,
          at: 1,
        ),
      );
      expect(explicitCompleted.effectiveStatus, FollowStatus.completed);
      expect(explicitCompleted.autoArchived, isFalse);
      expect(explicitCompleted.target.kind, FollowContinueKind.nextUnwatched);
    });

    test('archived only when all watched cleanly and ended reliably', () {
      // One episode unknown -> not all watched, not archived.
      final partial = summarizeFollowWork(
        work: sampleSixteen(
          watchedFor: (order) => order == 16 ? null : true,
          ended: true,
        ),
        book: FollowBook.empty().withPreferences(autoArchiveEnded: true, at: 1),
      );
      expect(partial.autoArchived, isFalse);
      expect(partial.effectiveStatus, FollowStatus.watching);
      expect(partial.target.kind, FollowContinueKind.nextUnwatched);
      expect(partial.target.episodeId, 'e16');
      expect(partial.unwatchedCount, 1);
    });
  });

  group('scanFollowUpdates', () {
    test('records trusted new episodes once and keeps baseline memory', () {
      final book = FollowBook.empty();
      final first = scanFollowUpdates(
        book: book,
        work: sampleSixteen(watched: true, ended: false),
        now: t0,
      );
      expect(first.added, isEmpty);
      expect(first.events, isEmpty);
      expect(first.book.hasBaseline('w1'), isTrue);
      expect(first.book.baselineFor('w1'), hasLength(16));

      final scheduled = DateTime(2026, 12, 19, 20);
      final work17 = sampleSixteen(
        watched: true,
        ended: false,
        extra: <FollowEpisode>[
          ep(id: 'e17', order: 17, scheduledAt: scheduled, estimated: true),
          ep(id: 'e17', order: 17, scheduledAt: scheduled, estimated: true),
        ],
      );
      final t1 = DateTime(2026, 12, 18, 12);
      final second = scanFollowUpdates(book: first.book, work: work17, now: t1);
      expect(second.added, <String>{'e17'});
      expect(second.events, hasLength(1));
      final event = second.events.single;
      expect(event.workId, 'w1');
      expect(event.episodeId, 'e17');
      expect(event.detectedAt, t1.millisecondsSinceEpoch);
      expect(event.scheduledAt, scheduled.millisecondsSinceEpoch);
      expect(event.estimated, isTrue);
      expect(second.book.baselineFor('w1'), contains('e17'));
      expect(
        second.book.updateEventFor('w1', 'e17')?.detectedAt,
        t1.millisecondsSinceEpoch,
      );

      // Re-scanning the same snapshot (or reversed order / note edit) adds nothing.
      final rescan = scanFollowUpdates(
        book: second.book,
        work: work17,
        now: DateTime(2026, 12, 18, 13),
      );
      expect(rescan.added, isEmpty);
      expect(rescan.events, isEmpty);
      expect(rescan.book.toJson(), second.book.toJson());

      // Missing source and restore keep memory and do not re-report.
      final missing = scanFollowUpdates(
        book: second.book,
        work: followWork(id: 'w1', title: '剧', episodes: const []),
        now: DateTime(2026, 12, 18, 14),
      );
      expect(missing.added, isEmpty);
      expect(missing.book.baselineFor('w1'), contains('e17'));
      final restored = scanFollowUpdates(
        book: missing.book,
        work: work17,
        now: DateTime(2026, 12, 18, 15),
      );
      expect(restored.added, isEmpty);
      expect(restored.events, isEmpty);
      expect(restored.book.updateEvents, hasLength(1));

      // Unavailable new episode is not reported until it becomes available.
      final unavailable18 = sampleSixteen(
        watched: true,
        ended: false,
        extra: <FollowEpisode>[
          ...work17.episodes.where((e) => e.order == 17),
          ep(id: 'e18', order: 18, available: false),
        ],
      );
      final pending = scanFollowUpdates(
        book: restored.book,
        work: unavailable18,
        now: DateTime(2026, 12, 18, 16),
      );
      expect(pending.added, isEmpty);
      expect(pending.book.baselineFor('w1').contains('e18'), isFalse);
      final available18 = sampleSixteen(
        watched: true,
        ended: false,
        extra: <FollowEpisode>[
          ...work17.episodes.where((e) => e.order == 17),
          ep(id: 'e18', order: 18),
        ],
      );
      final nowAvailable = scanFollowUpdates(
        book: pending.book,
        work: available18,
        now: DateTime(2026, 12, 18, 17),
      );
      expect(nowAvailable.added, <String>{'e18'});
      expect(nowAvailable.events.single.episodeId, 'e18');

      // Events persist through JSON and merge without duplication.
      final restoredJson = FollowBook.fromJson(
        Map<String, dynamic>.from(
          jsonDecode(jsonEncode(nowAvailable.book.toJson())) as Map,
        ),
      );
      expect(restoredJson.updateEvents, hasLength(2));
      final merged = nowAvailable.book.merge(restoredJson);
      expect(merged.updateEvents, hasLength(2));
      expect(merged.toJson(), nowAvailable.book.toJson());
    });

    test('another profile and another subscription use independent books', () {
      final work = sampleSixteen(watched: true, ended: false);
      final profileA = scanFollowUpdates(
        book: FollowBook.empty(),
        work: work,
        now: t0,
      );
      final profileB = scanFollowUpdates(
        book: FollowBook.empty(),
        work: work,
        now: t0,
      );
      final updated = sampleSixteen(
        watched: true,
        ended: false,
        extra: <FollowEpisode>[ep(id: 'e17', order: 17)],
      );
      final scanA = scanFollowUpdates(
        book: profileA.book,
        work: updated,
        now: DateTime(2026, 12, 18, 11),
      );
      final scanB = scanFollowUpdates(
        book: profileB.book,
        work: updated,
        now: DateTime(2026, 12, 18, 11),
      );
      expect(scanA.added, <String>{'e17'});
      expect(scanB.added, <String>{'e17'});
      // Each book has its own baseline and event record; profile A's book does
      // not leak into profile B's scan.
      expect(profileA.book.updateEvents, isEmpty);
      expect(scanA.book.updateEvents, hasLength(1));
      expect(scanB.book.updateEvents, hasLength(1));
      expect(scanA.book.toJson(), isNot(profileA.book.toJson()));
    });
  });
}

extension<T> on T {
  R let<R>(R Function(T value) block) => block(this);
}
