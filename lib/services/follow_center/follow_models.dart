/// Public data shapes for the MISA 04B follow center.
///
/// The two record typedefs below are the frozen host boundary (interface v1).
/// The host (A) builds immutable snapshots from favorites, trusted episode
/// identity (02B), watch states, history progress and schedules; this module
/// never reads AppState or any storage directly.
library;

/// One episode of a followed work.
///
/// * [id] is a stable, link-free identifier from 02B. The same trusted episode
///   has the same id across lines; different seasons / edits must use
///   different ids or different [FollowWork.id]s.
/// * [order] is the trusted ordering supplied by the host. `null` means the
///   order is unknown and must never be replaced by list position.
/// * [regular] is false for specials / trailers / extras.
/// * [trusted] is false when 02B could not confirm the episode identity.
/// * [available] tells whether the episode can be played right now.
/// * [watched] is `true` (watched), `false` (explicitly unwatched) or `null`
///   (unknown).
/// * [positionMs] / [durationMs] are the trusted playback progress.
/// * [lastPlayedAt] is the trusted last-play timestamp used to pick between
///   several unfinished episodes.
/// * [scheduledAt] is a local date-time and is only used when it can be
///   verified; `null` means no schedule data. [estimated] marks estimated
///   dates as opposed to confirmed dates.
typedef FollowEpisode = ({
  String id,
  String label,
  int? order,
  bool regular,
  bool trusted,
  bool available,
  bool? watched,
  int positionMs,
  int durationMs,
  DateTime? lastPlayedAt,
  DateTime? scheduledAt,
  bool estimated,
});

/// One followed work (a favorite) with its episode snapshot.
typedef FollowWork = ({
  String id,
  String title,
  String? subtitle,
  bool? ended,
  List<FollowEpisode> episodes,
});

/// Returns a copy of [episode] with only the watched state replaced.
///
/// Passing `null` for [watched] restores the "unknown" state; this is why a
/// plain optional parameter cannot be used for the override helper.
FollowEpisode followEpisodeWithWatched(FollowEpisode episode, bool? watched) {
  return (
    id: episode.id,
    label: episode.label,
    order: episode.order,
    regular: episode.regular,
    trusted: episode.trusted,
    available: episode.available,
    watched: watched,
    positionMs: episode.positionMs,
    durationMs: episode.durationMs,
    lastPlayedAt: episode.lastPlayedAt,
    scheduledAt: episode.scheduledAt,
    estimated: episode.estimated,
  );
}

/// Returns a copy of [work] with episode watched states overridden.
///
/// [overrides] maps episode id to the target watched value; a key that is
/// present with a `null` value restores "unknown" and takes precedence over
/// the snapshot value.
FollowWork followWorkWithWatchedOverrides(
  FollowWork work,
  Map<String, bool?> overrides,
) {
  if (overrides.isEmpty) return work;
  final episodes = <FollowEpisode>[
    for (final episode in work.episodes)
      if (overrides.containsKey(episode.id))
        followEpisodeWithWatched(episode, overrides[episode.id])
      else
        episode,
  ];
  return (
    id: work.id,
    title: work.title,
    subtitle: work.subtitle,
    ended: work.ended,
    episodes: episodes,
  );
}

/// A defensive copy of a work snapshot with an unmodifiable episode list.
FollowWork freezeFollowWork(FollowWork work) {
  return (
    id: work.id,
    title: work.title,
    subtitle: work.subtitle,
    ended: work.ended,
    episodes: List<FollowEpisode>.unmodifiable(work.episodes),
  );
}
