/// MISA-04-02 (B) host store tests: scope parsing, per-profile book slots,
/// atomic watch batch writes and corrupt handling.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/viewer_identity.dart';
import 'package:kniephos/services/follow_center/follow_book.dart';
import 'package:kniephos/services/follow_center/follow_host_store.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:kniephos/services/player/player_assistant_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _workId = 'p1|siteA|X';
const _viewer = ViewerId('viewer-default');
const _viewerB = ViewerId('viewer-b');

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('parseFollowScope splits viewer and profile', () {
    final parts = parseFollowScope('viewer-default|p1');
    expect(parts.viewerId.value, 'viewer-default');
    expect(parts.profileId, 'p1');
    expect(parts.scope, 'viewer-default|p1');

    final noProfile = parseFollowScope('viewer-default|');
    expect(noProfile.profileId, '');
    expect(noProfile.scope, 'viewer-default|');

    final noPipe = parseFollowScope('viewer-b');
    expect(noPipe.viewerId.value, 'viewer-b');
    expect(noPipe.profileId, '');
    expect(followScopeString(const ViewerId('viewer-b'), null), 'viewer-b|');
  });

  test('book saves only into the captured profile slot', () async {
    final store = await LocalStore.create();
    final scoped = FollowScopedStore(store);
    expect(
      scoped.loadBook(viewer: _viewer, profileId: 'p1')!.autoMarkWatched,
      isTrue,
    );

    final p1Book = FollowBook.empty().withPreferences(autoMarkWatched: false);
    expect(
      await scoped.saveBook(viewer: _viewer, profileId: 'p1', book: p1Book),
      isTrue,
    );
    final p2Book = FollowBook.empty().withPreferences(autoArchiveEnded: true);
    expect(
      await scoped.saveBook(viewer: _viewer, profileId: 'p2', book: p2Book),
      isTrue,
    );

    expect(
      scoped.loadBook(viewer: _viewer, profileId: 'p1')!.autoMarkWatched,
      isFalse,
    );
    expect(
      scoped.loadBook(viewer: _viewer, profileId: 'p1')!.autoArchiveEnded,
      isFalse,
    );
    expect(
      scoped.loadBook(viewer: _viewer, profileId: 'p2')!.autoArchiveEnded,
      isTrue,
    );
    expect(
      scoped.loadBook(viewer: _viewerB, profileId: 'p1')!.autoMarkWatched,
      isTrue,
    );
  });

  test('corrupt book document loads as null and refuses overwrite', () async {
    final store = await LocalStore.create();
    await store.writeScopedStringForViewer(
      LocalStore.kFollowBooks,
      _viewer,
      '{broken',
    );
    final scoped = FollowScopedStore(store);
    expect(scoped.loadBook(viewer: _viewer, profileId: 'p1'), isNull);
    expect(
      await scoped.saveBook(
        viewer: _viewer,
        profileId: 'p1',
        book: FollowBook.empty(),
      ),
      isFalse,
    );
    expect(
      store.readScopedStringForViewer(LocalStore.kFollowBooks, _viewer),
      '{broken',
    );
  });

  test(
    'applyWatchChanges writes one atomic document and accepts both key forms',
    () async {
      final store = await LocalStore.create();
      final scoped = FollowScopedStore(store);
      final ok = await scoped.applyWatchChanges(
        viewer: _viewer,
        workId: _workId,
        changes: <String, bool?>{
          '$_workId|S-E1|vunknown': true,
          'S-E2': false,
          'S-E3': null,
          'IDX4': true,
        },
        nowMs: 1000,
      );
      expect(ok, isTrue);

      final records = scoped.loadWatchRecords(_viewer);
      expect(
        records['$_workId|S-E1|vunknown']!.status,
        EpisodeWatchStatus.watched,
      );
      expect(records['$_workId|S-E1|vunknown']!.evidence, 'manual');
      expect(
        records['$_workId|S-E2|vunknown']!.status,
        EpisodeWatchStatus.unwatched,
      );
      expect(
        records['$_workId|S-E2|vunknown']!.manualUnwatchedAtMs,
        greaterThan(0),
      );
      expect(
        records['$_workId|S-E3|vunknown']!.status,
        EpisodeWatchStatus.unknown,
      );
      expect(records.containsKey('$_workId|IDX4|vunknown'), isFalse);
      expect(records.length, 3);

      // Stamps are monotonic even for repeated writes at the same nowMs.
      await scoped.applyWatchChanges(
        viewer: _viewer,
        workId: _workId,
        changes: const <String, bool?>{'S-E2': true},
        nowMs: 1000,
      );
      final updated = scoped.loadWatchRecords(_viewer);
      expect(
        updated['$_workId|S-E2|vunknown']!.status,
        EpisodeWatchStatus.watched,
      );
      expect(
        updated['$_workId|S-E2|vunknown']!.updatedAtMs,
        greaterThan(updated['$_workId|S-E1|vunknown']!.updatedAtMs),
      );

      // Marks are isolated per viewer.
      expect(scoped.loadWatchRecords(_viewerB), isEmpty);
    },
  );

  test(
    'failed watch write leaves the previous document untouched (no half batch)',
    () async {
      final store = await LocalStore.create();
      final scoped = FollowScopedStore(store);
      await scoped.applyWatchChanges(
        viewer: _viewer,
        workId: _workId,
        changes: const <String, bool?>{'S-E1': true},
        nowMs: 100,
      );
      final before = store.readScopedStringForViewer(
        LocalStore.kEpisodeWatchStates,
        _viewer,
      );
      expect(before, isNotNull);

      store.debugWriteHook = (key, write) async => false;
      final ok = await scoped.applyWatchChanges(
        viewer: _viewer,
        workId: _workId,
        changes: const <String, bool?>{'S-E2': true, 'S-E3': true},
        nowMs: 200,
      );
      store.debugWriteHook = null;
      expect(ok, isFalse);
      expect(
        store.readScopedStringForViewer(
          LocalStore.kEpisodeWatchStates,
          _viewer,
        ),
        before,
      );
      final records = scoped.loadWatchRecords(_viewer);
      expect(records.containsKey('$_workId|S-E2|vunknown'), isFalse);
      expect(
        records['$_workId|S-E1|vunknown']!.status,
        EpisodeWatchStatus.watched,
      );
    },
  );

  test('watch marks only include the requested work', () async {
    final store = await LocalStore.create();
    final scoped = FollowScopedStore(store);
    await scoped.applyWatchChanges(
      viewer: _viewer,
      workId: _workId,
      changes: const <String, bool?>{'S-E1': true},
      nowMs: 100,
    );
    await scoped.applyWatchChanges(
      viewer: _viewer,
      workId: 'p1|siteA|Y',
      changes: const <String, bool?>{'S-E1': true},
      nowMs: 100,
    );
    final marks = scoped.watchMarksFor(_viewer, _workId);
    expect(marks.length, 1);
    expect(marks.single.rawKey, '$_workId|S-E1|vunknown');
    expect(marks.single.status, 'watched');
    expect(jsonEncode(marks.single.status), '"watched"');
  });
}
