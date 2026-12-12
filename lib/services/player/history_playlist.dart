import '../../models/vod.dart';
import 'auto_line_switch.dart';

/// Locate the episode already playing in the refreshed source detail.
({String flag, int index})? locateHistoryEpisode(
  VodDetail detail, {
  required String flag,
  required String name,
  required String rawUrl,
  required int? historyIndex,
}) {
  final original = detail.episodes[flag];
  final url = rawUrl.trim();
  if (original == null || original.isEmpty) {
    if (url.isEmpty) return null;
    ({String flag, int index})? match;
    for (final line in detail.flags) {
      final episodes = detail.episodes[line] ?? const <Episode>[];
      for (var i = 0; i < episodes.length; i++) {
        if (episodes[i].url.trim() != url) continue;
        if (match != null) return null;
        match = (flag: line, index: i);
      }
    }
    return match;
  }

  if (url.isNotEmpty) {
    final matches = _matchingIndices(original, (e) => e.url.trim() == url);
    if (matches.length == 1) return (flag: flag, index: matches.single);
  }
  final signature = episodeSignature(name);
  if (signature.isNotEmpty) {
    final matches = _matchingIndices(
      original,
      (e) => episodeSignature(e.name) == signature,
    );
    if (matches.length == 1) return (flag: flag, index: matches.single);
    if (matches.isNotEmpty) return null;
  }
  if (!_allowsHistoryIndexFallback(signature)) return null;
  if (historyIndex != null &&
      historyIndex >= 0 &&
      historyIndex < original.length) {
    return (flag: flag, index: historyIndex);
  }
  return null;
}

bool _allowsHistoryIndexFallback(String signature) =>
    signature.isEmpty || signature == '正片';

List<int> _matchingIndices(
  List<Episode> episodes,
  bool Function(Episode) matches,
) => [
  for (var i = 0; i < episodes.length; i++)
    if (matches(episodes[i])) i,
];
