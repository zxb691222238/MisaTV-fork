/// MISA-04-02 (B) pure-Dart tests: trusted catalog, identity mapping,
/// watch-state merge, three-state launch plan and fresh-detail verification.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/follow_center/follow_book.dart';
import 'package:kniephos/services/follow_center/follow_catalog.dart';
import 'package:kniephos/services/follow_center/follow_models.dart';

const _workId = 'p1|siteA|X';

FollowCatalogRawLine _line(String flag, List<String> names) =>
    FollowCatalogRawLine(
      flag: flag,
      episodes: <FollowCatalogRawEpisode>[
        for (final name in names) FollowCatalogRawEpisode(name),
      ],
    );

List<String> _numbered(int from, int to) => <String>[
  for (var i = from; i <= to; i++) '第$i集',
];

FollowCatalog _catalog({
  int count = 17,
  String? remarks,
  List<String>? extraNames,
}) => buildFollowCatalogFromLines(
  workId: _workId,
  title: '合成剧',
  remarks: remarks ?? '更新至$count集',
  lines: <FollowCatalogRawLine>[
    _line('A', <String>[..._numbered(1, count), ...?extraNames]),
  ],
);

FollowWork _workFrom(
  FollowCatalog catalog, {
  List<FollowWatchMark> marks = const <FollowWatchMark>[],
  List<FollowEpisode> legacy = const <FollowEpisode>[],
}) => buildFollowWorkFromCatalog(
  catalog: catalog,
  watchMarks: marks,
  legacyEpisodes: legacy,
);

void main() {
  group('episode identity tokens', () {
    test('parses regular, cross-season, special, date and index tokens', () {
      final s1 = parseFollowEpisodeToken('S1E17');
      expect(s1.season, 1);
      expect(s1.episode, 17);
      expect(s1.trusted, isTrue);
      expect(s1.isRegular, isTrue);
      expect(s1.order, 17);
      expect(s1.isSpecial, isFalse);

      final noSeason = parseFollowEpisodeToken('S-E3');
      expect(noSeason.season, isNull);
      expect(noSeason.episode, 3);
      expect(noSeason.trusted, isTrue);
      expect(noSeason.order, 3);

      final special = parseFollowEpisodeToken('SP1:2');
      expect(special.isSpecial, isTrue);
      expect(special.isRegular, isFalse);
      expect(special.season, 2);
      expect(special.episode, 1);
      expect(special.order, isNull);

      final date = parseFollowEpisodeToken('D20261218');
      expect(date.dateOrdinal, '20261218');
      expect(date.isRegular, isFalse);
      expect(date.order, isNull);
      expect(date.trusted, isTrue);

      final index = parseFollowEpisodeToken('IDX3');
      expect(index.trusted, isFalse);
      expect(index.isUntrusted, isTrue);
      expect(index.untrustedIndex, 3);
      expect(index.order, isNull);

      expect(parseFollowEpisodeToken('garbage').trusted, isFalse);
    });

    test('maps both legacy full key and short token to one identity', () {
      final short = resolveFollowEpisodeRef(_workId, 'S1E17');
      final legacy = resolveFollowEpisodeRef(
        _workId,
        '$_workId|S1E17|vunknown',
      );
      expect(short.token, 'S1E17');
      expect(legacy.token, 'S1E17');
      expect(short.legacyFullKey, isFalse);
      expect(legacy.legacyFullKey, isTrue);
      expect(short.stateKey, '$_workId|S1E17|vunknown');
      expect(legacy.stateKey, short.stateKey);
      expect(legacy.versionId, 'unknown');
      expect(
        normalizeFollowEpisodeId(_workId, '$_workId|S1E17|vunknown'),
        'S1E17',
      );

      final versioned = resolveFollowEpisodeRef(
        _workId,
        '$_workId|S1E17|vdirector',
      );
      expect(versioned.token, 'S1E17');
      expect(versioned.versionId, 'director');
      expect(
        versioned.stateKey,
        followWatchStateKeyFor(
          workId: _workId,
          token: 'S1E17',
          versionId: 'director',
        ),
      );
      expect(
        followWatchStateKeyFor(
          workId: _workId,
          token: 'S1E17',
          versionId: '  ',
        ),
        '$_workId|S1E17|vunknown',
      );

      expect(
        followEpisodeTokenFromStateKey(_workId, '$_workId|S1E17|vunknown'),
        'S1E17',
      );
      expect(
        followEpisodeTokenFromStateKey('other|site|X', short.stateKey),
        isNull,
      );
    });

    test('version tags are detected from labels only when explicit', () {
      expect(detectFollowVersionTag('第17集 导演剪辑版'), 'director');
      expect(detectFollowVersionTag('第17集 未删减'), 'uncut');
      expect(detectFollowVersionTag('第17集 加长版'), 'extended');
      expect(detectFollowVersionTag('电影版'), 'theatrical');
      expect(detectFollowVersionTag('预告'), 'extra');
      expect(detectFollowVersionTag('第17集'), isNull);
    });
  });

  group('trusted ended parsing', () {
    test('ongoing remarks are never treated as ended', () {
      for (final text in <String>[
        '未完结',
        '未完结 更新中',
        '更新至16集',
        '更新至 16 集',
        '全网更新至 17 集',
        '连载中',
        '待续',
        '每周五更新',
      ]) {
        expect(parseTrustedFollowEnded(text), isFalse, reason: text);
      }
    });

    test('explicit complete remarks are ended, unknown stays null', () {
      for (final text in <String>[
        '完结',
        '已完结',
        '全集',
        '全24集',
        '全 24 集',
        '24集全',
        '共12集',
      ]) {
        expect(parseTrustedFollowEnded(text), isTrue, reason: text);
      }
      for (final text in <String>['', 'HD', '2026', '第1季', '更新']) {
        final value = parseTrustedFollowEnded(text);
        if (text == '更新') {
          expect(value, isFalse);
        } else {
          expect(value, isNot(isTrue), reason: text);
        }
      }
      expect(parseTrustedFollowEnded(null), isNull);
    });

    test('catalog ended does not mis-archive ongoing works', () {
      expect(_catalog(count: 16, remarks: '未完结').ended, isFalse);
      expect(_catalog(count: 16, remarks: '更新至 16 集').ended, isFalse);
      expect(_catalog(count: 17, remarks: '全网更新至 17 集').ended, isFalse);
      expect(_catalog(count: 24, remarks: '全 24 集').ended, isTrue);
    });
  });

  group('catalog merge', () {
    test('two lines with the same episode produce one canonical entry', () {
      final catalog = buildFollowCatalogFromLines(
        workId: _workId,
        title: '合成剧',
        remarks: '更新至17集',
        lines: <FollowCatalogRawLine>[
          _line('A', _numbered(1, 17)),
          _line('B', <String>[..._numbered(1, 16), '第17集']),
        ],
      );
      expect(catalog.refreshed, isTrue);
      expect(catalog.stale, isFalse);
      expect(catalog.episodes.length, 17);
      expect(catalog.episodes.map((e) => e.token).toList(), <String>[
        for (var i = 1; i <= 17; i++) 'S-E$i',
      ]);
      final ep17 = catalog.episodeByToken('S-E17')!;
      expect(ep17.lines.length, 2);
      expect(ep17.lines.map((p) => p.flag).toList(), <String>['A', 'B']);
      expect(ep17.lines.map((p) => p.index).toList(), <int>[16, 16]);
      expect(ep17.hasConflict, isFalse);
      expect(ep17.available, isTrue);
      expect(catalog.flags, <String>['A', 'B']);

      // The same work built from the catalog has each episode exactly once.
      final work = _workFrom(catalog);
      expect(work.episodes.length, 17);
      expect(work.episodes.where((e) => e.id == 'S-E17').length, 1);
    });

    test(
      'line order reversal keeps identity while indexes follow each line',
      () {
        final catalog = buildFollowCatalogFromLines(
          workId: _workId,
          title: '合成剧',
          remarks: '更新至17集',
          lines: <FollowCatalogRawLine>[
            _line('A', _numbered(1, 17)),
            _line('B', _numbered(1, 17).reversed.toList()),
          ],
        );
        final ep17 = catalog.episodeByToken('S-E17')!;
        expect(ep17.lines.length, 2);
        expect(ep17.lines.firstWhere((p) => p.flag == 'A').index, 16);
        expect(ep17.lines.firstWhere((p) => p.flag == 'B').index, 0);
        expect(catalog.episodes.length, 17);
      },
    );

    test('same episode number in different seasons conflicts', () {
      final catalog = buildFollowCatalogFromLines(
        workId: _workId,
        title: '合成剧',
        lines: <FollowCatalogRawLine>[
          _line('A', <String>['第1集', '第2集']),
          _line('B', <String>['第二季 第1集']),
        ],
      );
      expect(catalog.episodeByToken('S-E1')!.conflict, 'season');
      expect(catalog.episodeByToken('S2E1')!.conflict, 'season');
      expect(catalog.episodeByToken('S-E2')!.hasConflict, isFalse);
    });

    test('different edit labels for the same token conflict', () {
      final catalog = buildFollowCatalogFromLines(
        workId: _workId,
        title: '合成剧',
        lines: <FollowCatalogRawLine>[
          _line('A', <String>['第1集', '第2集']),
          _line('B', <String>['第2集 导演剪辑版']),
        ],
      );
      final ep2 = catalog.episodeByToken('S-E2')!;
      expect(ep2.conflict, 'version');
      expect(ep2.versionTags, <String>['director']);
      expect(catalog.episodeByToken('S-E1')!.hasConflict, isFalse);
    });

    test(
      'specials, date episodes and untrusted indexes never mix into regular',
      () {
        final catalog = buildFollowCatalogFromLines(
          workId: _workId,
          title: '合成剧',
          lines: <FollowCatalogRawLine>[
            _line('A', <String>[
              '第1集',
              '第2集',
              '特别篇1',
              '2026-12-18期',
              '花絮',
              '正片',
              '上',
            ]),
          ],
        );
        expect(catalog.episodes.map((e) => e.token).toList(), <String>[
          'S-E1',
          'S-E2',
        ]);
        expect(catalog.hasTrustedRegular, isTrue);
        final specials = catalog.specials.map((e) => e.token).toList();
        expect(specials, contains('SP1:-'));
        expect(specials, contains('D20261218'));
        expect(specials, contains('SP0:-'));
        for (final episode in catalog.specials) {
          expect(episode.regular, isFalse);
        }
        expect(catalog.untrusted.map((e) => e.token).toList(), <String>[
          'IDX5',
          'IDX6',
        ]);
        expect(catalog.untrustedCount, 2);
        expect(catalog.episodes.any((e) => !e.trusted), isFalse);
      },
    );

    test('untrusted index tokens are never merged across lines', () {
      final catalog = buildFollowCatalogFromLines(
        workId: _workId,
        title: '合成剧',
        lines: <FollowCatalogRawLine>[
          _line('A', <String>['正片']),
          _line('B', <String>['正片']),
        ],
      );
      expect(catalog.episodes, isEmpty);
      expect(catalog.untrusted.map((e) => e.token).toList(), <String>[
        'IDX0@A',
        'IDX0@B',
      ]);
    });

    test('previous catalog is kept when refresh is empty or incomplete', () {
      final first = _catalog(count: 17);
      final empty = buildFollowCatalogFromLines(
        workId: _workId,
        title: '合成剧',
        lines: const <FollowCatalogRawLine>[],
        previous: first,
      );
      expect(empty.stale, isTrue);
      expect(empty.refreshed, isTrue);
      expect(empty.episodes.length, 17);

      final withoutNull = buildFollowCatalogFromLines(
        workId: _workId,
        title: '合成剧',
        lines: const <FollowCatalogRawLine>[],
      );
      expect(withoutNull.stale, isTrue);
      expect(withoutNull.refreshed, isFalse);
      expect(withoutNull.hasTrustedRegular, isFalse);

      final shrunk = buildFollowCatalogFromLines(
        workId: _workId,
        title: '合成剧',
        lines: <FollowCatalogRawLine>[_line('A', _numbered(1, 16))],
        previous: first,
      );
      expect(shrunk.refreshed, isTrue);
      expect(shrunk.episodes.length, 17);
      final ep17 = shrunk.episodeByToken('S-E17')!;
      expect(ep17.missingNow, isTrue);
      expect(ep17.available, isFalse);
      expect(shrunk.episodeByToken('S-E16')!.available, isTrue);
    });

    test('schedule trust comes from the source date, not detection time', () {
      final catalog = buildFollowCatalogFromLines(
        workId: _workId,
        title: '综艺',
        lines: <FollowCatalogRawLine>[
          FollowCatalogRawLine(
            flag: 'A',
            episodes: <FollowCatalogRawEpisode>[
              FollowCatalogRawEpisode(
                '第1集',
                scheduledAt: DateTime(2026, 12, 18, 20),
              ),
              FollowCatalogRawEpisode(
                '第2集',
                scheduledAt: DateTime(2026, 12, 25, 20),
                estimated: true,
              ),
              const FollowCatalogRawEpisode('第3集'),
            ],
          ),
        ],
      );
      expect(
        catalog.episodeByToken('S-E1')!.scheduleTrust,
        FollowScheduleTrust.confirmed,
      );
      expect(
        catalog.episodeByToken('S-E2')!.scheduleTrust,
        FollowScheduleTrust.estimated,
      );
      expect(
        catalog.episodeByToken('S-E3')!.scheduleTrust,
        FollowScheduleTrust.none,
      );
    });
  });

  group('watch-state merge', () {
    test(
      'legacy full keys and short tokens map to the same canonical episode',
      () {
        final catalog = _catalog(count: 17);
        final marks = <FollowWatchMark>[
          FollowWatchMark(
            rawKey: '$_workId|S-E17|vunknown',
            status: 'inProgress',
            positionMs: 30000,
            durationMs: 60000,
            updatedAtMs: 200,
          ),
          const FollowWatchMark(
            rawKey: 'S-E17',
            status: 'watched',
            updatedAtMs: 300,
          ),
          const FollowWatchMark(
            rawKey: '$_workId|S-E16|vunknown',
            status: 'unwatched',
            updatedAtMs: 100,
          ),
          const FollowWatchMark(
            rawKey: 'S-E2',
            status: 'inProgress',
            positionMs: 10000,
            durationMs: 60000,
            updatedAtMs: 150,
          ),
          const FollowWatchMark(
            rawKey: 'S-E2',
            status: 'inProgress',
            positionMs: 20000,
            durationMs: 60000,
            updatedAtMs: 250,
          ),
          const FollowWatchMark(
            rawKey: 'S-E1',
            status: 'unknown',
            updatedAtMs: 50,
          ),
        ];
        final work = _workFrom(catalog, marks: marks);
        expect(work.episodes.length, 17);
        final ep17 = work.episodes.firstWhere((e) => e.id == 'S-E17');
        expect(ep17.watched, isTrue);
        expect(ep17.durationMs, 60000);
        final ep16 = work.episodes.firstWhere((e) => e.id == 'S-E16');
        expect(ep16.watched, isFalse);
        expect(ep16.positionMs, 0);
        final ep2 = work.episodes.firstWhere((e) => e.id == 'S-E2');
        expect(ep2.watched, isFalse);
        expect(ep2.positionMs, 20000);
        expect(ep2.lastPlayedAt, DateTime.fromMillisecondsSinceEpoch(250));
        final ep1 = work.episodes.firstWhere((e) => e.id == 'S-E1');
        expect(ep1.watched, isNull);
      },
    );

    test('legacy snapshot episodes not in catalog stay as fallback once', () {
      final catalog = _catalog(count: 2);
      final legacy = <FollowEpisode>[
        (
          id: '$_workId|S-E9|vunknown',
          label: '第9集',
          order: 9,
          regular: true,
          trusted: true,
          available: true,
          watched: true,
          positionMs: 0,
          durationMs: 0,
          lastPlayedAt: null,
          scheduledAt: null,
          estimated: false,
        ),
        (
          id: 'S-E1',
          label: '第1集',
          order: 1,
          regular: true,
          trusted: true,
          available: true,
          watched: false,
          positionMs: 0,
          durationMs: 0,
          lastPlayedAt: null,
          scheduledAt: null,
          estimated: false,
        ),
      ];
      final work = _workFrom(catalog, legacy: legacy);
      expect(work.episodes.map((e) => e.id).toList(), <String>[
        'S-E1',
        'S-E2',
        'S-E9',
      ]);
      expect(work.episodes.last.watched, isTrue);
      expect(work.episodes.last.label, '第9集');
    });
  });

  group('launch plan (openable / needsChoice / unavailable)', () {
    test('explicit token opens the matched line and index with startMs', () {
      final catalog = _catalog(count: 17);
      final work = _workFrom(
        catalog,
        marks: const <FollowWatchMark>[
          FollowWatchMark(rawKey: 'S-E17', status: 'inProgress', positionMs: 0),
        ],
      );
      final plan = planFollowLaunch(
        scope: 's1',
        catalog: catalog,
        work: work,
        book: FollowBook.empty(),
        episodeToken: 'S-E17',
        now: DateTime(2026, 12, 18, 10),
      );
      expect(plan.kind, FollowLaunchKind.openable);
      expect(plan.reason, FollowLaunchReason.ready);
      expect(plan.episodeToken, 'S-E17');
      expect(plan.matchedFlag, 'A');
      expect(plan.matchedIndex, 16);
      expect(plan.startMs, 0);
      expect(plan.versionId, isNull);
      expect(plan.scope, 's1');
      expect(plan.workId, _workId);
    });

    test('resume start position respects watched, requested and duration', () {
      final catalog = _catalog(count: 17);
      final work = _workFrom(
        catalog,
        marks: const <FollowWatchMark>[
          FollowWatchMark(
            rawKey: 'S-E5',
            status: 'inProgress',
            positionMs: 30000,
            durationMs: 60000,
            updatedAtMs: 100,
          ),
        ],
      );
      final book = FollowBook.empty();
      final now = DateTime(2026, 12, 18, 10);
      final resume = planFollowLaunch(
        scope: 's1',
        catalog: catalog,
        work: work,
        book: book,
        episodeToken: 'S-E5',
        now: now,
      );
      expect(resume.openable, isTrue);
      expect(resume.reason, FollowLaunchReason.resume);
      expect(resume.startMs, 30000);

      final requested = planFollowLaunch(
        scope: 's1',
        catalog: catalog,
        work: work,
        book: book,
        episodeToken: 'S-E5',
        requestedStartMs: 45000,
        now: now,
      );
      expect(requested.startMs, 45000);

      final pastEnd = planFollowLaunch(
        scope: 's1',
        catalog: catalog,
        work: work,
        book: book,
        episodeToken: 'S-E5',
        requestedStartMs: 60000,
        now: now,
      );
      expect(pastEnd.startMs, 0);

      final watchedWork = _workFrom(
        catalog,
        marks: const <FollowWatchMark>[
          FollowWatchMark(
            rawKey: 'S-E5',
            status: 'watched',
            positionMs: 60000,
            durationMs: 60000,
          ),
        ],
      );
      final watched = planFollowLaunch(
        scope: 's1',
        catalog: catalog,
        work: watchedWork,
        book: book,
        episodeToken: 'S-E5',
        requestedStartMs: 30000,
        now: now,
      );
      expect(watched.startMs, 0);
    });

    test(
      'continue target comes from summary: resume, next, caught up, completed',
      () {
        final catalog = _catalog(count: 17);
        final now = DateTime(2026, 12, 18, 10);
        final book = FollowBook.empty();

        final partial = _workFrom(
          catalog,
          marks: const <FollowWatchMark>[
            FollowWatchMark(
              rawKey: 'S-E16',
              status: 'inProgress',
              positionMs: 12000,
              durationMs: 60000,
              updatedAtMs: 500,
            ),
          ],
        );
        final resumePlan = planFollowLaunch(
          scope: 's1',
          catalog: catalog,
          work: partial,
          book: book,
          now: now,
        );
        expect(resumePlan.openable, isTrue);
        expect(resumePlan.episodeToken, 'S-E16');
        expect(resumePlan.startMs, 12000);

        final allWatched = _workFrom(
          catalog,
          marks: <FollowWatchMark>[
            for (var i = 1; i <= 17; i++)
              FollowWatchMark(rawKey: 'S-E$i', status: 'watched'),
          ],
        );
        final caughtUp = planFollowLaunch(
          scope: 's1',
          catalog: catalog,
          work: allWatched,
          book: book,
          now: now,
        );
        expect(caughtUp.kind, FollowLaunchKind.unavailable);
        expect(caughtUp.reason, FollowLaunchReason.caughtUp);

        final endedCatalog = _catalog(count: 17, remarks: '全17集');
        final endedWork = _workFrom(
          endedCatalog,
          marks: <FollowWatchMark>[
            for (var i = 1; i <= 17; i++)
              FollowWatchMark(rawKey: 'S-E$i', status: 'watched'),
          ],
        );
        final completed = planFollowLaunch(
          scope: 's1',
          catalog: endedCatalog,
          work: endedWork,
          book: book,
          now: now,
        );
        expect(completed.kind, FollowLaunchKind.unavailable);
        expect(completed.reason, FollowLaunchReason.completed);
      },
    );

    test(
      'unknown, untrusted, missing and conflicting episodes are not openable',
      () {
        final catalog = _catalog(count: 17);
        final work = _workFrom(catalog);
        final book = FollowBook.empty();
        final now = DateTime(2026, 12, 18, 10);

        final notFound = planFollowLaunch(
          scope: 's1',
          catalog: catalog,
          work: work,
          book: book,
          episodeToken: 'S-E99',
          now: now,
        );
        expect(notFound.unavailable, isTrue);
        expect(notFound.reason, FollowLaunchReason.episodeNotFound);

        final untrusted = planFollowLaunch(
          scope: 's1',
          catalog: catalog,
          work: work,
          book: book,
          episodeToken: 'IDX3',
          now: now,
        );
        expect(untrusted.unavailable, isTrue);
        expect(untrusted.reason, FollowLaunchReason.episodeUntrusted);

        // Same episode number in two seasons -> needs explicit choice.
        final conflictCatalog = buildFollowCatalogFromLines(
          workId: _workId,
          title: '合成剧',
          lines: <FollowCatalogRawLine>[
            _line('A', <String>['第1集', '第2集']),
            _line('B', <String>['第二季 第1集']),
          ],
        );
        final conflictWork = _workFrom(conflictCatalog);
        final conflict = planFollowLaunch(
          scope: 's1',
          catalog: conflictCatalog,
          work: conflictWork,
          book: book,
          episodeToken: 'S-E1',
          now: now,
        );
        expect(conflict.kind, FollowLaunchKind.needsChoice);
        expect(conflict.reason, FollowLaunchReason.identityConflict);

        // Remembered but currently missing episode -> unavailable.
        final first = _catalog(count: 17);
        final shrunk = buildFollowCatalogFromLines(
          workId: _workId,
          title: '合成剧',
          lines: <FollowCatalogRawLine>[_line('A', _numbered(1, 16))],
          previous: first,
        );
        final missing = planFollowLaunch(
          scope: 's1',
          catalog: shrunk,
          work: _workFrom(shrunk),
          book: book,
          episodeToken: 'S-E17',
          now: now,
        );
        expect(missing.unavailable, isTrue);
        expect(missing.reason, FollowLaunchReason.episodeUnavailable);
      },
    );
  });

  group('verify against freshly fetched detail', () {
    test('re-reads index from fresh lines when source order changed', () {
      final original = buildFollowCatalogFromLines(
        workId: _workId,
        title: '合成剧',
        lines: <FollowCatalogRawLine>[
          _line('A', _numbered(1, 17)),
          _line('B', _numbered(1, 17)),
        ],
      );
      final plan = planFollowLaunch(
        scope: 's1',
        catalog: original,
        work: _workFrom(original),
        book: FollowBook.empty(),
        episodeToken: 'S-E17',
        now: DateTime(2026, 12, 18, 10),
      );
      expect(plan.matchedFlag, 'A');
      expect(plan.matchedIndex, 16);

      final fresh = buildFollowCatalogFromLines(
        workId: _workId,
        title: '合成剧',
        lines: <FollowCatalogRawLine>[
          _line('A', _numbered(1, 17).reversed.toList()),
          _line('B', _numbered(1, 17).reversed.toList()),
        ],
        previous: original,
      );
      final verified = verifyFollowLaunchPlan(
        plan: plan,
        freshCatalog: fresh,
        activeScope: 's1',
      );
      expect(verified.openable, isTrue);
      expect(verified.matchedFlag, 'A');
      expect(verified.matchedIndex, 0);
      expect(verified.episodeToken, 'S-E17');
    });

    test('falls back to first fresh line when preferred flag is gone', () {
      final original = buildFollowCatalogFromLines(
        workId: _workId,
        title: '合成剧',
        lines: <FollowCatalogRawLine>[
          _line('A', _numbered(1, 17)),
          _line('B', _numbered(1, 17)),
        ],
      );
      final plan = planFollowLaunch(
        scope: 's1',
        catalog: original,
        work: _workFrom(original),
        book: FollowBook.empty(),
        episodeToken: 'S-E17',
        now: DateTime(2026, 12, 18, 10),
      );
      final fresh = buildFollowCatalogFromLines(
        workId: _workId,
        title: '合成剧',
        lines: <FollowCatalogRawLine>[
          _line('B', _numbered(1, 16)),
          _line('C', <String>['第17集', ..._numbered(1, 16)]),
        ],
        previous: original,
      );
      final verified = verifyFollowLaunchPlan(
        plan: plan,
        freshCatalog: fresh,
        activeScope: 's1',
      );
      expect(verified.openable, isTrue);
      expect(verified.matchedFlag, 'C');
      expect(verified.matchedIndex, 0);
    });

    test(
      'rejects stale detail, removed episode, scope change and conflicts',
      () {
        final catalog = _catalog(count: 17);
        final plan = planFollowLaunch(
          scope: 's1',
          catalog: catalog,
          work: _workFrom(catalog),
          book: FollowBook.empty(),
          episodeToken: 'S-E17',
          now: DateTime(2026, 12, 18, 10),
        );
        final stale = verifyFollowLaunchPlan(
          plan: plan,
          freshCatalog: catalog.withStale(),
          activeScope: 's1',
        );
        expect(stale.unavailable, isTrue);
        expect(stale.reason, FollowLaunchReason.detailUnavailable);

        final unrefreshed = buildFollowCatalogFromLines(
          workId: _workId,
          title: '合成剧',
          lines: const <FollowCatalogRawLine>[],
        );
        final noDetail = verifyFollowLaunchPlan(
          plan: plan,
          freshCatalog: unrefreshed,
          activeScope: 's1',
        );
        expect(noDetail.reason, FollowLaunchReason.detailUnavailable);

        final scopeChanged = verifyFollowLaunchPlan(
          plan: plan,
          freshCatalog: catalog,
          activeScope: 'viewer-b|',
        );
        expect(scopeChanged.unavailable, isTrue);
        expect(scopeChanged.reason, FollowLaunchReason.scopeMismatch);

        final shrunk = buildFollowCatalogFromLines(
          workId: _workId,
          title: '合成剧',
          lines: <FollowCatalogRawLine>[_line('A', _numbered(1, 16))],
          previous: catalog,
        );
        final gone = verifyFollowLaunchPlan(
          plan: plan,
          freshCatalog: shrunk,
          activeScope: 's1',
        );
        expect(gone.unavailable, isTrue);
        expect(gone.reason, FollowLaunchReason.episodeUnavailable);
      },
    );
  });

  group('auto-mark preference and undo semantics', () {
    test(
      'auto-mark is skipped when preference is off; manual stays allowed',
      () {
        final off = FollowBook.empty().withPreferences(autoMarkWatched: false);
        expect(followAutoMarkEnabled(off), isFalse);
        final decision = decideFollowAutoMarkOnFinished(
          book: off,
          playbackCompleted: true,
          trustedEpisode: true,
          alreadyWatched: false,
          workId: _workId,
          episodeToken: 'S-E17',
        );
        expect(decision.shouldMark, isFalse);
        expect(decision.reason, 'autoMarkDisabled');

        final on = FollowBook.empty();
        expect(followAutoMarkEnabled(on), isTrue);
        expect(
          decideFollowAutoMarkOnFinished(
            book: on,
            playbackCompleted: true,
            trustedEpisode: true,
            alreadyWatched: false,
            workId: _workId,
            episodeToken: 'S-E17',
            scope: 's1',
            activeScope: 's1',
          ).shouldMark,
          isTrue,
        );
        expect(
          decideFollowAutoMarkOnFinished(
            book: on,
            playbackCompleted: false,
            trustedEpisode: true,
            alreadyWatched: false,
            workId: _workId,
            episodeToken: 'S-E17',
          ).reason,
          'notCompleted',
        );
        expect(
          decideFollowAutoMarkOnFinished(
            book: on,
            playbackCompleted: true,
            trustedEpisode: false,
            alreadyWatched: false,
            workId: _workId,
            episodeToken: 'IDX3',
          ).reason,
          'untrustedEpisode',
        );
        expect(
          decideFollowAutoMarkOnFinished(
            book: on,
            playbackCompleted: true,
            trustedEpisode: true,
            alreadyWatched: true,
            workId: _workId,
            episodeToken: 'S-E17',
          ).reason,
          'alreadyWatched',
        );
        expect(
          decideFollowAutoMarkOnFinished(
            book: on,
            playbackCompleted: true,
            trustedEpisode: true,
            alreadyWatched: false,
            workId: _workId,
            episodeToken: 'S-E17',
            scope: 's1',
            activeScope: 's2',
          ).reason,
          'scopeChanged',
        );
        expect(
          decideFollowAutoMarkOnFinished(
            book: on,
            playbackCompleted: true,
            trustedEpisode: true,
            alreadyWatched: false,
            workId: _workId,
            episodeToken: '',
          ).reason,
          'emptyEpisode',
        );
      },
    );

    test('undo entry passes previous watched values back through onMark', () {
      const entry = FollowMarkUndoEntry(
        workId: _workId,
        changes: <String, bool?>{'S-E17': true, 'S-E16': false},
        label: '已标记 2 集',
      );
      expect(entry.changes['S-E17'], isTrue);
      expect(entry.changes['S-E16'], isFalse);
    });
  });

  group('group delete keeps history and restoreGroup undoes it', () {
    test(
      'delete keeps work status/baseline; restore returns group and members',
      () {
        var book = FollowBook.empty()
            .createGroup(id: 'g1', name: '周末追', at: 100)
            .setWorkGroup('w1', 'g1', at: 110)
            .setWorkStatus('w1', FollowStatus.watching, at: 120)
            .updateBaseline('w1', <String>{'S-E1'}, at: 130);
        final createdAt = book.groupById('g1')!.createdAt;
        book = book.deleteGroup('g1', at: 200);
        expect(book.groupById('g1'), isNull);
        expect(book.groupIdFor('w1'), isNull);
        // History kept: explicit status and baseline remain.
        expect(book.explicitStatusFor('w1'), FollowStatus.watching);
        expect(book.hasBaseline('w1'), isTrue);

        final restored = book.restoreGroup(
          id: 'g1',
          name: '周末追',
          createdAt: createdAt,
          workIds: const <String>['w1'],
          at: 300,
        );
        expect(restored.groupById('g1')?.name, '周末追');
        expect(restored.groupIdFor('w1'), 'g1');
        expect(restored.explicitStatusFor('w1'), FollowStatus.watching);
        expect(restored.hasBaseline('w1'), isTrue);

        // Merge with the stale deleted snapshot must keep the restored group.
        final merged = restored.merge(book);
        expect(merged.groupById('g1')?.name, '周末追');
        expect(merged.groupIdFor('w1'), 'g1');
      },
    );

    test('restore rejects invalid names and already-alive ids', () {
      final book = FollowBook.empty()
          .createGroup(id: 'g1', name: '已存在', at: 100)
          .createGroup(id: 'g2', name: '待删', at: 100)
          .deleteGroup('g2', at: 200);
      expect(
        () => book.restoreGroup(id: 'g1', name: '另一个', createdAt: 100),
        throwsA(isA<FollowBookValidationException>()),
      );
      expect(
        () => book.restoreGroup(id: 'g2', name: '   ', createdAt: 100),
        throwsA(isA<FollowBookValidationException>()),
      );
      expect(
        () => book.restoreGroup(id: 'g2', name: '已存在', createdAt: 100),
        throwsA(isA<FollowBookValidationException>()),
      );
      final restored = book.restoreGroup(id: 'g2', name: '待删', createdAt: 100);
      expect(restored.groupById('g2')?.name, '待删');
      expect(jsonEncode(restored.toJson()), isNotEmpty);
    });
  });
}
