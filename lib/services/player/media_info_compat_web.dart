// Web 预览版 fvp dummy MediaInfo 不含轨道/码率字段；播放器显示退化为未知。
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

CompatMediaInfo? compatMediaInfo(Object? raw) => null;
