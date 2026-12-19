/// Widget tests: continue/open flow, episode panel, single & batch marking,
/// undo (including restoring unknown), rollback and explicit choices.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';

import 'follow_harness.dart';

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

Finder _inCard(String workId, Finder matching) {
  return find.descendant(
    of: find.byKey(ValueKey<String>('follow-card-$workId')),
    matching: matching,
  );
}

void main() {
  setUpAll(loadFollowTestFonts);

  group('continue entry and open', () {
    testWidgets(
      '16 watched + new 17 -> opens 17; half watched -> resumes position',
      (tester) async {
        final host = FollowHost(
          scope: 's',
          works: <FollowWork>[
            sampleSixteen(
              watched: true,
              ended: false,
              extra: <FollowEpisode>[ep(id: 'e17', order: 17)],
            ),
          ],
        );
        await pumpFollowCenter(tester, host);
        expect(_inCard('w1', find.text('未看')), findsOneWidget);
        expect(_inCard('w1', find.text('1 集')), findsOneWidget);
        expect(_inCard('w1', find.text('第16集')), findsOneWidget); // last seen
        expect(
          _inCard('w1', find.text('第17集')),
          findsOneWidget,
        ); // available up to
        expect(_inCard('w1', find.text('继续观看 第17集')), findsOneWidget);
        expect(_inCard('w1', find.text('已追平')), findsNothing);

        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-continue-w1')),
        );
        await tester.pump();
        expect(host.openCalls, hasLength(1));
        expect(host.openCalls.single.workId, 'w1');
        expect(host.openCalls.single.episodeId, 'e17');
        expect(host.openCalls.single.startMs, 0);

        // Host refreshes with the new episode half watched.
        host.works = <FollowWork>[
          sampleSixteen(
            watched: true,
            ended: false,
            extra: <FollowEpisode>[
              ep(
                id: 'e17',
                order: 17,
                positionMs: 600000,
                durationMs: 2700000,
                lastPlayedAt: DateTime(2026, 12, 18, 9, 30),
              ),
            ],
          ),
        ];
        host.notify();
        await tester.pump();
        expect(_inCard('w1', find.text('第17集 · 22%')), findsOneWidget);
        expect(_inCard('w1', find.text('继续观看 第17集')), findsOneWidget);

        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-continue-w1')),
        );
        await tester.pump();
        expect(host.openCalls, hasLength(2));
        expect(host.openCalls.last.episodeId, 'e17');
        expect(host.openCalls.last.startMs, 600000);
      },
    );

    testWidgets(
      'open failure shows an error; double click while opening only opens once',
      (tester) async {
        final host = FollowHost(
          scope: 's',
          works: <FollowWork>[sampleSixteen(watched: true, ended: false)],
        );
        final gate = Completer<void>();
        host.openGate = gate;
        await pumpFollowCenter(tester, host);

        // Caught up -> primary button disabled.
        expect(_inCard('w1', find.text('已追平')), findsWidgets);
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-continue-w1')),
        );
        await tester.pump();
        expect(host.openCalls, isEmpty);

        // Make a next episode available, then gate the open call.
        host.works = <FollowWork>[
          sampleSixteen(
            watched: true,
            ended: false,
            extra: <FollowEpisode>[ep(id: 'e17', order: 17)],
          ),
        ];
        host.notify();
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-continue-w1')),
        );
        await tester.pump();
        expect(host.openCalls, hasLength(1));
        expect(_inCard('w1', find.text('打开中…')), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-continue-w1')),
        );
        await tester.pump();
        expect(host.openCalls, hasLength(1));
        gate.complete();
        await tester.pump();
        await tester.pump();
        expect(_inCard('w1', find.text('继续观看 第17集')), findsOneWidget);

        // Throwing onOpen shows an error banner and re-enables the action.
        host.openThrows = true;
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-continue-w1')),
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('打开播放失败，请重试'), findsOneWidget);
        expect(_inCard('w1', find.text('继续观看 第17集')), findsOneWidget);
      },
    );
  });

  group('episode panel single marking and undo', () {
    testWidgets(
      'mark watched, undo restores unknown, unwatch fixes count and target',
      (tester) async {
        final host = FollowHost(
          scope: 's',
          works: <FollowWork>[
            followWork(
              id: 'w1',
              title: '两集剧',
              ended: false,
              episodes: <FollowEpisode>[
                ep(id: 'e1', order: 1, watched: true),
                ep(id: 'e2', order: 2),
              ],
            ),
          ],
        );
        await pumpFollowCenter(tester, host);
        expect(_inCard('w1', find.text('1 集')), findsOneWidget);

        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-w1')),
        );
        await tester.pump();
        expect(find.text('两集剧'), findsWidgets);
        expect(
          tester
              .widget<Text>(
                find.descendant(
                  of: find.byKey(
                    const ValueKey<String>('follow-episode-toggle-e2'),
                  ),
                  matching: find.byType(Text),
                ),
              )
              .data,
          '未看',
        );

        // Mark e2 watched.
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episode-toggle-e2')),
        );
        await tester.pump();
        expect(host.markCalls, hasLength(1));
        expect(host.markCalls.single.workId, 'w1');
        expect(host.markCalls.single.changes, <String, bool?>{'e2': true});
        expect(find.text('已保存 · 已标记「第2集」为已看'), findsOneWidget);
        expect(find.text('已保存'), findsOneWidget);
        expect(
          tester
              .widget<Text>(
                find.descendant(
                  of: find.byKey(
                    const ValueKey<String>('follow-episode-toggle-e2'),
                  ),
                  matching: find.byType(Text),
                ),
              )
              .data,
          '已看',
        );

        // Close the panel: the optimistic state is already reflected on the card.
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-close')),
        );
        await tester.pump();
        expect(_inCard('w1', find.text('0 集')), findsOneWidget);
        expect(_inCard('w1', find.text('已追平')), findsWidgets);

        // Undo sends null to restore the previous unknown state.
        await _tap(tester, find.byKey(const ValueKey<String>('follow-undo')));
        await tester.pump();
        await tester.pump();
        expect(host.markCalls, hasLength(2));
        expect(host.markCalls.last.changes, <String, bool?>{'e2': null});
        expect(find.text('已撤销'), findsOneWidget);
        expect(find.byKey(const ValueKey<String>('follow-undo')), findsNothing);
        expect(_inCard('w1', find.text('1 集')), findsOneWidget);
        expect(_inCard('w1', find.text('继续观看 第2集')), findsOneWidget);

        // Reopening the panel shows the restored unknown state again.
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-w1')),
        );
        await tester.pump();
        expect(
          tester
              .widget<Text>(
                find.descendant(
                  of: find.byKey(
                    const ValueKey<String>('follow-episode-toggle-e2'),
                  ),
                  matching: find.byType(Text),
                ),
              )
              .data,
          '未看',
        );
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-close')),
        );
        await tester.pump();
      },
    );

    testWidgets(
      'unwatch last watched episode updates count and target immediately',
      (tester) async {
        final host = FollowHost(
          scope: 's',
          works: <FollowWork>[sampleSixteen(watched: true, ended: false)],
        );
        await pumpFollowCenter(tester, host);
        expect(_inCard('w1', find.text('已追平')), findsWidgets);
        expect(_inCard('w1', find.text('0 集')), findsOneWidget);

        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-w1')),
        );
        await tester.pump();
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episode-toggle-e16')),
        );
        await tester.pump();
        expect(host.markCalls.single.changes, <String, bool?>{'e16': false});

        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-close')),
        );
        await tester.pump();
        expect(_inCard('w1', find.text('1 集')), findsOneWidget);
        expect(_inCard('w1', find.text('继续观看 第16集')), findsOneWidget);
        expect(_inCard('w1', find.text('已追平')), findsNothing);
        expect(_inCard('w1', find.text('第15集')), findsOneWidget);

        // Undo restores watched=true.
        await _tap(tester, find.byKey(const ValueKey<String>('follow-undo')));
        await tester.pump();
        await tester.pump();
        expect(host.markCalls.last.changes, <String, bool?>{'e16': true});
        expect(_inCard('w1', find.text('0 集')), findsOneWidget);
        expect(_inCard('w1', find.text('已追平')), findsWidgets);
      },
    );

    testWidgets(
      'optimistic state shows while saving; duplicate taps ignored; failure rolls back',
      (tester) async {
        final host = FollowHost(
          scope: 's',
          works: <FollowWork>[
            followWork(
              id: 'w1',
              title: '两集剧',
              ended: false,
              episodes: <FollowEpisode>[
                ep(id: 'e1', order: 1, watched: true),
                ep(id: 'e2', order: 2),
              ],
            ),
          ],
        );
        final gate = Completer<bool>();
        host.markGate = gate;
        await pumpFollowCenter(tester, host);
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-w1')),
        );
        await tester.pump();
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episode-toggle-e2')),
        );
        await tester.pump();

        // Optimistic override visible, saving indicators shown.
        expect(find.text('保存中…'), findsWidgets);
        expect(
          tester
              .widget<Text>(
                find.descendant(
                  of: find.byKey(
                    const ValueKey<String>('follow-episode-toggle-e2'),
                  ),
                  matching: find.byType(Text),
                ),
              )
              .data,
          '已看',
        );
        // Duplicate taps while saving are ignored.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-episode-toggle-e2')),
        );
        await tester.pump();
        expect(host.markCalls, hasLength(1));
        expect(find.byKey(const ValueKey<String>('follow-undo')), findsNothing);

        // Failure: rollback, error banner, never shows "已保存".
        gate.complete(false);
        await tester.pump();
        await tester.pump();
        expect(find.text('保存失败，已恢复原状态'), findsOneWidget);
        expect(find.text('保存失败，已恢复'), findsOneWidget);
        expect(find.text('已保存'), findsNothing);
        expect(find.byKey(const ValueKey<String>('follow-undo')), findsNothing);
        expect(
          tester
              .widget<Text>(
                find.descendant(
                  of: find.byKey(
                    const ValueKey<String>('follow-episode-toggle-e2'),
                  ),
                  matching: find.byType(Text),
                ),
              )
              .data,
          '未看',
        );
        expect(find.text('保存中…'), findsNothing);

        // Retry succeeds with a host that refreshes the snapshot.
        host.markGate = null;
        host.applyMarksToWorks = true;
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episode-toggle-e2')),
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('已保存 · 已标记「第2集」为已看'), findsOneWidget);
        expect(find.text('保存失败，已恢复原状态'), findsNothing);
        expect(
          tester
              .widget<Text>(
                find.descendant(
                  of: find.byKey(
                    const ValueKey<String>('follow-episode-toggle-e2'),
                  ),
                  matching: find.byType(Text),
                ),
              )
              .data,
          '已看',
        );
        // Snapshot now says e2 watched; undo sends true (previous state).
        await _tap(tester, find.byKey(const ValueKey<String>('follow-undo')));
        await tester.pump();
        await tester.pump();
        expect(host.markCalls.last.changes, <String, bool?>{'e2': true});
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-close')),
        );
        await tester.pump();
        expect(_inCard('w1', find.text('0 集')), findsOneWidget);
      },
    );
  });

  group('batch marking and undo', () {
    testWidgets(
      'select multiple episodes, mark watched, undo restores previous states',
      (tester) async {
        final host = FollowHost(
          scope: 's',
          works: <FollowWork>[
            followWork(
              id: 'w1',
              title: '四集剧',
              ended: false,
              episodes: numberedEpisodes(1, 4),
            ),
          ],
        );
        await pumpFollowCenter(tester, host);
        expect(_inCard('w1', find.text('4 集')), findsOneWidget);

        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-w1')),
        );
        await tester.pump();
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episode-batch-toggle')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('follow-batch-watched')),
          findsOneWidget,
        );
        expect(find.text('已选 0 集'), findsOneWidget);
        // Batch action disabled until something is selected.
        await tester.tap(
          find.byKey(const ValueKey<String>('follow-batch-watched')),
        );
        await tester.pump();
        expect(host.markCalls, isEmpty);

        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episode-select-e1')),
        );
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episode-select-e3')),
        );
        await tester.pump();
        expect(find.text('已选 2 集'), findsOneWidget);
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-batch-watched')),
        );
        await tester.pump();
        await tester.pump();
        expect(host.markCalls, hasLength(1));
        expect(host.markCalls.single.changes, <String, bool?>{
          'e1': true,
          'e3': true,
        });
        expect(find.text('已保存 · 已标记 2 集为已看'), findsOneWidget);
        // Batch mode exits after success.
        expect(find.text('已选 0 集'), findsNothing);
        expect(
          tester
              .widget<Text>(
                find.descendant(
                  of: find.byKey(
                    const ValueKey<String>('follow-episode-toggle-e1'),
                  ),
                  matching: find.byType(Text),
                ),
              )
              .data,
          '已看',
        );

        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-close')),
        );
        await tester.pump();
        expect(_inCard('w1', find.text('2 集')), findsOneWidget);
        expect(_inCard('w1', find.text('已看 2/4')), findsOneWidget);

        // Undo restores both previously unknown states with null.
        await _tap(tester, find.byKey(const ValueKey<String>('follow-undo')));
        await tester.pump();
        await tester.pump();
        expect(host.markCalls, hasLength(2));
        expect(host.markCalls.last.changes, <String, bool?>{
          'e1': null,
          'e3': null,
        });
        expect(_inCard('w1', find.text('4 集')), findsOneWidget);
        expect(_inCard('w1', find.text('已看 0/4')), findsOneWidget);
      },
    );

    testWidgets('batch mark unwatched updates count and next target', (
      tester,
    ) async {
      final host = FollowHost(
        scope: 's',
        works: <FollowWork>[
          followWork(
            id: 'w1',
            title: '三集剧',
            ended: false,
            episodes: numberedEpisodes(1, 3, watched: true),
          ),
        ],
      );
      await pumpFollowCenter(tester, host);
      expect(_inCard('w1', find.text('0 集')), findsOneWidget);
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-episodes-w1')),
      );
      await tester.pump();
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-episode-batch-toggle')),
      );
      await tester.pump();
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-episode-select-e1')),
      );
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-episode-select-e2')),
      );
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-batch-unwatched')),
      );
      await tester.pump();
      await tester.pump();
      expect(host.markCalls.single.changes, <String, bool?>{
        'e1': false,
        'e2': false,
      });
      expect(find.text('已保存 · 已标记 2 集为未看'), findsOneWidget);
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-episodes-close')),
      );
      await tester.pump();
      expect(_inCard('w1', find.text('2 集')), findsOneWidget);
      expect(_inCard('w1', find.text('继续观看 第1集')), findsOneWidget);
      expect(_inCard('w1', find.text('已追平')), findsNothing);

      // Undo restores true for both.
      await _tap(tester, find.byKey(const ValueKey<String>('follow-undo')));
      await tester.pump();
      await tester.pump();
      expect(host.markCalls.last.changes, <String, bool?>{
        'e1': true,
        'e2': true,
      });
      expect(_inCard('w1', find.text('0 集')), findsOneWidget);
      expect(_inCard('w1', find.text('已追平')), findsWidgets);
    });
  });

  group('restart', () {
    testWidgets('marks survive an app restart through the host snapshot', (
      tester,
    ) async {
      final host = FollowHost(
        scope: 's',
        works: <FollowWork>[
          followWork(
            id: 'w1',
            title: '两集剧',
            ended: false,
            episodes: <FollowEpisode>[
              ep(id: 'e1', order: 1, watched: true),
              ep(id: 'e2', order: 2),
            ],
          ),
        ],
      );
      host.applyMarksToWorks = true;
      await pumpFollowCenter(tester, host);
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-episodes-w1')),
      );
      await tester.pump();
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-episode-toggle-e2')),
      );
      await tester.pump();
      await tester.pump();
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-episodes-close')),
      );
      await tester.pump();
      expect(_inCard('w1', find.text('0 集')), findsOneWidget);
      expect(_inCard('w1', find.text('已追平')), findsWidgets);

      // Simulate a cold restart: brand new widget tree and host from the
      // persisted snapshot (no optimistic overrides survive).
      final restarted = FollowHost(
        scope: 's',
        works: List<FollowWork>.of(host.works),
        book: host.book,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await pumpFollowCenter(tester, restarted);
      expect(_inCard('w1', find.text('0 集')), findsOneWidget);
      expect(_inCard('w1', find.text('已追平')), findsWidgets);
      expect(_inCard('w1', find.text('继续观看 第2集')), findsNothing);
      expect(_inCard('w1', find.text('已看 2/2')), findsOneWidget);
    });
  });

  group('explicit choices and special cases', () {
    testWidgets(
      'conflicting progress requires choice; explicit play resumes its own position',
      (tester) async {
        final work = followWork(
          id: 'w1',
          title: '冲突进度剧',
          ended: false,
          episodes: <FollowEpisode>[
            ep(id: 'e1', order: 1, positionMs: 120000, durationMs: 600000),
            ep(id: 'e2', order: 2, positionMs: 300000, durationMs: 600000),
          ],
        );
        final host = FollowHost(scope: 's', works: <FollowWork>[work]);
        await pumpFollowCenter(tester, host);
        expect(_inCard('w1', find.text('选择剧集')), findsOneWidget);
        expect(_inCard('w1', find.text('有多条观看进度，请选择要继续的剧集')), findsOneWidget);
        expect(_inCard('w1', find.text('多条进度')), findsOneWidget);

        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-continue-w1')),
        );
        await tester.pump();
        expect(host.openCalls.single.episodeId, isNull);
        expect(host.openCalls.single.startMs, 0);

        // Explicit choice inside the episode panel uses that episode's position.
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-w1')),
        );
        await tester.pump();
        expect(find.text('看到 20% · 02:00 / 10:00'), findsOneWidget);
        expect(find.text('看到 50% · 05:00 / 10:00'), findsOneWidget);
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episode-play-e2')),
        );
        await tester.pump();
        await tester.pump();
        expect(host.openCalls, hasLength(2));
        expect(host.openCalls.last.workId, 'w1');
        expect(host.openCalls.last.episodeId, 'e2');
        expect(host.openCalls.last.startMs, 300000);
        // Playing from the panel closes it.
        expect(
          find.byKey(const ValueKey<String>('follow-episodes-close')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'no trusted identity shows unknown counts and opens detail for choice',
      (tester) async {
        final host = FollowHost(
          scope: 's',
          works: <FollowWork>[
            followWork(
              id: 'w1',
              title: '无身份剧',
              ended: false,
              episodes: <FollowEpisode>[
                ep(id: 'u1', order: 1, trusted: false),
                ep(id: 'u2', order: 2, trusted: false),
              ],
            ),
            followWork(
              id: 'w2',
              title: '无剧集',
              ended: null,
              episodes: const <FollowEpisode>[],
            ),
          ],
        );
        await pumpFollowCenter(tester, host);
        expect(_inCard('w1', find.text('—')), findsWidgets);
        expect(_inCard('w1', find.text('0 集')), findsNothing);
        expect(_inCard('w1', find.text('有 2 集身份待确认')), findsOneWidget);
        expect(_inCard('w1', find.text('选择剧集')), findsOneWidget);
        expect(_inCard('w1', find.text('有身份待确认的剧集，请明确选择')), findsOneWidget);
        expect(_inCard('w2', find.text('选择剧集')), findsOneWidget);
        expect(_inCard('w2', find.text('0 集')), findsNothing);

        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-continue-w1')),
        );
        await tester.pump();
        expect(host.openCalls.single.episodeId, isNull);
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-continue-w2')),
        );
        await tester.pump();
        expect(host.openCalls.last.workId, 'w2');
        expect(host.openCalls.last.episodeId, isNull);

        // Episode panel lists untrusted rows separately and disables marking.
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-w1')),
        );
        await tester.pump();
        expect(find.text('身份待确认 · 2 集'), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('follow-episode-batch-toggle')),
          findsNothing,
        );
        await tester.tap(
          find.byKey(
            const ValueKey<String>('follow-episode-untrusted-toggle-0'),
          ),
        );
        await tester.pump();
        expect(host.markCalls, isEmpty);
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episode-untrusted-play-0')),
        );
        await tester.pump();
        await tester.pump();
        expect(host.openCalls.last.episodeId, 'u1');
        expect(host.openCalls.last.startMs, 0);

        // Empty episode panel offers detail entry.
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-w2')),
        );
        await tester.pump();
        expect(find.text('暂无可信剧集信息，可在详情页查看'), findsOneWidget);
        await _tap(
          tester,
          find.byKey(const ValueKey<String>('follow-episodes-detail')),
        );
        await tester.pump();
        await tester.pump();
        expect(host.openCalls.last.workId, 'w2');
        expect(host.openCalls.last.episodeId, isNull);
      },
    );

    testWidgets('specials are listed separately and excluded from counts', (
      tester,
    ) async {
      final host = FollowHost(
        scope: 's',
        works: <FollowWork>[
          followWork(
            id: 'w1',
            title: '带特别篇',
            ended: false,
            episodes: <FollowEpisode>[
              ep(id: 'e1', order: 1, watched: true),
              ep(id: 'e2', order: 2),
              ep(id: 'sp1', order: 3, regular: false, label: '特别篇 1'),
            ],
          ),
        ],
      );
      await pumpFollowCenter(tester, host);
      expect(_inCard('w1', find.text('1 集')), findsOneWidget);
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-episodes-w1')),
      );
      await tester.pump();
      expect(find.text('正片 · 2 集'), findsOneWidget);
      expect(find.text('特别篇 · 1 集'), findsOneWidget);
      expect(find.text('特别篇 1'), findsOneWidget);
      expect(find.textContaining('特别篇不计入正片进度'), findsOneWidget);
      // Special can still be marked explicitly if trusted.
      await _tap(
        tester,
        find.byKey(const ValueKey<String>('follow-episode-special-toggle-0')),
      );
      await tester.pump();
      expect(host.markCalls.single.changes, <String, bool?>{'sp1': true});
    });
  });
}
