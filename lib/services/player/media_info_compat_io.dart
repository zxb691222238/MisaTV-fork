class CompatMediaStream {
  const CompatMediaStream({
    required this.index,
    required this.codec,
    required this.channels,
    required this.width,
    required this.height,
    required this.frameRate,
    required this.metadata,
  });

  final int index;
  final String codec;
  final int channels;
  final int width;
  final int height;
  final double frameRate;
  final Map<String, String> metadata;
}

class CompatMediaInfo {
  const CompatMediaInfo({
    required this.bitRate,
    required this.format,
    required this.video,
    required this.audio,
    required this.subtitle,
  });

  final int bitRate;
  final String format;
  final List<CompatMediaStream> video;
  final List<CompatMediaStream> audio;
  final List<CompatMediaStream> subtitle;
}

/// 读取 fvp MediaInfo（其类型未由 fvp 包公开导出，使用动态字段访问）。
CompatMediaInfo? compatMediaInfo(Object? raw) {
  if (raw == null) return null;
  try {
    final dynamic info = raw;
    final video = <CompatMediaStream>[];
    final rawVideo = info.video;
    if (rawVideo is List) {
      for (final dynamic item in rawVideo) {
        final dynamic codec = item.codec;
        video.add(
          CompatMediaStream(
            index: (item.index as num?)?.toInt() ?? video.length,
            codec: (codec.codec ?? '').toString(),
            channels: 0,
            width: (codec.width as num?)?.toInt() ?? 0,
            height: (codec.height as num?)?.toInt() ?? 0,
            frameRate: (codec.frameRate as num?)?.toDouble() ?? 0,
            metadata: _mapOf(item.metadata),
          ),
        );
      }
    }
    final audio = <CompatMediaStream>[];
    final rawAudio = info.audio;
    if (rawAudio is List) {
      for (final dynamic item in rawAudio) {
        final dynamic codec = item.codec;
        audio.add(
          CompatMediaStream(
            index: (item.index as num?)?.toInt() ?? audio.length,
            codec: (codec.codec ?? '').toString(),
            channels: (codec.channels as num?)?.toInt() ?? 0,
            width: 0,
            height: 0,
            frameRate: (codec.frameRate as num?)?.toDouble() ?? 0,
            metadata: _mapOf(item.metadata),
          ),
        );
      }
    }
    final subtitle = <CompatMediaStream>[];
    final rawSubtitle = info.subtitle;
    if (rawSubtitle is List) {
      for (final dynamic item in rawSubtitle) {
        final dynamic codec = item.codec;
        subtitle.add(
          CompatMediaStream(
            index: (item.index as num?)?.toInt() ?? subtitle.length,
            codec: (codec.codec ?? '').toString(),
            channels: 0,
            width: (codec.width as num?)?.toInt() ?? 0,
            height: (codec.height as num?)?.toInt() ?? 0,
            frameRate: 0,
            metadata: _mapOf(item.metadata),
          ),
        );
      }
    }
    return CompatMediaInfo(
      bitRate: (info.bitRate as num?)?.toInt() ?? 0,
      format: (info.format ?? '').toString(),
      video: video,
      audio: audio,
      subtitle: subtitle,
    );
  } catch (_) {
    return null;
  }
}

Map<String, String> _mapOf(Object? raw) {
  if (raw is! Map) return const {};
  return {
    for (final entry in raw.entries)
      entry.key.toString(): entry.value.toString(),
  };
}
