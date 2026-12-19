/// Trusted episode catalog and launch planning for MISA-04-02 (B).
///
/// This library is pure Dart (no Flutter / storage / network). It turns the
/// host's detail lines into one canonical episode identity per trusted
/// episode, merges watch states (accepting both the legacy full watch-state
/// key `workId|S1E17|vunknown` and the short token `S1E17`), and produces the
/// three-state launch result for A: openable / needsChoice / unavailable.
///
/// The catalog never stores playback URLs, request headers or credentials.
library;

import '../matching/episode_normalizer.dart';
import 'follow_book.dart';
import 'follow_episode_rules.dart';
import 'follow_models.dart';

/// How trustworthy an episode's schedule date is.
enum FollowScheduleTrust {
  /// Explicit date from the source (not estimated).
  confirmed,

  /// Source-provided estimated date.
  estimated,

  /// No schedule data; a local detection date is never used as air date.
  none,
}

/// Parsed identity of one episode token.
class FollowEpisodeIdentity {
  const FollowEpisodeIdentity({
    required this.token,
    required this.season,
    required this.episode,
    required this.dateOrdinal,
    required this.isSpecial,
    required this.trusted,
    required this.untrustedIndex,
  });

  final String token;
  final int? season;
  final int? episode;
  final String? dateOrdinal;
  final bool isSpecial;

  /// False for legacy index tokens (`IDX3`) or unparsable strings.
  final bool trusted;
  final int? untrustedIndex;

  bool get isRegular => !isSpecial && dateOrdinal == null;

  /// Trusted regular ordering; null when not a trusted regular episode.
  int? get order => isRegular && trusted ? episode : null;

  bool get isUntrusted => !trusted;
}

/// One canonical episode reference resolved from either key form.
class FollowEpisodeRef {
  const FollowEpisodeRef({
    required this.workId,
    required this.token,
    required this.versionId,
    required this.legacyFullKey,
  });

  final String workId;
  final String token;

  /// `'unknown'` when the source does not provide a trusted edit version.
  final String versionId;

  /// True when the input was a full watch-state key (`workId|S1E17|vunknown`).
  final bool legacyFullKey;

  String get stateKey => followWatchStateKeyFor(
    workId: workId,
    token: token,
    versionId: versionId,
  );

  FollowEpisodeIdentity get identity => parseFollowEpisodeToken(token);

  @override
  String toString() =>
      'FollowEpisodeRef($workId, $token, v$versionId, legacy=$legacyFullKey)';
}

final RegExp _regularToken = RegExp(r'^S(\d+|-)?E(\d+)$');
final RegExp _specialToken = RegExp(r'^SP(\d+)(?::(\d+|-))?$');
final RegExp _dateToken = RegExp(r'^D(\d{4,8})$');
final RegExp _indexToken = RegExp(r'^IDX(\d+)(?:@.*)?$');

/// Parses a canonical token (`S1E17`, `S-E3`, `SP1:2`, `D20261218`, `IDX3`).
FollowEpisodeIdentity parseFollowEpisodeToken(String rawToken) {
  final token = rawToken.trim();
  final regular = _regularToken.firstMatch(token);
  if (regular != null) {
    final season = int.tryParse(regular.group(1) ?? '');
    final episode = int.tryParse(regular.group(2) ?? '') ?? 0;
    return FollowEpisodeIdentity(
      token: token,
      season: season,
      episode: episode,
      dateOrdinal: null,
      isSpecial: false,
      trusted: true,
      untrustedIndex: null,
    );
  }
  final special = _specialToken.firstMatch(token);
  if (special != null) {
    final number = int.tryParse(special.group(1) ?? '') ?? 0;
    final season = int.tryParse(special.group(2) ?? '');
    return FollowEpisodeIdentity(
      token: token,
      season: season,
      episode: number,
      dateOrdinal: null,
      isSpecial: true,
      trusted: true,
      untrustedIndex: null,
    );
  }
  final date = _dateToken.firstMatch(token);
  if (date != null) {
    return FollowEpisodeIdentity(
      token: token,
      season: null,
      episode: null,
      dateOrdinal: date.group(1),
      isSpecial: false,
      trusted: true,
      untrustedIndex: null,
    );
  }
  final index = _indexToken.firstMatch(token);
  return FollowEpisodeIdentity(
    token: token,
    season: null,
    episode: null,
    dateOrdinal: null,
    isSpecial: false,
    trusted: false,
    untrustedIndex: index == null ? null : int.tryParse(index.group(1) ?? ''),
  );
}

/// Builds the canonical watch-state key shared with the player.
String followWatchStateKeyFor({
  required String workId,
  required String token,
  String versionId = 'unknown',
}) {
  final version = versionId.trim().isEmpty ? 'unknown' : versionId.trim();
  return '$workId|${token.trim()}|v$version';
}

/// Extracts the token from a full watch-state key; returns null when the key
/// does not belong to [workId].
String? followEpisodeTokenFromStateKey(String workId, String stateKey) {
  final prefix = '$workId|';
  if (!stateKey.startsWith(prefix)) return null;
  final rest = stateKey.substring(prefix.length);
  final separator = rest.lastIndexOf('|v');
  final token = separator < 0 ? rest : rest.substring(0, separator);
  return token.trim().isEmpty ? null : token;
}

/// Maps either a short token (`S1E17`) or a legacy full watch key
/// (`workId|S1E17|vunknown`) to one canonical reference.
FollowEpisodeRef resolveFollowEpisodeRef(String workId, String rawId) {
  final value = rawId.trim();
  final prefix = '$workId|';
  if (value.startsWith(prefix)) {
    final rest = value.substring(prefix.length);
    final separator = rest.lastIndexOf('|v');
    final token = separator < 0 ? rest : rest.substring(0, separator);
    final version = separator < 0 ? 'unknown' : rest.substring(separator + 2);
    return FollowEpisodeRef(
      workId: workId,
      token: token.trim(),
      versionId: version.trim().isEmpty ? 'unknown' : version.trim(),
      legacyFullKey: true,
    );
  }
  return FollowEpisodeRef(
    workId: workId,
    token: value,
    versionId: 'unknown',
    legacyFullKey: false,
  );
}

/// Normalizes any episode id to the canonical token used by catalog, book
/// baselines/events and launch plans.
String normalizeFollowEpisodeId(String workId, String rawId) =>
    resolveFollowEpisodeRef(workId, rawId).token;

/// Trusted ended detection from remarks.
///
/// Returns `true` only for explicit complete markers, `false` for explicit
/// ongoing/updating markers, and `null` when unknown. It deliberately does
/// not use a loose `contains('完结')` / `contains('全') && contains('集')`
/// test, so `未完结`, `更新至 16 集`, `全网更新至 17 集` are never archived.
bool? parseTrustedFollowEnded(String? remarks) {
  final text = remarks?.trim() ?? '';
  if (text.isEmpty) return null;
  if (text.contains('未完结') ||
      text.contains('未完') ||
      text.contains('连载') ||
      text.contains('更新') ||
      text.contains('待续')) {
    return false;
  }
  if (text.contains('完结') || text.contains('已完') || text.contains('全集')) {
    return true;
  }
  if (RegExp(r'全\s*\d+\s*集').hasMatch(text)) return true;
  if (RegExp(r'\d+\s*集\s*全').hasMatch(text)) return true;
  if (RegExp(r'共\s*\d+\s*集').hasMatch(text)) return true;
  return null;
}

/// Detects an explicit edit/version tag from an episode label.
String? detectFollowVersionTag(String label) {
  final text = label.trim();
  if (text.isEmpty) return null;
  if (text.contains('导演剪辑') || text.contains('导演版')) return 'director';
  if (text.contains('未删减') || text.contains('无删减')) return 'uncut';
  if (text.contains('加长版') || text.contains('延长版')) return 'extended';
  if (text.contains('电影版') || text.contains('剧场版')) return 'theatrical';
  if (text.contains('预告') || text.contains('花絮')) return 'extra';
  return null;
}

/// One raw episode line from a detail source (name + optional schedule).
class FollowCatalogRawEpisode {
  const FollowCatalogRawEpisode(
    this.name, {
    this.scheduledAt,
    this.estimated = false,
    this.token,
  });

  final String name;
  final DateTime? scheduledAt;
  final bool estimated;

  /// Optional pre-parsed canonical token (used when rebuilding from a legacy
  /// snapshot so identity tokens stay identical).
  final String? token;
}

/// One raw detail line (flag) with its episodes in source order.
class FollowCatalogRawLine {
  const FollowCatalogRawLine({required this.flag, required this.episodes});

  final String flag;
  final List<FollowCatalogRawEpisode> episodes;
}

/// Where a canonical episode appears inside one current detail line.
class FollowCatalogPresence {
  const FollowCatalogPresence({
    required this.flag,
    required this.index,
    required this.label,
  });

  final String flag;
  final int index;
  final String label;
}

/// One canonical episode merged across all lines of a work.
class FollowCatalogEpisode {
  const FollowCatalogEpisode({
    required this.token,
    required this.label,
    required this.order,
    required this.regular,
    required this.trusted,
    required this.isSpecial,
    required this.lines,
    required this.available,
    required this.missingNow,
    required this.conflict,
    required this.scheduledAt,
    required this.estimated,
    required this.versionTags,
  });

  final String token;
  final String label;
  final int? order;
  final bool regular;
  final bool trusted;
  final bool isSpecial;

  /// Presences in current detail line order; empty when the episode is only
  /// remembered from an earlier snapshot.
  final List<FollowCatalogPresence> lines;

  /// True when at least one current line can play this episode.
  final bool available;

  /// True when the episode was remembered but is absent from the latest
  /// detail (temporary takedown / partial source). Kept, never dropped.
  final bool missingNow;

  /// Null when clean; `'season'` for same episode number in different
  /// seasons; `'version'` for same token with different edit tags.
  final String? conflict;

  final DateTime? scheduledAt;
  final bool estimated;
  final List<String> versionTags;

  bool get hasConflict => conflict != null;

  FollowScheduleTrust get scheduleTrust => scheduledAt == null
      ? FollowScheduleTrust.none
      : (estimated
            ? FollowScheduleTrust.estimated
            : FollowScheduleTrust.confirmed);
}

/// Trusted catalog for one followed work.
class FollowCatalog {
  const FollowCatalog({
    required this.workId,
    required this.title,
    required this.subtitle,
    required this.ended,
    required this.episodes,
    required this.specials,
    required this.untrusted,
    required this.flags,
    required this.stale,
    required this.refreshed,
  });

  final String workId;
  final String title;
  final String? subtitle;
  final bool? ended;

  /// Trusted regular episodes sorted by order, then token.
  final List<FollowCatalogEpisode> episodes;

  /// Trusted specials / date episodes (never counted as regular episodes).
  final List<FollowCatalogEpisode> specials;

  /// Untrusted episodes (legacy index tokens). Never used for identity,
  /// baseline updates or automatic launch.
  final List<FollowCatalogEpisode> untrusted;

  final List<String> flags;

  /// True when the latest refresh failed / returned empty and this catalog
  /// keeps the previous snapshot.
  final bool stale;

  /// True when the latest refresh produced at least one usable episode.
  final bool refreshed;

  bool get hasTrustedRegular => episodes.isNotEmpty;
  int get untrustedCount => untrusted.length;

  FollowCatalogEpisode? episodeByToken(String token) {
    final clean = token.trim();
    for (final episode in episodes) {
      if (episode.token == clean) return episode;
    }
    for (final episode in specials) {
      if (episode.token == clean) return episode;
    }
    for (final episode in untrusted) {
      if (episode.token == clean) return episode;
    }
    return null;
  }

  FollowCatalog withStale() {
    return FollowCatalog(
      workId: workId,
      title: title,
      subtitle: subtitle,
      ended: ended,
      episodes: episodes,
      specials: specials,
      untrusted: untrusted,
      flags: flags,
      stale: true,
      refreshed: refreshed,
    );
  }
}

/// Builds a trusted catalog from detail lines.
///
/// When [previous] is given and the new lines are empty/unusable, the previous
/// catalog is kept and marked [FollowCatalog.stale] (no fake updates, no
/// dropped episodes). Episodes remembered in [previous] but missing from the
/// new lines are kept with `missingNow = true, available = false`.
FollowCatalog buildFollowCatalogFromLines({
  required String workId,
  required String title,
  String? subtitle,
  String? remarks,
  required List<FollowCatalogRawLine> lines,
  FollowCatalog? previous,
}) {
  final hasAny = lines.any((line) => line.episodes.isNotEmpty);
  if (!hasAny) {
    if (previous != null) return previous.withStale();
    return FollowCatalog(
      workId: workId,
      title: title,
      subtitle: subtitle,
      ended: parseTrustedFollowEnded(remarks),
      episodes: const <FollowCatalogEpisode>[],
      specials: const <FollowCatalogEpisode>[],
      untrusted: const <FollowCatalogEpisode>[],
      flags: const <String>[],
      stale: true,
      refreshed: false,
    );
  }

  final lineOrder = <String>[];
  final byToken = <String, _CatalogDraft>{};
  final untrustedByLine = <String, List<_CatalogDraft>>{};

  for (final line in lines) {
    if (!lineOrder.contains(line.flag)) lineOrder.add(line.flag);
    for (var index = 0; index < line.episodes.length; index++) {
      final raw = line.episodes[index];
      final info = normalizeEpisodeInfo(raw.name);
      final label = raw.name.trim().isEmpty
          ? '第${index + 1}集'
          : raw.name.trim();
      String token;
      var regular = true;
      var isSpecial = false;
      final overrideToken = raw.token?.trim();
      if (overrideToken != null && overrideToken.isNotEmpty) {
        token = overrideToken;
        final overrideIdentity = parseFollowEpisodeToken(token);
        regular = overrideIdentity.isRegular;
        isSpecial = overrideIdentity.isSpecial;
      } else if (info.isSpecial) {
        token = 'SP${info.episode ?? 0}:${info.season ?? '-'}';
        regular = false;
        isSpecial = true;
      } else if (info.dateOrdinal != null) {
        token = 'D${info.dateOrdinal}';
        regular = false;
      } else if (info.episode != null) {
        token = 'S${info.season ?? '-'}E${info.episode}';
      } else {
        token = 'IDX$index';
        regular = false;
      }
      final identity = parseFollowEpisodeToken(token);
      final versionTag = detectFollowVersionTag(label);
      if (!identity.trusted) {
        // Untrusted index tokens from different lines are never merged.
        untrustedByLine
            .putIfAbsent(line.flag, () => <_CatalogDraft>[])
            .add(
              _CatalogDraft(
                  token: token,
                  label: label,
                  order: null,
                  regular: false,
                  trusted: false,
                  isSpecial: false,
                  scheduledAt: raw.scheduledAt,
                  estimated: raw.estimated,
                  versionTag: versionTag,
                )
                ..presences.add(
                  FollowCatalogPresence(
                    flag: line.flag,
                    index: index,
                    label: label,
                  ),
                ),
            );
        continue;
      }
      final draft = byToken.putIfAbsent(
        token,
        () => _CatalogDraft(
          token: token,
          label: label,
          order: identity.order,
          regular: regular && identity.isRegular,
          trusted: true,
          isSpecial: isSpecial,
          scheduledAt: raw.scheduledAt,
          estimated: raw.estimated,
          versionTag: versionTag,
        ),
      );
      if (draft.scheduledAt == null && raw.scheduledAt != null) {
        draft.scheduledAt = raw.scheduledAt;
        draft.estimated = raw.estimated;
      }
      draft.presences.add(
        FollowCatalogPresence(flag: line.flag, index: index, label: label),
      );
      if (versionTag != null) draft.versionTags.add(versionTag);
    }
  }

  // Same episode number with different season values -> season conflict.
  final byNumber = <int, List<_CatalogDraft>>{};
  for (final draft in byToken.values) {
    if (!draft.trusted || !draft.regular) continue;
    final identity = parseFollowEpisodeToken(draft.token);
    final number = identity.episode;
    if (number == null) continue;
    byNumber.putIfAbsent(number, () => <_CatalogDraft>[]).add(draft);
  }
  for (final bucket in byNumber.values) {
    if (bucket.length < 2) continue;
    final seasons = <String>{
      for (final draft in bucket)
        '${parseFollowEpisodeToken(draft.token).season ?? '-'}',
    };
    if (seasons.length > 1) {
      for (final draft in bucket) {
        draft.conflict ??= 'season';
      }
    }
  }

  // Same token with differing edit tags (or one tagged + one untagged).
  for (final draft in byToken.values) {
    final tags = <String>{...draft.versionTags};
    if (tags.length > 1) {
      draft.conflict ??= 'version';
    } else if (tags.length == 1 && draft.presences.length > 1) {
      // A line that labels a different edit than another line for the same
      // token cannot be merged silently.
      final taggedLines = <String>{
        for (final p in draft.presences)
          if (detectFollowVersionTag(p.label) != null) p.flag,
      };
      if (taggedLines.isNotEmpty &&
          taggedLines.length < _distinctFlags(draft)) {
        draft.conflict ??= 'version';
      }
    }
  }

  // Merge remembered episodes from the previous catalog.
  final previousByToken = <String, FollowCatalogEpisode>{};
  if (previous != null) {
    for (final episode in <FollowCatalogEpisode>[
      ...previous.episodes,
      ...previous.specials,
    ]) {
      previousByToken[episode.token] = episode;
    }
  }
  for (final entry in previousByToken.entries) {
    final existing = byToken[entry.key];
    if (existing == null) {
      final old = entry.value;
      byToken[entry.key] = _CatalogDraft(
        token: old.token,
        label: old.label,
        order: old.order,
        regular: old.regular,
        trusted: old.trusted,
        isSpecial: old.isSpecial,
        scheduledAt: old.scheduledAt,
        estimated: old.estimated,
        versionTag: old.versionTags.isEmpty ? null : old.versionTags.first,
        conflict: old.conflict,
      )..missingNow = true;
      if (old.versionTags.isNotEmpty) {
        byToken[entry.key]!.versionTags.addAll(old.versionTags);
      }
      // Remembered presences stay for reference but are not available now.
      for (final presence in old.lines) {
        byToken[entry.key]!.presences.add(
          FollowCatalogPresence(
            flag: presence.flag,
            index: presence.index,
            label: presence.label,
          ),
        );
      }
    } else if (existing.scheduledAt == null &&
        entry.value.scheduledAt != null) {
      existing.scheduledAt = entry.value.scheduledAt;
      existing.estimated = entry.value.estimated;
    }
  }

  final regular = <FollowCatalogEpisode>[];
  final specials = <FollowCatalogEpisode>[];
  final untrusted = <FollowCatalogEpisode>[];
  for (final draft in byToken.values) {
    final episode = draft.build();
    if (episode.isSpecial || !episode.regular) {
      specials.add(episode);
    } else {
      regular.add(episode);
    }
  }
  for (final entry in untrustedByLine.entries) {
    final multiLine = lineOrder.length > 1;
    for (final draft in entry.value) {
      // With multiple lines, index tokens must stay distinct per line.
      final token = multiLine ? '${draft.token}@${entry.key}' : draft.token;
      final copy = _CatalogDraft(
        token: token,
        label: draft.label,
        order: null,
        regular: false,
        trusted: false,
        isSpecial: false,
        scheduledAt: draft.scheduledAt,
        estimated: draft.estimated,
        versionTag: draft.versionTag,
      )..presences.addAll(draft.presences);
      untrusted.add(copy.build());
    }
  }
  regular.sort(_compareCatalogEpisodes);
  specials.sort(_compareCatalogEpisodes);
  untrusted.sort((a, b) => a.token.compareTo(b.token));

  return FollowCatalog(
    workId: workId,
    title: title,
    subtitle: subtitle,
    ended: parseTrustedFollowEnded(remarks),
    episodes: List<FollowCatalogEpisode>.unmodifiable(regular),
    specials: List<FollowCatalogEpisode>.unmodifiable(specials),
    untrusted: List<FollowCatalogEpisode>.unmodifiable(untrusted),
    flags: List<String>.unmodifiable(lineOrder),
    stale: false,
    refreshed: true,
  );
}

int _distinctFlags(_CatalogDraft draft) =>
    draft.presences.map((p) => p.flag).toSet().length;

int _compareCatalogEpisodes(FollowCatalogEpisode a, FollowCatalogEpisode b) {
  final oa = a.order;
  final ob = b.order;
  if (oa != null && ob != null) {
    final byOrder = oa.compareTo(ob);
    if (byOrder != 0) return byOrder;
  } else if (oa != null) {
    return -1;
  } else if (ob != null) {
    return 1;
  }
  return a.token.compareTo(b.token);
}

class _CatalogDraft {
  _CatalogDraft({
    required this.token,
    required this.label,
    required this.order,
    required this.regular,
    required this.trusted,
    required this.isSpecial,
    required this.scheduledAt,
    required this.estimated,
    required this.versionTag,
    this.conflict,
  });

  final String token;
  final String label;
  final int? order;
  final bool regular;
  final bool trusted;
  final bool isSpecial;
  DateTime? scheduledAt;
  bool estimated;
  final String? versionTag;
  String? conflict;
  bool missingNow = false;
  final List<FollowCatalogPresence> presences = <FollowCatalogPresence>[];
  final Set<String> versionTags = <String>{};

  FollowCatalogEpisode build() {
    final list = List<FollowCatalogPresence>.unmodifiable(presences);
    final hasCurrent = !missingNow && list.isNotEmpty;
    return FollowCatalogEpisode(
      token: token,
      label: label,
      order: order,
      regular: regular,
      trusted: trusted,
      isSpecial: isSpecial,
      lines: list,
      available: hasCurrent,
      missingNow: missingNow,
      conflict: conflict,
      scheduledAt: scheduledAt,
      estimated: estimated,
      versionTags: List<String>.unmodifiable(versionTags),
    );
  }
}

/// One watch-state mark passed from the host (decoupled from player store).
class FollowWatchMark {
  const FollowWatchMark({
    required this.rawKey,
    required this.status,
    this.positionMs = 0,
    this.durationMs = 0,
    this.updatedAtMs = 0,
  });

  /// Either the full watch-state key or a short token.
  final String rawKey;

  /// `watched` | `unwatched` | `inProgress` | `unknown`.
  final String status;
  final int positionMs;
  final int durationMs;
  final int updatedAtMs;
}

/// Builds the host [FollowWork] snapshot from catalog + watch marks.
///
/// * Episode ids are canonical tokens (`S1E17`), so the same episode from two
///   lines appears once and book baselines/events match.
/// * Watch marks keyed by legacy full keys are mapped to the same token.
/// * Legacy snapshot episodes not in the catalog are appended as fallback
///   (history-only progress) without inventing extra episodes.
FollowWork buildFollowWorkFromCatalog({
  required FollowCatalog catalog,
  required List<FollowWatchMark> watchMarks,
  List<FollowEpisode> legacyEpisodes = const <FollowEpisode>[],
}) {
  final marksByToken = <String, List<FollowWatchMark>>{};
  for (final mark in watchMarks) {
    final ref = resolveFollowEpisodeRef(catalog.workId, mark.rawKey);
    if (ref.workId != catalog.workId) continue;
    marksByToken.putIfAbsent(ref.token, () => <FollowWatchMark>[]).add(mark);
  }

  FollowEpisode fromCatalog(FollowCatalogEpisode episode) {
    final marks = marksByToken[episode.token] ?? const <FollowWatchMark>[];
    bool? watched;
    var positionMs = 0;
    var durationMs = 0;
    DateTime? lastPlayedAt;
    var latest = -1;
    for (final mark in marks) {
      switch (mark.status) {
        case 'watched':
          watched = true;
        case 'unwatched':
          watched ??= false;
        case 'inProgress':
          watched ??= false;
          if (mark.updatedAtMs >= latest) {
            latest = mark.updatedAtMs;
            positionMs = mark.positionMs;
            durationMs = mark.durationMs;
            if (mark.updatedAtMs > 0) {
              lastPlayedAt = DateTime.fromMillisecondsSinceEpoch(
                mark.updatedAtMs,
              );
            }
          }
        case 'unknown':
          break;
      }
    }
    // Explicit watched wins; otherwise latest progress is used.
    if (marks.any((m) => m.status == 'watched')) {
      watched = true;
      final rec = marks
          .where((m) => m.status == 'watched')
          .reduce((a, b) => a.updatedAtMs >= b.updatedAtMs ? a : b);
      durationMs = rec.durationMs > 0 ? rec.durationMs : durationMs;
      positionMs = rec.durationMs > 0 ? rec.durationMs : positionMs;
      if (rec.updatedAtMs > 0) {
        lastPlayedAt = DateTime.fromMillisecondsSinceEpoch(rec.updatedAtMs);
      }
    } else if (marks.any((m) => m.status == 'unwatched')) {
      final rec = marks
          .where((m) => m.status == 'unwatched')
          .reduce((a, b) => a.updatedAtMs >= b.updatedAtMs ? a : b);
      if (latest <= rec.updatedAtMs) {
        watched = false;
        positionMs = 0;
      }
    }
    return (
      id: episode.token,
      label: episode.label,
      order: episode.order,
      regular: episode.regular,
      trusted: episode.trusted,
      available: episode.available,
      watched: watched,
      positionMs: positionMs,
      durationMs: durationMs,
      lastPlayedAt: lastPlayedAt,
      scheduledAt: episode.scheduledAt,
      estimated: episode.estimated,
    );
  }

  final episodes = <FollowEpisode>[];
  final seen = <String>{};
  for (final episode in catalog.episodes) {
    episodes.add(fromCatalog(episode));
    seen.add(episode.token);
  }
  for (final episode in catalog.specials) {
    episodes.add(fromCatalog(episode));
    seen.add(episode.token);
  }
  for (final episode in catalog.untrusted) {
    episodes.add(fromCatalog(episode));
    seen.add(episode.token);
  }

  // Fallback for history-only / legacy snapshot episodes not in catalog.
  for (final legacy in legacyEpisodes) {
    final ref = resolveFollowEpisodeRef(catalog.workId, legacy.id);
    final token = ref.token;
    if (token.isEmpty || !seen.add(token)) continue;
    final identity = parseFollowEpisodeToken(token);
    final marks = marksByToken[token];
    bool? watched = legacy.watched;
    var positionMs = legacy.positionMs;
    var durationMs = legacy.durationMs;
    var lastPlayedAt = legacy.lastPlayedAt;
    if (marks != null && marks.isNotEmpty) {
      if (marks.any((m) => m.status == 'watched')) {
        watched = true;
      } else if (marks.any((m) => m.status == 'unwatched')) {
        watched = false;
        positionMs = 0;
      } else if (marks.any((m) => m.status == 'inProgress')) {
        watched = false;
        final rec = marks
            .where((m) => m.status == 'inProgress')
            .reduce((a, b) => a.updatedAtMs >= b.updatedAtMs ? a : b);
        positionMs = rec.positionMs;
        durationMs = rec.durationMs;
        if (rec.updatedAtMs > 0) {
          lastPlayedAt = DateTime.fromMillisecondsSinceEpoch(rec.updatedAtMs);
        }
      }
    }
    episodes.add((
      id: token,
      label: legacy.label,
      order: legacy.order ?? identity.order,
      regular: legacy.regular && identity.isRegular,
      trusted: legacy.trusted && identity.trusted,
      available: legacy.available,
      watched: watched,
      positionMs: positionMs,
      durationMs: durationMs,
      lastPlayedAt: lastPlayedAt,
      scheduledAt: legacy.scheduledAt,
      estimated: legacy.estimated,
    ));
  }

  return (
    id: catalog.workId,
    title: catalog.title,
    subtitle: catalog.subtitle,
    ended: catalog.ended,
    episodes: List<FollowEpisode>.unmodifiable(episodes),
  );
}

/// Three-state launch result (the core output B gives to A).
enum FollowLaunchKind { openable, needsChoice, unavailable }

/// Why a launch landed in its state.
enum FollowLaunchReason {
  ready,
  resume,
  nextUnwatched,
  needsEpisodeChoice,
  notFollowed,
  episodeNotFound,
  episodeUntrusted,
  episodeUnavailable,
  identityConflict,
  caughtUp,
  completed,
  detailUnavailable,
  scopeMismatch,
}

/// A precise launch plan produced by B and re-verified by the caller against
/// freshly fetched detail before opening the player.
class FollowLaunchPlan {
  const FollowLaunchPlan({
    required this.kind,
    required this.reason,
    required this.message,
    required this.scope,
    required this.workId,
    required this.title,
    required this.episodeToken,
    required this.episodeLabel,
    required this.startMs,
    required this.versionId,
    required this.matchedFlag,
    required this.matchedIndex,
    required this.matchedEpisodeName,
  });

  final FollowLaunchKind kind;
  final FollowLaunchReason reason;
  final String message;
  final String scope;
  final String workId;
  final String? title;
  final String? episodeToken;
  final String? episodeLabel;
  final int startMs;

  /// Trusted edit version, or null when the source gives no version.
  final String? versionId;
  final String? matchedFlag;
  final int? matchedIndex;
  final String? matchedEpisodeName;

  bool get openable => kind == FollowLaunchKind.openable;
  bool get needsChoice => kind == FollowLaunchKind.needsChoice;
  bool get unavailable => kind == FollowLaunchKind.unavailable;

  FollowLaunchPlan copyWith({
    FollowLaunchKind? kind,
    FollowLaunchReason? reason,
    String? message,
    String? episodeLabel,
    int? startMs,
    String? matchedFlag,
    int? matchedIndex,
    String? matchedEpisodeName,
  }) {
    return FollowLaunchPlan(
      kind: kind ?? this.kind,
      reason: reason ?? this.reason,
      message: message ?? this.message,
      scope: scope,
      workId: workId,
      title: title,
      episodeToken: episodeToken,
      episodeLabel: episodeLabel ?? this.episodeLabel,
      startMs: startMs ?? this.startMs,
      versionId: versionId,
      matchedFlag: matchedFlag ?? this.matchedFlag,
      matchedIndex: matchedIndex ?? this.matchedIndex,
      matchedEpisodeName: matchedEpisodeName ?? this.matchedEpisodeName,
    );
  }
}

int _trustedStartMs({
  required FollowEpisode? episode,
  required int requested,
  required bool watched,
}) {
  if (watched) return 0;
  final duration = episode?.durationMs ?? 0;
  final position = episode?.positionMs ?? 0;
  int value;
  if (requested > 0) {
    value = requested;
  } else if (duration > 0 && position > 0 && position < duration) {
    value = position;
  } else {
    value = 0;
  }
  if (value < 0) return 0;
  if (duration > 0 && value >= duration) return 0;
  return value;
}

FollowLaunchPlan _plan({
  required FollowLaunchKind kind,
  required FollowLaunchReason reason,
  required String message,
  required String scope,
  required String workId,
  String? title,
  String? episodeToken,
  String? episodeLabel,
  int startMs = 0,
  String? versionId,
  String? matchedFlag,
  int? matchedIndex,
  String? matchedEpisodeName,
}) {
  return FollowLaunchPlan(
    kind: kind,
    reason: reason,
    message: message,
    scope: scope,
    workId: workId,
    title: title,
    episodeToken: episodeToken,
    episodeLabel: episodeLabel,
    startMs: startMs,
    versionId: versionId,
    matchedFlag: matchedFlag,
    matchedIndex: matchedIndex,
    matchedEpisodeName: matchedEpisodeName,
  );
}

/// Plans a launch for the follow card / calendar / reminder click.
///
/// [episodeToken] null means "continue watching": the continue target comes
/// from [summarizeFollowWork] (resume / next unwatched / needs choice /
/// caught up / completed). A concrete token must resolve to a trusted,
/// conflict-free, available catalog episode.
FollowLaunchPlan planFollowLaunch({
  required String scope,
  required FollowCatalog catalog,
  required FollowWork work,
  required FollowBook book,
  String? episodeToken,
  int requestedStartMs = 0,
  required DateTime now,
}) {
  final title = work.title;
  String? token = episodeToken?.trim();
  var reason = FollowLaunchReason.ready;
  var startMs = requestedStartMs;
  if (token == null || token.isEmpty) {
    final summary = summarizeFollowWork(work: work, book: book);
    final target = summary.target;
    if (target.canOpen && target.episodeId != null) {
      token = normalizeFollowEpisodeId(work.id, target.episodeId!);
      reason = target.kind == FollowContinueKind.resume
          ? FollowLaunchReason.resume
          : FollowLaunchReason.nextUnwatched;
      startMs = target.startMs;
    } else if (target.needsChoice) {
      return _plan(
        kind: FollowLaunchKind.needsChoice,
        reason: FollowLaunchReason.needsEpisodeChoice,
        message: target.message.isEmpty ? '请选择要看的集数' : target.message,
        scope: scope,
        workId: work.id,
        title: title,
      );
    } else if (target.kind == FollowContinueKind.completed) {
      return _plan(
        kind: FollowLaunchKind.unavailable,
        reason: FollowLaunchReason.completed,
        message: target.message.isEmpty ? '已完结' : target.message,
        scope: scope,
        workId: work.id,
        title: title,
      );
    } else {
      return _plan(
        kind: FollowLaunchKind.unavailable,
        reason: FollowLaunchReason.caughtUp,
        message: target.message.isEmpty ? '已追平，等待更新' : target.message,
        scope: scope,
        workId: work.id,
        title: title,
      );
    }
  }
  token = normalizeFollowEpisodeId(work.id, token);
  final identity = parseFollowEpisodeToken(token);
  if (!identity.trusted) {
    return _plan(
      kind: FollowLaunchKind.unavailable,
      reason: FollowLaunchReason.episodeUntrusted,
      message: '这一集的身份无法确认，请进入详情手动选择',
      scope: scope,
      workId: work.id,
      title: title,
      episodeToken: token,
    );
  }
  final episode = catalog.episodeByToken(token);
  if (episode == null) {
    return _plan(
      kind: FollowLaunchKind.unavailable,
      reason: FollowLaunchReason.episodeNotFound,
      message: '当前目录中没有这一集',
      scope: scope,
      workId: work.id,
      title: title,
      episodeToken: token,
    );
  }
  if (episode.hasConflict) {
    return _plan(
      kind: FollowLaunchKind.needsChoice,
      reason: FollowLaunchReason.identityConflict,
      message: episode.conflict == 'version'
          ? '同一集存在不同剪辑版本，请进入详情选择'
          : '同一集存在不同季冲突，请进入详情选择',
      scope: scope,
      workId: work.id,
      title: title,
      episodeToken: token,
      episodeLabel: episode.label,
    );
  }
  if (!episode.available || episode.missingNow) {
    return _plan(
      kind: FollowLaunchKind.unavailable,
      reason: FollowLaunchReason.episodeUnavailable,
      message: '这一集当前暂不可用',
      scope: scope,
      workId: work.id,
      title: title,
      episodeToken: token,
      episodeLabel: episode.label,
    );
  }
  if (episode.lines.isEmpty) {
    return _plan(
      kind: FollowLaunchKind.unavailable,
      reason: FollowLaunchReason.episodeUnavailable,
      message: '这一集当前没有可用线路',
      scope: scope,
      workId: work.id,
      title: title,
      episodeToken: token,
      episodeLabel: episode.label,
    );
  }
  FollowEpisode? workEpisode;
  for (final item in work.episodes) {
    if (normalizeFollowEpisodeId(work.id, item.id) == token) {
      workEpisode = item;
      break;
    }
  }
  final watched = workEpisode?.watched == true;
  final trustedStart = _trustedStartMs(
    episode: workEpisode,
    requested: startMs,
    watched: watched,
  );
  final presence = episode.lines.first;
  final version = episode.versionTags.length == 1
      ? episode.versionTags.first
      : null;
  return _plan(
    kind: FollowLaunchKind.openable,
    reason: trustedStart > 0 ? FollowLaunchReason.resume : reason,
    message: trustedStart > 0 ? '继续播放' : '开始播放',
    scope: scope,
    workId: work.id,
    title: title,
    episodeToken: token,
    episodeLabel: episode.label,
    startMs: trustedStart,
    versionId: version,
    matchedFlag: presence.flag,
    matchedIndex: presence.index,
    matchedEpisodeName: presence.label,
  );
}

/// Re-verifies a plan against freshly fetched detail (built into [freshCatalog]).
///
/// The matched line and index always come from the fresh catalog, so a source
/// that reversed line order or moved episodes can never send the player to a
/// stale index. The caller still checks `index < freshDetail.episodeList(flag).length`.
FollowLaunchPlan verifyFollowLaunchPlan({
  required FollowLaunchPlan plan,
  required FollowCatalog freshCatalog,
  required String activeScope,
}) {
  if (plan.scope != activeScope) {
    return plan.copyWith(
      kind: FollowLaunchKind.unavailable,
      reason: FollowLaunchReason.scopeMismatch,
      message: '已切换档案，已取消本次打开',
    );
  }
  if (plan.kind != FollowLaunchKind.openable) return plan;
  if (!freshCatalog.refreshed || freshCatalog.stale) {
    return plan.copyWith(
      kind: FollowLaunchKind.unavailable,
      reason: FollowLaunchReason.detailUnavailable,
      message: '当前详情暂不可用，请稍后重试',
    );
  }
  final token = plan.episodeToken;
  if (token == null || token.isEmpty) {
    return plan.copyWith(
      kind: FollowLaunchKind.unavailable,
      reason: FollowLaunchReason.episodeNotFound,
      message: '没有可打开的目标集',
    );
  }
  final episode = freshCatalog.episodeByToken(token);
  if (episode == null) {
    return plan.copyWith(
      kind: FollowLaunchKind.unavailable,
      reason: FollowLaunchReason.episodeUnavailable,
      message: '当前详情中没有这一集',
    );
  }
  if (!episode.trusted) {
    return plan.copyWith(
      kind: FollowLaunchKind.unavailable,
      reason: FollowLaunchReason.episodeUntrusted,
      message: '这一集的身份无法确认，请进入详情手动选择',
    );
  }
  if (episode.hasConflict) {
    return plan.copyWith(
      kind: FollowLaunchKind.needsChoice,
      reason: FollowLaunchReason.identityConflict,
      message: '同一集存在不同版本或季冲突，请进入详情选择',
    );
  }
  if (!episode.available || episode.missingNow || episode.lines.isEmpty) {
    return plan.copyWith(
      kind: FollowLaunchKind.unavailable,
      reason: FollowLaunchReason.episodeUnavailable,
      message: '这一集当前暂不可用',
    );
  }
  FollowCatalogPresence presence = episode.lines.first;
  final preferredFlag = plan.matchedFlag;
  if (preferredFlag != null) {
    for (final item in episode.lines) {
      if (item.flag == preferredFlag) {
        presence = item;
        break;
      }
    }
  }
  final version = episode.versionTags.length == 1
      ? episode.versionTags.first
      : null;
  return FollowLaunchPlan(
    kind: FollowLaunchKind.openable,
    reason: plan.startMs > 0 ? FollowLaunchReason.resume : plan.reason,
    message: plan.startMs > 0 ? '继续播放' : '开始播放',
    scope: plan.scope,
    workId: plan.workId,
    title: plan.title,
    episodeToken: plan.episodeToken,
    episodeLabel: episode.label,
    startMs: plan.startMs,
    versionId: version,
    matchedFlag: presence.flag,
    matchedIndex: presence.index,
    matchedEpisodeName: presence.label,
  );
}

/// Auto-mark decision for finishing an episode.
///
/// Auto-mark only happens when the book preference is enabled; manual marks
/// are always allowed and are never blocked by this preference.
class FollowAutoMarkDecision {
  const FollowAutoMarkDecision(this.shouldMark, this.reason);
  final bool shouldMark;
  final String reason;
}

FollowAutoMarkDecision decideFollowAutoMarkOnFinished({
  required FollowBook book,
  required bool playbackCompleted,
  required bool trustedEpisode,
  required bool alreadyWatched,
  required String workId,
  required String episodeToken,
  String? scope,
  String? activeScope,
}) {
  if (!book.autoMarkWatched) {
    return const FollowAutoMarkDecision(false, 'autoMarkDisabled');
  }
  if (!playbackCompleted) {
    return const FollowAutoMarkDecision(false, 'notCompleted');
  }
  if (!trustedEpisode) {
    return const FollowAutoMarkDecision(false, 'untrustedEpisode');
  }
  if (alreadyWatched) {
    return const FollowAutoMarkDecision(false, 'alreadyWatched');
  }
  if (scope != null && activeScope != null && scope != activeScope) {
    return const FollowAutoMarkDecision(false, 'scopeChanged');
  }
  final token = normalizeFollowEpisodeId(workId, episodeToken);
  if (token.isEmpty) {
    return const FollowAutoMarkDecision(false, 'emptyEpisode');
  }
  return const FollowAutoMarkDecision(true, 'autoMarkEnabled');
}

/// Undo semantics for a manual/auto mark: pass the previous watched value
/// (true / false / null) back through `onMark`.
class FollowMarkUndoEntry {
  const FollowMarkUndoEntry({
    required this.workId,
    required this.changes,
    required this.label,
  });

  final String workId;
  final Map<String, bool?> changes;
  final String label;
}

/// Reads the auto-mark preference from the book (shared with the player).
bool followAutoMarkEnabled(FollowBook book) => book.autoMarkWatched;
