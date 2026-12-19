/// FollowBook serialization, validation, tombstones and merge rules.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/follow_center/follow_center.dart';

void main() {
  group('empty / serialization', () {
    test('empty defaults and round-trip', () {
      final book = FollowBook.empty();
      expect(book.autoMarkWatched, isTrue);
      expect(book.autoArchiveEnded, isFalse);
      expect(book.groups, isEmpty);
      expect(book.workGroups, isEmpty);
      expect(book.statuses, isEmpty);
      expect(book.updateEvents, isEmpty);
      expect(book.hasBaseline('w1'), isFalse);
      expect(book.baselineFor('w1'), isEmpty);

      final json = book.toJson();
      expect(json['version'], 1);
      final restored = FollowBook.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(json)) as Map),
      );
      expect(restored.toJson(), json);
    });

    test('missing fields are tolerated with documented defaults', () {
      final empty = FollowBook.fromJson(<String, dynamic>{});
      expect(empty.autoMarkWatched, isTrue);
      expect(empty.autoArchiveEnded, isFalse);

      final prefs = FollowBook.fromJson(<String, dynamic>{
        'preferences': <String, dynamic>{'autoMarkWatched': false},
      });
      expect(prefs.autoMarkWatched, isFalse);
      expect(prefs.autoArchiveEnded, isFalse);

      final status = FollowBook.fromJson(<String, dynamic>{
        'works': <String, dynamic>{
          'w1': <String, dynamic>{'status': 'watching'},
        },
      });
      expect(status.explicitStatusFor('w1'), FollowStatus.watching);

      final groups = FollowBook.fromJson(<String, dynamic>{
        'groups': <dynamic>[
          <String, dynamic>{'id': 'g1', 'name': ' 周末   追 '},
        ],
      });
      expect(groups.groups.single.name, '周末 追');
      expect(groups.groups.single.createdAt, 0);
      expect(groups.groups.single.updatedAt, 0);

      final legacyBaseline = FollowBook.fromJson(<String, dynamic>{
        'baselines': <String, dynamic>{
          'w1': <dynamic>['e1', 'e2'],
        },
      });
      expect(legacyBaseline.baselineFor('w1'), <String>{'e1', 'e2'});
      expect(legacyBaseline.hasBaseline('w1'), isTrue);

      final events = FollowBook.fromJson(<String, dynamic>{
        'updateEvents': <dynamic>[
          <String, dynamic>{
            'workId': 'w1',
            'episodeId': 'e17',
            'detectedAt': 5,
          },
        ],
      });
      expect(events.updateEvents.single.estimated, isFalse);
      expect(events.updateEvents.single.scheduledAt, isNull);
      expect(events.updateEvents.single.detectedAt, 5);
    });

    test('corrupted data throws and is never silently treated as empty', () {
      final corrupted = <Map<String, dynamic>>[
        <String, dynamic>{'version': 2},
        <String, dynamic>{'version': 0},
        <String, dynamic>{'version': '1'},
        <String, dynamic>{'version': null},
        <String, dynamic>{'preferences': <dynamic>[]},
        <String, dynamic>{
          'preferences': <String, dynamic>{'autoMarkWatched': 'yes'},
        },
        <String, dynamic>{
          'preferences': <String, dynamic>{'autoArchiveEnded': 1},
        },
        <String, dynamic>{
          'preferences': <String, dynamic>{'updatedAt': -1},
        },
        <String, dynamic>{'works': <dynamic>[]},
        <String, dynamic>{
          'works': <String, dynamic>{
            'w1': <String, dynamic>{'status': 'bogus'},
          },
        },
        <String, dynamic>{
          'works': <String, dynamic>{
            'w1': <String, dynamic>{'status': 7},
          },
        },
        <String, dynamic>{
          'works': <String, dynamic>{
            'w1': <String, dynamic>{'groupId': 'missing'},
          },
        },
        <String, dynamic>{
          'works': <String, dynamic>{
            'w1': <String, dynamic>{'statusUpdatedAt': 'now'},
          },
        },
        <String, dynamic>{'groups': <String, dynamic>{}},
        <String, dynamic>{
          'groups': <dynamic>[
            <String, dynamic>{'id': 'g1'},
          ],
        },
        <String, dynamic>{
          'groups': <dynamic>[
            <String, dynamic>{'name': '无标识'},
          ],
        },
        <String, dynamic>{
          'groups': <dynamic>[
            <String, dynamic>{'id': 'g1', 'name': '   '},
          ],
        },
        <String, dynamic>{
          'groups': <dynamic>[
            <String, dynamic>{'id': 'g1', 'name': '重复'},
            <String, dynamic>{'id': 'g1', 'name': '另一个'},
          ],
        },
        <String, dynamic>{
          'groups': <dynamic>[
            <String, dynamic>{'id': 'g1', 'name': '同名'},
            <String, dynamic>{'id': 'g2', 'name': ' 同名 '},
          ],
        },
        <String, dynamic>{
          'groups': <dynamic>[
            <String, dynamic>{'id': 'g1', 'name': '已删'},
          ],
          'deletedGroups': <String, dynamic>{'g1': 100},
        },
        <String, dynamic>{
          'groups': <dynamic>[
            <String, dynamic>{'id': 'g1', 'name': '组', 'updatedAt': -2},
          ],
        },
        <String, dynamic>{
          'deletedGroups': <String, dynamic>{'g1': -1},
        },
        <String, dynamic>{'baselines': <dynamic>[]},
        <String, dynamic>{
          'baselines': <String, dynamic>{'w1': 'e1'},
        },
        <String, dynamic>{
          'baselines': <String, dynamic>{
            'w1': <String, dynamic>{'known': 'e1'},
          },
        },
        <String, dynamic>{
          'baselines': <String, dynamic>{
            'w1': <String, dynamic>{
              'known': <dynamic>[1, 2],
            },
          },
        },
        <String, dynamic>{'updateEvents': <String, dynamic>{}},
        <String, dynamic>{
          'updateEvents': <dynamic>[
            <String, dynamic>{'workId': 'w1', 'episodeId': 'e1'},
          ],
        },
        <String, dynamic>{
          'updateEvents': <dynamic>[
            <String, dynamic>{
              'workId': 'w1',
              'episodeId': 'e1',
              'detectedAt': 1,
            },
            <String, dynamic>{
              'workId': 'w1',
              'episodeId': 'e1',
              'detectedAt': 2,
            },
          ],
        },
      ];
      for (var i = 0; i < corrupted.length; i++) {
        expect(
          () => FollowBook.fromJson(corrupted[i]),
          throwsA(isA<FollowBookFormatException>()),
          reason: 'corrupted case #$i should throw: ${corrupted[i]}',
        );
      }
      expect(
        () =>
            FollowBook.fromJson(<String, dynamic>{'x': 1})
                .toJson()
                .containsKey('favorites'),
        returnsNormally,
      );
    });

    test('serialized book never copies favorites, urls or watch history', () {
      final emptyBook = FollowBook.empty();
      var book = emptyBook
          .withPreferences(
            autoMarkWatched: false,
            autoArchiveEnded: true,
            at: 1,
          )
          .createGroup(id: 'g1', name: '周末', at: 2)
          .setWorkStatus('w1', FollowStatus.watching, at: 3)
          .setWorkGroup('w1', 'g1', at: 4)
          .updateBaseline('w1', <String>{'e1', 'e2'}, at: 5)
          .recordUpdateEvents(<FollowUpdateEvent>[
            const FollowUpdateEvent(
              workId: 'w1',
              episodeId: 'e3',
              detectedAt: 6,
              scheduledAt: 7,
            ),
          ]);
      final json = book.toJson();
      expect(json.keys.toSet(), <String>{
        'version',
        'preferences',
        'works',
        'groups',
        'deletedGroups',
        'deletedWorks',
        'baselines',
        'updateEvents',
      });
      final work =
          (json['works'] as Map<String, dynamic>)['w1'] as Map<String, dynamic>;
      expect(
        work.keys.toSet().difference(<String>{
          'status',
          'statusUpdatedAt',
          'groupId',
          'groupUpdatedAt',
        }),
        isEmpty,
      );
      final encoded = jsonEncode(json);
      for (final forbidden in <String>[
        'http://',
        'https://',
        'favorites',
        'history',
        'poster',
        'url',
      ]) {
        expect(encoded.contains(forbidden), isFalse, reason: forbidden);
      }
      // Round-trip through a real JSON string.
      final restored = FollowBook.fromJson(
        Map<String, dynamic>.from(jsonDecode(encoded) as Map),
      );
      expect(restored.toJson(), json);
      expect(restored.autoMarkWatched, isFalse);
      expect(restored.autoArchiveEnded, isTrue);
      expect(restored.groups.single.name, '周末');
      expect(restored.groupIdFor('w1'), 'g1');
      expect(restored.explicitStatusFor('w1'), FollowStatus.watching);
      expect(restored.baselineFor('w1'), <String>{'e1', 'e2'});
      expect(restored.updateEventFor('w1', 'e3')?.scheduledAt, 7);
      // Immutability: original book unchanged.
      expect(emptyBook.groups, isEmpty);
    });
  });

  group('groups', () {
    test('create, rename, delete and validation', () {
      final base = FollowBook.empty();
      final created = base.createGroup(id: 'g1', name: '  周末   追 ', at: 100);
      expect(created.groups.single.id, 'g1');
      expect(created.groups.single.name, '周末 追');
      expect(created.groups.single.createdAt, 100);
      expect(created.groups.single.updatedAt, 100);
      expect(created.groupById('g1')?.name, '周末 追');
      expect(base.groups, isEmpty);

      // Empty / whitespace / duplicate / too long / duplicate id.
      expect(
        () => created.createGroup(id: 'g2', name: '   ', at: 101),
        throwsA(isA<FollowBookValidationException>()),
      );
      expect(
        () => created.createGroup(id: 'g2', name: '周末 追', at: 101),
        throwsA(isA<FollowBookValidationException>()),
      );
      expect(
        () => created.createGroup(id: 'g2', name: '周末 追 ', at: 101),
        throwsA(isA<FollowBookValidationException>()),
      );
      expect(
        () => created.createGroup(id: 'g1', name: '新组', at: 101),
        throwsA(isA<FollowBookValidationException>()),
      );
      expect(
        () => created.createGroup(id: 'g2', name: 'a' * 25, at: 101),
        throwsA(isA<FollowBookValidationException>()),
      );

      // Case-insensitive duplicate for latin names.
      final latin = created.createGroup(id: 'g2', name: 'Weekend', at: 110);
      expect(
        () => latin.createGroup(id: 'g3', name: 'weekend', at: 111),
        throwsA(isA<FollowBookValidationException>()),
      );

      // Rename.
      final renamed = created.renameGroup('g1', ' 新名字 ', at: 200);
      expect(renamed.groupById('g1')?.name, '新名字');
      expect(renamed.groupById('g1')?.updatedAt, 200);
      expect(renamed.groupById('g1')?.createdAt, 100);
      expect(created.groupById('g1')?.name, '周末 追');
      // Rename to own normalized name is a no-op.
      expect(
        identical(created.renameGroup('g1', ' 周末  追 ', at: 300), created),
        isTrue,
      );
      expect(
        () => created.renameGroup('missing', '新名字', at: 200),
        throwsA(isA<FollowBookValidationException>()),
      );
      expect(
        () => latin.renameGroup('g2', '周末 追', at: 200),
        throwsA(isA<FollowBookValidationException>()),
      );
      expect(
        () => created.renameGroup('g1', '  ', at: 200),
        throwsA(isA<FollowBookValidationException>()),
      );
    });

    test('deleting a group keeps works, statuses, baselines and events', () {
      var book = FollowBook.empty()
          .createGroup(id: 'g1', name: '周末', at: 100)
          .setWorkStatus('w1', FollowStatus.watching, at: 101)
          .setWorkGroup('w1', 'g1', at: 102)
          .updateBaseline('w1', <String>{'e1', 'e2'}, at: 103)
          .recordUpdateEvents(<FollowUpdateEvent>[
            const FollowUpdateEvent(
              workId: 'w1',
              episodeId: 'e3',
              detectedAt: 104,
            ),
          ]);
      final deleted = book.deleteGroup('g1', at: 300);
      expect(deleted.groups, isEmpty);
      expect(deleted.groupById('g1'), isNull);
      expect(deleted.groupIdFor('w1'), isNull);
      expect(deleted.explicitStatusFor('w1'), FollowStatus.watching);
      expect(deleted.baselineFor('w1'), <String>{'e1', 'e2'});
      expect(deleted.updateEvents, hasLength(1));
      // Tombstone recorded so stale snapshots cannot resurrect the group.
      final json = deleted.toJson();
      expect((json['deletedGroups'] as Map<String, dynamic>)['g1'], 300);
      // Reusing the deleted id is rejected.
      expect(
        () => deleted.createGroup(id: 'g1', name: '新组', at: 400),
        throwsA(isA<FollowBookValidationException>()),
      );
      // Deleting again or deleting an unknown id is a no-op.
      expect(identical(deleted.deleteGroup('g1'), deleted), isTrue);
      expect(identical(deleted.deleteGroup('unknown'), deleted), isTrue);
      // The old snapshot still has the group; merge keeps it deleted.
      final merged = book.merge(deleted);
      expect(merged.groups, isEmpty);
      expect(merged.groupIdFor('w1'), isNull);
      expect(merged.explicitStatusFor('w1'), FollowStatus.watching);
      expect(merged.baselineFor('w1'), <String>{'e1', 'e2'});
      expect(merged.toJson(), deleted.toJson());
    });
  });

  group('work state, baseline, events', () {
    test('status and group mutations are timestamped and immutable', () {
      final base = FollowBook.empty();
      final watching = base.setWorkStatus('w1', FollowStatus.watching, at: 100);
      expect(watching.explicitStatusFor('w1'), FollowStatus.watching);
      expect(watching.statuses, <String, FollowStatus>{
        'w1': FollowStatus.watching,
      });
      // Same status is a no-op.
      expect(
        identical(
          watching.setWorkStatus('w1', FollowStatus.watching, at: 200),
          watching,
        ),
        isTrue,
      );
      // Changing status bumps monotonically even with an earlier `at`.
      final dropped = watching.setWorkStatus(
        'w1',
        FollowStatus.dropped,
        at: 50,
      );
      expect(dropped.explicitStatusFor('w1'), FollowStatus.dropped);
      final droppedJson = dropped.toJson();
      expect(
        ((droppedJson['works'] as Map<String, dynamic>)['w1']
            as Map<String, dynamic>)['statusUpdatedAt'],
        101,
      );
      // Clearing the explicit status keeps a timestamped clear marker.
      final cleared = dropped.setWorkStatus('w1', null, at: 120);
      expect(cleared.explicitStatusFor('w1'), isNull);
      expect(cleared.statuses, isEmpty);
      final clearedJson = cleared.toJson();
      final entry =
          (clearedJson['works'] as Map<String, dynamic>)['w1']
              as Map<String, dynamic>;
      expect(entry.containsKey('status'), isFalse);
      expect(entry['statusUpdatedAt'], 120);

      // Group assignment.
      final withGroup = cleared
          .createGroup(id: 'g1', name: '组', at: 130)
          .setWorkGroup('w1', 'g1', at: 140);
      expect(withGroup.groupIdFor('w1'), 'g1');
      expect(withGroup.workGroups, <String, String>{'w1': 'g1'});
      expect(
        () => withGroup.setWorkGroup('w1', 'missing', at: 150),
        throwsA(isA<FollowBookValidationException>()),
      );
      final removed = withGroup.setWorkGroup('w1', null, at: 160);
      expect(removed.groupIdFor('w1'), isNull);
      expect(removed.explicitStatusFor('w1'), isNull);

      // Batch helpers.
      final batch = FollowBook.empty()
          .createGroup(id: 'g1', name: '组', at: 100)
          .assignWorksToGroup(<String>['w1', 'w2', 'w1'], 'g1', at: 110);
      expect(batch.workGroups, <String, String>{'w1': 'g1', 'w2': 'g1'});
      final batchStatus = batch.setWorksStatus(
        <String>['w1', 'w2'],
        FollowStatus.completed,
        at: 120,
      );
      expect(batchStatus.explicitStatusFor('w1'), FollowStatus.completed);
      expect(batchStatus.explicitStatusFor('w2'), FollowStatus.completed);
      expect(batchStatus.groupIdFor('w1'), 'g1');
    });

    test('forgetWork records a tombstone and drops state/baseline/events', () {
      var book = FollowBook.empty()
          .createGroup(id: 'g1', name: '组', at: 100)
          .setWorkStatus('w1', FollowStatus.watching, at: 101)
          .setWorkGroup('w1', 'g1', at: 102)
          .updateBaseline('w1', <String>{'e1'}, at: 103)
          .recordUpdateEvents(<FollowUpdateEvent>[
            const FollowUpdateEvent(
              workId: 'w1',
              episodeId: 'e2',
              detectedAt: 104,
            ),
          ])
          .setWorkStatus('w2', FollowStatus.wantToWatch, at: 105);
      final forgotten = book.forgetWork('w1', at: 500);
      expect(forgotten.explicitStatusFor('w1'), isNull);
      expect(forgotten.groupIdFor('w1'), isNull);
      expect(forgotten.hasBaseline('w1'), isFalse);
      expect(forgotten.updateEvents, isEmpty);
      expect(forgotten.explicitStatusFor('w2'), FollowStatus.wantToWatch);
      final json = forgotten.toJson();
      expect((json['deletedWorks'] as Map<String, dynamic>)['w1'], 500);
      // Stale snapshot merge cannot resurrect any of w1's state.
      final merged = book.merge(forgotten);
      expect(merged.explicitStatusFor('w1'), isNull);
      expect(merged.groupIdFor('w1'), isNull);
      expect(merged.hasBaseline('w1'), isFalse);
      expect(merged.updateEvents, isEmpty);
      expect(merged.toJson(), forgotten.toJson());
      // A newer edit after forgetting is allowed.
      final readded = forgotten.setWorkStatus(
        'w1',
        FollowStatus.wantToWatch,
        at: 600,
      );
      expect(readded.explicitStatusFor('w1'), FollowStatus.wantToWatch);
      expect(
        readded.merge(forgotten).explicitStatusFor('w1'),
        FollowStatus.wantToWatch,
      );
    });

    test('baseline never clears memory and unions known ids', () {
      final empty = FollowBook.empty();
      // Empty input never creates a baseline.
      final stillEmpty = empty.updateBaseline('w1', <String>{}, at: 100);
      expect(identical(stillEmpty, empty), isTrue);
      expect(stillEmpty.hasBaseline('w1'), isFalse);

      final first = empty.updateBaseline('w1', <String>{'e1', 'e2'}, at: 100);
      expect(first.baselineFor('w1'), <String>{'e1', 'e2'});
      expect(first.hasBaseline('w1'), isTrue);
      // Same set is a no-op; smaller set cannot clear memory.
      expect(
        identical(
          first.updateBaseline('w1', <String>{'e1', 'e2'}, at: 200),
          first,
        ),
        isTrue,
      );
      expect(
        identical(first.updateBaseline('w1', <String>{}, at: 200), first),
        isTrue,
      );
      final shrunk = first.updateBaseline('w1', <String>{'e1'}, at: 200);
      expect(shrunk.baselineFor('w1'), <String>{'e1', 'e2'});
      expect(identical(shrunk, first), isTrue);
      final grown = first.updateBaseline('w1', <String>{'e2', 'e3'}, at: 300);
      expect(grown.baselineFor('w1'), <String>{'e1', 'e2', 'e3'});
      // Immutability.
      expect(first.baselineFor('w1'), <String>{'e1', 'e2'});
    });

    test('update events dedupe, validate and round-trip', () {
      const event = FollowUpdateEvent(
        workId: 'w1',
        episodeId: 'e17',
        detectedAt: 1000,
        scheduledAt: 2000,
        estimated: true,
      );
      final recorded = FollowBook.empty().recordUpdateEvents(
        <FollowUpdateEvent>[event],
      );
      expect(recorded.updateEvents, hasLength(1));
      expect(recorded.updateEventFor('w1', 'e17')?.scheduledAt, 2000);
      expect(recorded.updateEventFor('w1', 'e17')?.estimated, isTrue);
      expect(
        recorded
            .updateEventFor('w1', 'e17')
            ?.scheduledLocal
            ?.millisecondsSinceEpoch,
        2000,
      );
      // Duplicate is a no-op and keeps the first detection time.
      const duplicate = FollowUpdateEvent(
        workId: 'w1',
        episodeId: 'e17',
        detectedAt: 5000,
      );
      final again = recorded.recordUpdateEvents(<FollowUpdateEvent>[duplicate]);
      expect(identical(again, recorded), isTrue);
      expect(again.updateEvents.single.detectedAt, 1000);
      // Invalid entries are ignored.
      final invalid = recorded.recordUpdateEvents(<FollowUpdateEvent>[
        const FollowUpdateEvent(workId: '', episodeId: 'e1', detectedAt: 1),
        const FollowUpdateEvent(workId: 'w1', episodeId: '', detectedAt: 1),
        const FollowUpdateEvent(workId: 'w1', episodeId: 'e2', detectedAt: -1),
      ]);
      expect(identical(invalid, recorded), isTrue);
      // JSON round-trip.
      final restored = FollowBook.fromJson(
        Map<String, dynamic>.from(
          jsonDecode(jsonEncode(recorded.toJson())) as Map,
        ),
      );
      expect(restored.updateEvents.single.key, event.key);
      expect(restored.updateEventFor('w1', 'e17')?.scheduledAt, 2000);
      // Tombstoned work rejects older events.
      final forgotten = recorded.forgetWork('w1', at: 3000);
      final late = forgotten.recordUpdateEvents(<FollowUpdateEvent>[
        const FollowUpdateEvent(
          workId: 'w1',
          episodeId: 'e18',
          detectedAt: 2500,
        ),
      ]);
      expect(identical(late, forgotten), isTrue);
      final fresh = forgotten.recordUpdateEvents(<FollowUpdateEvent>[
        const FollowUpdateEvent(
          workId: 'w1',
          episodeId: 'e18',
          detectedAt: 4000,
        ),
      ]);
      expect(fresh.updateEvents, hasLength(1));
    });
  });

  group('merge', () {
    test('is commutative and idempotent for a representative pair', () {
      final a = FollowBook.empty()
          .withPreferences(autoMarkWatched: false, at: 100)
          .createGroup(id: 'g1', name: '周末', at: 110)
          .createGroup(id: 'g2', name: '待看', at: 120)
          .setWorkStatus('w1', FollowStatus.watching, at: 130)
          .setWorkGroup('w1', 'g1', at: 140)
          .updateBaseline('w1', <String>{'e1', 'e2'}, at: 150)
          .recordUpdateEvents(<FollowUpdateEvent>[
            const FollowUpdateEvent(
              workId: 'w1',
              episodeId: 'e17',
              detectedAt: 160,
            ),
          ]);
      final b = FollowBook.empty()
          .withPreferences(autoArchiveEnded: true, at: 200)
          .createGroup(id: 'g3', name: '和室友', at: 210)
          .setWorkStatus('w1', FollowStatus.dropped, at: 220)
          .setWorkStatus('w2', FollowStatus.completed, at: 230)
          .setWorkGroup('w2', 'g3', at: 240)
          .updateBaseline('w1', <String>{'e2', 'e3'}, at: 250)
          .updateBaseline('w2', <String>{'s1'}, at: 260);
      final ab = a.merge(b);
      final ba = b.merge(a);
      expect(ab.toJson(), ba.toJson());
      expect(ab.merge(b).toJson(), ab.toJson());
      expect(ab.merge(a).toJson(), ab.toJson());
      expect(ab.merge(ab).toJson(), ab.toJson());
      expect(ab.merge(FollowBook.empty()).toJson(), ab.toJson());

      // Newer wins per field.
      expect(ab.autoMarkWatched, isTrue); // b's newer prefs block
      expect(ab.autoArchiveEnded, isTrue);
      expect(ab.explicitStatusFor('w1'), FollowStatus.dropped);
      expect(ab.explicitStatusFor('w2'), FollowStatus.completed);
      expect(ab.groupIdFor('w1'), 'g1');
      expect(ab.groupIdFor('w2'), 'g3');
      expect(ab.baselineFor('w1'), <String>{'e1', 'e2', 'e3'});
      expect(ab.baselineFor('w2'), <String>{'s1'});
      expect(ab.updateEvents, hasLength(1));
      expect(ab.groups.map((g) => g.id).toSet(), <String>{'g1', 'g2', 'g3'});
    });

    test('concurrent edits on different works combine', () {
      final a = FollowBook.empty()
          .createGroup(id: 'g1', name: '甲组', at: 100)
          .setWorkGroup('w1', 'g1', at: 101)
          .setWorkStatus('w1', FollowStatus.watching, at: 102);
      final b = FollowBook.empty()
          .createGroup(id: 'g2', name: '乙组', at: 100)
          .setWorkGroup('w2', 'g2', at: 101)
          .setWorkStatus('w2', FollowStatus.wantToWatch, at: 102);
      final merged = a.merge(b);
      expect(merged.groups, hasLength(2));
      expect(merged.groupIdFor('w1'), 'g1');
      expect(merged.groupIdFor('w2'), 'g2');
      expect(merged.explicitStatusFor('w1'), FollowStatus.watching);
      expect(merged.explicitStatusFor('w2'), FollowStatus.wantToWatch);
    });

    test('newer timestamp wins and a tie is resolved deterministically', () {
      final watching = FollowBook.empty().setWorkStatus(
        'w1',
        FollowStatus.watching,
        at: 100,
      );
      final want = FollowBook.empty().setWorkStatus(
        'w1',
        FollowStatus.wantToWatch,
        at: 100,
      );
      // Same timestamp, different values: deterministic (wire name order).
      final tie1 = watching.merge(want);
      final tie2 = want.merge(watching);
      expect(tie1.toJson(), tie2.toJson());
      expect(tie1.explicitStatusFor('w1'), isNotNull);

      // Newer wins regardless of merge order.
      final newer = FollowBook.empty().setWorkStatus(
        'w1',
        FollowStatus.completed,
        at: 200,
      );
      expect(
        watching.merge(newer).explicitStatusFor('w1'),
        FollowStatus.completed,
      );
      expect(
        newer.merge(watching).explicitStatusFor('w1'),
        FollowStatus.completed,
      );

      // A clear wins a timestamp tie (deletion is not resurrected).
      final clearedTie = FollowBook.fromJson(<String, dynamic>{
        'version': 1,
        'works': <String, dynamic>{
          'w1': <String, dynamic>{'statusUpdatedAt': 100},
        },
      });
      final mergedTie = watching.merge(clearedTie);
      expect(mergedTie.explicitStatusFor('w1'), isNull);
      expect(clearedTie.merge(watching).explicitStatusFor('w1'), isNull);
      expect(mergedTie.toJson(), clearedTie.merge(watching).toJson());
    });

    test('old snapshot cannot resurrect a cleared status or deleted group', () {
      final initial = FollowBook.empty()
          .createGroup(id: 'g1', name: '周末', at: 100)
          .setWorkStatus('w1', FollowStatus.watching, at: 101)
          .setWorkGroup('w1', 'g1', at: 102);
      // Stale snapshot is kept around while the user edits on another device.
      final stale = initial;
      final clearedStatus = initial.setWorkStatus('w1', null, at: 200);
      final renamed = clearedStatus.renameGroup('g1', '周末追', at: 210);
      final deleted = renamed.deleteGroup('g1', at: 300);
      final after = deleted
          .setWorkStatus('w1', FollowStatus.completed, at: 310)
          .createGroup(id: 'g2', name: '新组', at: 320);

      // Stale snapshot merges into the new state: nothing is resurrected.
      final merged = after.merge(stale);
      expect(merged.groupById('g1'), isNull);
      expect(merged.groupById('g2'), isNotNull);
      expect(merged.groupIdFor('w1'), isNull);
      expect(merged.explicitStatusFor('w1'), FollowStatus.completed);
      expect(merged.toJson(), after.toJson());
      // The old group's stale rename also stays dead.
      final renamedStale = stale.renameGroup('g1', '旧改名', at: 220);
      expect(after.merge(renamedStale).groupById('g1'), isNull);
      expect(after.merge(renamedStale).toJson(), after.toJson());
      // Re-merging stale repeatedly is stable.
      expect(after.merge(stale).merge(stale).toJson(), after.toJson());
    });

    test('concurrent duplicate group names fold into the oldest group', () {
      final a = FollowBook.empty()
          .createGroup(id: 'g1', name: '周末', at: 100)
          .setWorkGroup('w1', 'g1', at: 110);
      final b = FollowBook.empty()
          .createGroup(id: 'g2', name: ' 周末 ', at: 200)
          .setWorkGroup('w2', 'g2', at: 210);
      final ab = a.merge(b);
      final ba = b.merge(a);
      expect(ab.toJson(), ba.toJson());
      expect(ab.groups.map((g) => g.id).toList(), <String>['g1']);
      expect(ab.groupIdFor('w1'), 'g1');
      expect(ab.groupIdFor('w2'), 'g1');
      final json = ab.toJson();
      expect((json['deletedGroups'] as Map<String, dynamic>)['g2'], 200);
      // The duplicate stays folded on later merges with the same stale book.
      expect(ab.merge(b).toJson(), json);
    });

    test(
      'work tombstones drop older baselines and events, newer edits survive',
      () {
        final base = FollowBook.empty()
            .setWorkStatus('w1', FollowStatus.watching, at: 100)
            .updateBaseline('w1', <String>{'e1'}, at: 110)
            .recordUpdateEvents(<FollowUpdateEvent>[
              const FollowUpdateEvent(
                workId: 'w1',
                episodeId: 'e2',
                detectedAt: 120,
              ),
            ]);
        final forgotten = base.forgetWork('w1', at: 200);
        final merged = base.merge(forgotten);
        expect(merged.explicitStatusFor('w1'), isNull);
        expect(merged.hasBaseline('w1'), isFalse);
        expect(merged.updateEvents, isEmpty);
        // A newer baseline after forgetting survives merge with the tombstone
        // (baseline memory is a union, so stale known ids are kept as known).
        final rebaselined = forgotten.updateBaseline('w1', <String>{
          'e9',
        }, at: 300);
        final merged2 = rebaselined.merge(base);
        expect(merged2.baselineFor('w1'), <String>{'e9', 'e1'});
        expect(merged2.explicitStatusFor('w1'), isNull);
        expect(merged2.updateEvents, isEmpty);
      },
    );

    test('group rename vs delete resolves by timestamp', () {
      final base = FollowBook.empty().createGroup(id: 'g1', name: '组', at: 100);
      final renamed = base.renameGroup('g1', '新名', at: 200);
      final deleted = base.deleteGroup('g1', at: 300);
      expect(renamed.merge(deleted).groupById('g1'), isNull);
      expect(deleted.merge(renamed).groupById('g1'), isNull);
      // A newer rename than the delete resurrects the group with the new name.
      final resurrected = base.renameGroup('g1', '更新名', at: 400);
      expect(resurrected.merge(deleted).groupById('g1')?.name, '更新名');
      expect(deleted.merge(resurrected).groupById('g1')?.name, '更新名');
    });

    test('preferences merge picks the newer block deterministically', () {
      final a = FollowBook.empty().withPreferences(
        autoArchiveEnded: true,
        at: 100,
      );
      final b = FollowBook.empty().withPreferences(
        autoMarkWatched: false,
        at: 200,
      );
      final ab = a.merge(b);
      final ba = b.merge(a);
      expect(ab.toJson(), ba.toJson());
      expect(ab.autoMarkWatched, isFalse);
      expect(ab.autoArchiveEnded, isFalse);
      final newer = FollowBook.empty().withPreferences(
        autoMarkWatched: true,
        autoArchiveEnded: true,
        at: 300,
      );
      expect(ab.merge(newer).autoArchiveEnded, isTrue);
      expect(newer.merge(ab).autoArchiveEnded, isTrue);
    });
  });
}
