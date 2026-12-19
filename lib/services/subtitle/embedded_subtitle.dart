import '../player/track_language.dart';

/// MDK 的 setActiveTracks 接收该媒体类型内从零开始的序号，
/// 不能使用混合了音视频流的封装索引。
class EmbeddedSubtitle {
  EmbeddedSubtitle(this.index, Map<String, String> metadata, this.codec) {
    final tags = {
      for (final e in metadata.entries)
        if (e.value.trim().isNotEmpty) e.key.toLowerCase(): e.value.trim(),
    };
    language = (tags['language'] ?? tags['lang'] ?? '').toLowerCase();
    // MP4 的字幕名可能仅放在 name，handler_name 常是通用的 SubtitleHandler。
    title = [tags['title'], tags['name'], tags['handler_name']]
        .whereType<String>()
        .firstWhere(
          (name) => name.toLowerCase() != 'subtitlehandler',
          orElse: () => '',
        );
    isDefault = ['default', 'disposition_default'].any(
      (key) => const {'1', 'true', 'yes'}.contains(tags[key]?.toLowerCase()),
    );
  }

  final int index;
  final String codec;
  late final String language;
  late final String title;
  late final bool isDefault;

  String get label {
    if (title.isNotEmpty) return title;
    if (_rank == 0) return '简体中文';
    if (_rank == 1) return '繁体中文';
    final lang = trackLanguageLabel(language);
    return lang.isEmpty ? '字幕 ${index + 1}' : lang;
  }

  String displayName(List<EmbeddedSubtitle> tracks) {
    final name = label;
    final previous = tracks.take(index).where((t) => t.label == name).length;
    return previous == 0 ? name : '$name (${previous + 1})';
  }

  static final _simple = RegExp(
    r'简体|簡體|简中|簡中|中简|中簡|\b(chs|hans|simplified|zh-cn|zh-sg)\b',
  );
  static final _traditional = RegExp(
    r'繁体|繁體|繁中|中繁|\b(cht|hant|traditional|zh-tw|zh-hk|zh-mo)\b',
  );
  static final _chinese = RegExp(
    r'中文|汉语|漢語|国语|國語|\b(zh|zho|chi|cmn|chinese|mandarin)\b',
  );

  int get _rank {
    final tags = '$language $title'.toLowerCase().replaceAll('_', '-');
    if (_simple.hasMatch(tags)) return 0;
    if (_traditional.hasMatch(tags)) return 1;
    if (_chinese.hasMatch(tags)) return 2;
    return 3;
  }

  bool _matches(String lang, String name) => language == lang && title == name;

  // 同语种、同名字幕也可能有多条。跨集按同名序号定位，避免沿用绝对索引。
  Map<String, String> choice(List<EmbeddedSubtitle> tracks) => {
    'mode': 'embedded',
    'language': language,
    'title': title,
    'ordinal': tracks
        .take(index)
        .where((t) => t._matches(language, title))
        .length
        .toString(),
  };

  static EmbeddedSubtitle? select(
    List<EmbeddedSubtitle> tracks, [
    Map<String, String>? choice,
  ]) {
    if (choice?['mode'] == 'off' || tracks.isEmpty) return null;
    if (choice?['mode'] == 'embedded') {
      final lang = choice!['language'] ?? '';
      final title = choice['title'] ?? '';
      final ordinal = int.tryParse(choice['ordinal'] ?? '') ?? 0;
      final matches = tracks.where((t) => t._matches(lang, title)).toList();
      if (ordinal >= 0 && ordinal < matches.length) return matches[ordinal];
    }
    // 同级优先默认标记，否则保留封装顺序。部分内核未提供默认标记。
    return tracks.reduce((a, b) {
      final diff = a._rank - b._rank;
      return diff > 0 || (diff == 0 && b.isDefault && !a.isDefault) ? b : a;
    });
  }
}
