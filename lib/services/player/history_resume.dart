// 历史续播的显式同集判断：与同站换线/跨源续播共用匹配器，不再按旧签名
// 或数组下标回退猜集。错误季、缺集、歧义或旧线路失效均不自动开播。
import '../../models/vod.dart';
import '../matching/episode_continuation.dart';
import '../matching/episode_normalizer.dart';

enum HistoryResumeKind { unique, movie, conflict, missing, ambiguous, offline }

class HistoryResumeDecision {
  const HistoryResumeDecision({
    required this.kind,
    required this.playable,
    required this.flag,
    required this.index,
    required this.message,
  });

  final HistoryResumeKind kind;
  final bool playable;
  final String flag;
  final int index;
  final String message;

  static HistoryResumeDecision refuse(HistoryResumeKind kind, String message) =>
      HistoryResumeDecision(
        kind: kind,
        playable: false,
        flag: '',
        index: -1,
        message: message,
      );
}

HistoryResumeDecision resolveHistoryResume({
  required VodDetail freshDetail,
  required String oldFlag,
  required String episodeName,
  required String rawUrl,
  int? historyIndex,
  String? profileId,
  String? siteKey,
}) {
  final trimmedUrl = rawUrl.trim();
  final flags = freshDetail.flags.where((f) {
    return freshDetail.episodeList(f).isNotEmpty;
  }).toList();
  if (flags.isEmpty) {
    return HistoryResumeDecision.refuse(
      HistoryResumeKind.missing,
      '刷新后的详情没有可播放选集，未自动续播',
    );
  }

  // 普通电影 / 单集安全路径：整部详情只有一集，或历史集名本身不带集号
  // 且条目为电影。
  int totalEpisodes = 0;
  for (final flag in flags) {
    totalEpisodes += freshDetail.episodeList(flag).length;
  }
  final info = normalizeEpisodeInfo(episodeName);
  final oldIsExplicitSeries =
      info.episode != null || info.isSpecial || info.dateOrdinal != null;
  final typeIsMovie =
      freshDetail.type.toLowerCase().contains('电影') ||
      freshDetail.type.toLowerCase().contains('movie') ||
      freshDetail.type.toLowerCase().contains('片');
  if (!oldIsExplicitSeries && typeIsMovie && totalEpisodes >= 1) {
    final oldEpisodes = freshDetail.episodes[oldFlag];
    if (oldEpisodes != null && oldEpisodes.length == 1) {
      return HistoryResumeDecision(
        kind: HistoryResumeKind.movie,
        playable: true,
        flag: oldFlag,
        index: 0,
        message: '',
      );
    }
    if (flags.length == 1 && freshDetail.episodeList(flags.first).length == 1) {
      return HistoryResumeDecision(
        kind: HistoryResumeKind.movie,
        playable: true,
        flag: flags.first,
        index: 0,
        message: '',
      );
    }
  }
  if (!oldIsExplicitSeries && trimmedUrl.isNotEmpty) {
    final hits = <({String flag, int index})>[];
    for (final flag in flags) {
      final list = freshDetail.episodeList(flag);
      for (var i = 0; i < list.length; i++) {
        if (list[i].url.trim() == trimmedUrl) {
          hits.add((flag: flag, index: i));
        }
      }
    }
    if (hits.length == 1) {
      return HistoryResumeDecision(
        kind: HistoryResumeKind.unique,
        playable: true,
        flag: hits.single.flag,
        index: hits.single.index,
        message: '',
      );
    }
  }
  if (totalEpisodes == 1 && !oldIsExplicitSeries) {
    final flag = flags.first;
    return HistoryResumeDecision(
      kind: HistoryResumeKind.movie,
      playable: true,
      flag: flag,
      index: 0,
      message: '',
    );
  }

  final synthetic = VodDetail(
    id: freshDetail.id,
    detailRequestId: freshDetail.detailRequestId,
    name: freshDetail.name,
    pic: freshDetail.pic,
    type: freshDetail.type,
    year: freshDetail.year,
    area: freshDetail.area,
    remarks: freshDetail.remarks,
    sourceKey: freshDetail.sourceKey,
    flags: [oldFlag],
    episodes: {
      oldFlag: [Episode(name: episodeName, url: trimmedUrl)],
    },
  );
  final auto = <({String flag, int index})>[];
  final confirmations = <({String flag, int index})>[];
  final messages = <String>[];
  for (final flag in flags) {
    final episodes = freshDetail.episodeList(flag);
    final r = resolveSameSiteContinuation(
      detail: synthetic,
      sourceFlag: oldFlag,
      sourceIndex: 0,
      targetFlag: flag,
      targetEpisodes: episodes,
      positionMs: 0,
      profileId: (profileId == null || profileId.trim().isEmpty)
          ? 'local-workspace'
          : profileId,
      siteKey: siteKey ?? freshDetail.sourceKey,
      sourceEpisodeName: episodeName,
    );
    if (r.status == ContinuationStatus.autoPlay && r.chosen != null) {
      final chosen = r.chosen!;
      if (chosen.episodeIndex >= 0 && chosen.episodeIndex < episodes.length) {
        auto.add((flag: flag, index: chosen.episodeIndex));
      }
    } else if (r.status == ContinuationStatus.needsConfirmation) {
      for (final opt in r.options) {
        confirmations.add((flag: opt.flag, index: opt.episodeIndex));
      }
      if (r.message.isNotEmpty) messages.add(r.message);
    } else if (r.message.isNotEmpty) {
      messages.add(r.message);
    }
  }
  if (auto.isNotEmpty) {
    final preferred = auto.where((e) => e.flag == oldFlag);
    final pick = preferred.isNotEmpty ? preferred.first : auto.first;
    return HistoryResumeDecision(
      kind: HistoryResumeKind.unique,
      playable: true,
      flag: pick.flag,
      index: pick.index,
      message: '',
    );
  }
  if (confirmations.isNotEmpty) {
    final sameEpisode = confirmations.any((c) {
      final list = freshDetail.episodeList(c.flag);
      if (c.index < 0 || c.index >= list.length) return false;
      final target = normalizeEpisodeInfo(list[c.index].name);
      if (oldIsExplicitSeries) {
        return target.episode == info.episode &&
            target.season == info.season &&
            target.dateOrdinal == info.dateOrdinal;
      }
      return false;
    });
    final hasDifferentSeason =
        oldIsExplicitSeries &&
        confirmations.any((c) {
          final list = freshDetail.episodeList(c.flag);
          if (c.index < 0 || c.index >= list.length) return false;
          final target = normalizeEpisodeInfo(list[c.index].name);
          return target.season != null &&
              info.season != null &&
              target.season != info.season;
        });
    if (hasDifferentSeason || !sameEpisode) {
      return HistoryResumeDecision.refuse(
        HistoryResumeKind.conflict,
        '历史集数与当前线路存在季/版本冲突，未自动续播，请从详情页手动选择',
      );
    }
    return HistoryResumeDecision.refuse(
      HistoryResumeKind.ambiguous,
      '历史集在当前线路存在多个无法区分的候选，未自动续播，请手动确认',
    );
  }
  final onlyDifferentSeason =
      oldIsExplicitSeries &&
      flags.every((flag) {
        final list = freshDetail.episodeList(flag);
        return list.every((e) {
          final parsed = normalizeEpisodeInfo(e.name);
          return parsed.episode != info.episode ||
              (parsed.season != null &&
                  info.season != null &&
                  parsed.season != info.season);
        });
      });
  if (onlyDifferentSeason) {
    return HistoryResumeDecision.refuse(
      HistoryResumeKind.missing,
      '当前线路缺少历史记录的同一季/同一集，未自动续播',
    );
  }
  return HistoryResumeDecision.refuse(
    HistoryResumeKind.offline,
    messages.isNotEmpty
        ? '无法确认历史集身份（${messages.first}），未自动续播'
        : '旧线路已失效且无法唯一确认同一集，未自动续播',
  );
}
