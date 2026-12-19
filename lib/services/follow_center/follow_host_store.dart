/// Scope-bound host storage helpers for the follow center page (B).
///
/// AppState persists to whichever profile/member is active at call time. The
/// follow center page captures the scope when a write starts, and these
/// helpers write to that exact member + subscription slot, so a profile switch
/// mid-write can never leak A's state into B (or show B's state as A's).
library;

import 'dart:convert';

import '../../models/viewer_identity.dart';
import '../local_store.dart';
import '../player/player_assistant_prefs.dart';
import 'follow_book.dart';
import 'follow_catalog.dart';

/// Parsed member + subscription scope.
class FollowScopeParts {
  const FollowScopeParts({required this.viewerId, required this.profileId});

  final ViewerId viewerId;
  final String profileId;

  String get scope => '${viewerId.value}|$profileId';
}

/// Splits `'${viewer.value}|${profileId ?? ''}'` (AppState.followScope).
FollowScopeParts parseFollowScope(String scope) {
  final index = scope.indexOf('|');
  if (index < 0) {
    return FollowScopeParts(viewerId: ViewerId(scope), profileId: '');
  }
  return FollowScopeParts(
    viewerId: ViewerId(scope.substring(0, index)),
    profileId: scope.substring(index + 1),
  );
}

String followScopeString(ViewerId viewer, String? profileId) =>
    '${viewer.value}|${profileId ?? ''}';

class FollowScopedStore {
  const FollowScopedStore(this.store);

  final LocalStore store;

  String? _readBookDoc(ViewerId viewer) =>
      store.readScopedStringForViewer(LocalStore.kFollowBooks, viewer);

  /// Loads the FollowBook for [viewer] + [profileId]. Returns `null` when the
  /// stored document is corrupt; the caller must keep the raw text and stop
  /// writing back.
  FollowBook? loadBook({required ViewerId viewer, required String profileId}) {
    final raw = _readBookDoc(viewer);
    if (raw == null || raw.isEmpty) return FollowBook.empty();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final payloadRaw = decoded[profileId];
      if (payloadRaw is! String || payloadRaw.isEmpty) {
        return FollowBook.empty();
      }
      final payload = jsonDecode(payloadRaw);
      if (payload is! Map) return null;
      return FollowBook.fromJson(Map<String, dynamic>.from(payload));
    } catch (_) {
      return null;
    }
  }

  /// Saves [book] into the captured member + subscription slot only.
  Future<bool> saveBook({
    required ViewerId viewer,
    required String profileId,
    required FollowBook book,
  }) async {
    final raw = _readBookDoc(viewer);
    final doc = <String, dynamic>{};
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map) return false;
        doc.addAll(Map<String, dynamic>.from(decoded));
      } catch (_) {
        return false;
      }
    }
    doc[profileId] = jsonEncode(book.toJson());
    return store.writeScopedStringForViewer(
      LocalStore.kFollowBooks,
      viewer,
      jsonEncode(doc),
    );
  }

  /// Loads the player-shared watch records for [viewer].
  Map<String, EpisodeWatchRecord> loadWatchRecords(ViewerId viewer) {
    final raw = store.readScopedStringForViewer(
      LocalStore.kEpisodeWatchStates,
      viewer,
    );
    return _parseWatchDoc(raw).entries;
  }

  /// Converts watch records to catalog marks for the current work snapshot.
  List<FollowWatchMark> watchMarksFor(
    ViewerId viewer,
    String workId, {
    Map<String, EpisodeWatchRecord>? records,
  }) {
    final source = records ?? loadWatchRecords(viewer);
    final prefix = '$workId|';
    final marks = <FollowWatchMark>[];
    for (final record in source.values) {
      if (!record.key.startsWith(prefix)) continue;
      marks.add(
        FollowWatchMark(
          rawKey: record.key,
          status: record.status.name,
          positionMs: record.positionMs,
          durationMs: record.durationMs,
          updatedAtMs: record.updatedAtMs,
        ),
      );
    }
    return marks;
  }

  /// Atomically applies a batch of watched changes (true / false / null) to
  /// the player-shared watch document of [viewer].
  ///
  /// All changes are computed into one document and written once; a failed
  /// write leaves the previous document untouched (no half batch). Keys may
  /// be canonical tokens (`S1E17`) or legacy full keys
  /// (`workId|S1E17|vunknown`).
  Future<bool> applyWatchChanges({
    required ViewerId viewer,
    required String workId,
    required Map<String, bool?> changes,
    int? nowMs,
  }) async {
    if (changes.isEmpty) return true;
    final raw = store.readScopedStringForViewer(
      LocalStore.kEpisodeWatchStates,
      viewer,
    );
    final doc = _parseWatchDoc(raw);
    final entries = doc.entries;
    final deleted = doc.deleted;
    var changed = false;
    for (final entry in changes.entries) {
      final ref = resolveFollowEpisodeRef(workId, entry.key);
      if (ref.workId != workId) continue;
      if (ref.token.isEmpty) continue;
      if (!parseFollowEpisodeToken(ref.token).trusted) continue;
      final stateKey = ref.stateKey;
      final existing = entries[stateKey];
      final previousStamp = existing?.updatedAtMs ?? 0;
      final base = nowMs ?? DateTime.now().millisecondsSinceEpoch;
      final stamp = base > previousStamp ? base : previousStamp + 1;
      final duration = existing?.durationMs ?? 0;
      final EpisodeWatchRecord record;
      switch (entry.value) {
        case true:
          record = EpisodeWatchRecord(
            key: stateKey,
            status: EpisodeWatchStatus.watched,
            positionMs: duration,
            durationMs: duration,
            updatedAtMs: stamp,
            evidence: 'manual',
          );
        case false:
          record = EpisodeWatchRecord(
            key: stateKey,
            status: EpisodeWatchStatus.unwatched,
            positionMs: 0,
            durationMs: duration,
            updatedAtMs: stamp,
            evidence: 'manual',
            manualUnwatchedAtMs: stamp,
          );
        case null:
          record = EpisodeWatchRecord(
            key: stateKey,
            status: EpisodeWatchStatus.unknown,
            positionMs: 0,
            durationMs: duration,
            updatedAtMs: stamp,
            evidence: 'manual',
          );
      }
      entries[stateKey] = record;
      deleted.remove(stateKey);
      changed = true;
    }
    if (!changed) return true;
    // Bounded like the player store: keep the most recent 400 entries.
    final sorted = entries.values.toList()
      ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    final trimmed = sorted.take(400).toList();
    final encoded = jsonEncode(<String, dynamic>{
      'version': 2,
      'entries': {for (final record in trimmed) record.key: record.toJson()},
      if (deleted.isNotEmpty) 'deleted': deleted,
    });
    return store.writeScopedStringForViewer(
      LocalStore.kEpisodeWatchStates,
      viewer,
      encoded,
    );
  }

  ({Map<String, EpisodeWatchRecord> entries, Map<String, int> deleted})
  _parseWatchDoc(String? raw) {
    if (raw == null || raw.isEmpty) {
      return (
        entries: <String, EpisodeWatchRecord>{},
        deleted: <String, int>{},
      );
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return (
          entries: <String, EpisodeWatchRecord>{},
          deleted: <String, int>{},
        );
      }
      final entries = <String, EpisodeWatchRecord>{};
      final rawEntries = decoded['entries'];
      if (rawEntries is Map) {
        rawEntries.forEach((key, value) {
          final record = EpisodeWatchRecord.tryFromJson(value);
          if (record != null) entries[record.key] = record;
        });
      }
      final deleted = <String, int>{};
      final rawDeleted = decoded['deleted'];
      if (rawDeleted is Map) {
        rawDeleted.forEach((key, value) {
          if (value is num && value >= 0) {
            deleted[key.toString()] = value.toInt();
          }
        });
      }
      return (entries: entries, deleted: deleted);
    } catch (_) {
      return (
        entries: <String, EpisodeWatchRecord>{},
        deleted: <String, int>{},
      );
    }
  }
}
