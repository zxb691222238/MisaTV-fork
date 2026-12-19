/// Pure WebVTT preview-index parsing and image-path safety rules.
///
/// Internal to the timeline preview module; not exported from the barrel.
/// Only the same-directory, relative image entries are recognised; ordinary
/// subtitle cues are ignored and never rewritten.
library;

import 'timeline_preview_contract.dart';

/// One accepted image cue. `index` is the zero-based index among accepted
/// image cues (after filtering), in file order.
class VttImageCue {
  const VttImageCue({
    required this.index,
    required this.start,
    required this.end,
    required this.imagePath,
    this.x,
    this.y,
    this.width,
    this.height,
  });

  final int index;
  final Duration start;
  final Duration end;

  /// Sanitised single-segment relative file name inside the video directory.
  final String imagePath;

  /// Optional `#xywh` crop; all four are null for a full frame image.
  final int? x;
  final int? y;
  final int? width;
  final int? height;

  bool get hasCrop => width != null;

  bool covers(Duration target) => target >= start && target < end;

  String get identity =>
      'vtt:$index:${start.inMicroseconds}-${end.inMicroseconds}';
}

/// \`movie.mp4\` -> \`movie.vtt\`: the index file name next to a video. Returns an
/// empty string when the path has no usable file stem.
String vttFileNameForVideo(String videoPath) {
  final int slash = videoPath.lastIndexOf('/');
  final int backslash = videoPath.lastIndexOf('\\');
  final int separator = slash > backslash ? slash : backslash;
  final String fileName = videoPath.substring(separator + 1);
  if (fileName.isEmpty) return '';
  final int dot = fileName.lastIndexOf('.');
  final String stem = dot > 0 ? fileName.substring(0, dot) : fileName;
  if (stem.isEmpty || stem == '.' || stem == '..') return '';
  return '$stem.vtt';
}

/// Result of parsing a WebVTT preview index. Never empty: an index with no
/// accepted image cue is reported as `null` by [parseVttIndex].
class VttIndex {
  VttIndex(List<VttImageCue> cues)
    : cues = List<VttImageCue>.unmodifiable(cues);

  final List<VttImageCue> cues;
}

/// Parses a relative WebVTT image payload path.
///
/// Accepts only a direct sibling file name with extension jpg/jpeg/png/webp
/// (case-insensitive). Returns the normalised single-segment file name, or
/// `null` for absolute paths, drive letters, URL schemes, `..` segments,
/// nested paths, NUL bytes or non-image extensions.
String? sanitizeVttImagePath(String raw) {
  final String trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  for (final int unit in trimmed.codeUnits) {
    if (unit == 0) return null;
  }
  if (trimmed.startsWith('/') || trimmed.startsWith('\\')) return null;
  // A colon before the first path separator is a URL scheme or drive letter.
  final int colon = trimmed.indexOf(':');
  if (colon >= 0) {
    final int slash = _firstSeparatorIndex(trimmed);
    if (slash < 0 || colon < slash) return null;
  }
  final String normalized = trimmed.replaceAll('\\', '/');
  final List<String> kept = <String>[];
  for (final String segment in normalized.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') return null;
    kept.add(segment);
  }
  if (kept.length != 1) return null;
  final String name = kept.single;
  if (name == '.' || name == '..') return null;
  final int dot = name.lastIndexOf('.');
  if (dot <= 0) return null;
  final String ext = name.substring(dot + 1).toLowerCase();
  if (ext != 'jpg' && ext != 'jpeg' && ext != 'png' && ext != 'webp') {
    return null;
  }
  return name;
}

int _firstSeparatorIndex(String value) {
  final int slash = value.indexOf('/');
  final int backslash = value.indexOf('\\');
  if (slash < 0) return backslash;
  if (backslash < 0) return slash;
  return slash < backslash ? slash : backslash;
}

/// True when [name] is one of the accepted image file extensions.
bool isVttImageFileName(String name) {
  final int dot = name.lastIndexOf('.');
  if (dot <= 0) return false;
  final String ext = name.substring(dot + 1).toLowerCase();
  return ext == 'jpg' || ext == 'jpeg' || ext == 'png' || ext == 'webp';
}

/// Resolves [relativePath] under [directoryRealPath] and verifies the resolved
/// real file still sits directly inside that directory.
///
/// The callbacks are injected so the containment rule (including symlink
/// escape handling) can be unit tested without filesystem links:
/// * [resolveRealPath] returns the real path of an existing file, or null.
/// * [parentRealPath] returns the real path of the parent of a real file path,
///   or null.
/// * [samePath] compares two real directory paths (case-insensitive on Windows).
/// * [joinPath] joins a real directory and a relative single-segment name.
String? resolveContainedVttImage({
  required String directoryRealPath,
  required String relativePath,
  required String? Function(String path) resolveRealPath,
  required String? Function(String realPath) parentRealPath,
  required bool Function(String a, String b) samePath,
  required String Function(String directory, String child) joinPath,
}) {
  if (directoryRealPath.isEmpty || relativePath.isEmpty) return null;
  if (relativePath.contains('/') || relativePath.contains('\\')) return null;
  if (relativePath == '.' || relativePath == '..') return null;
  final String joined = joinPath(directoryRealPath, relativePath);
  final String? real = resolveRealPath(joined);
  if (real == null || real.isEmpty) return null;
  final String? parent = parentRealPath(real);
  if (parent == null || parent.isEmpty) return null;
  if (!samePath(parent, directoryRealPath)) return null;
  return real;
}

/// Parses a strict WebVTT timestamp: `HH:MM:SS.mmm` or `MM:SS.mmm`.
///
/// Minutes and seconds are two digits and at most 59; the fractional part is
/// exactly three digits. Returns `null` for anything else.
Duration? parseVttTimestamp(String raw) {
  // Strict: the timestamp token itself must not carry surrounding whitespace.
  // (The timing-line parser already trims around the arrow and settings.)
  if (raw.isEmpty || raw.trim() != raw) return null;
  final String text = raw;
  final int dot = text.lastIndexOf('.');
  if (dot < 0) return null;
  final String fraction = text.substring(dot + 1);
  final int? millis = _parseDigits(fraction, 3, 3);
  if (millis == null) return null;
  final String whole = text.substring(0, dot);
  final List<String> parts = whole.split(':');
  int? hours;
  int? minutes;
  int? seconds;
  if (parts.length == 3) {
    hours = _parseDigits(parts[0], 2, 6);
    minutes = _parseDigits(parts[1], 2, 2);
    seconds = _parseDigits(parts[2], 2, 2);
    if (hours == null) return null;
  } else if (parts.length == 2) {
    hours = 0;
    minutes = _parseDigits(parts[0], 2, 2);
    seconds = _parseDigits(parts[1], 2, 2);
  } else {
    return null;
  }
  if (minutes == null || seconds == null) return null;
  if (minutes > 59 || seconds > 59) return null;
  return Duration(
    hours: hours,
    minutes: minutes,
    seconds: seconds,
    milliseconds: millis,
  );
}

int? _parseDigits(String text, int minLength, int maxLength) {
  if (text.length < minLength || text.length > maxLength) return null;
  for (final int unit in text.codeUnits) {
    if (unit < 0x30 || unit > 0x39) return null;
  }
  return int.tryParse(text);
}

class _Payload {
  const _Payload(this.name, this.x, this.y, this.width, this.height);

  final String name;
  final int? x;
  final int? y;
  final int? width;
  final int? height;
}

_Payload? _parseImagePayload(String payload) {
  final String text = payload.trim();
  if (text.isEmpty) return null;
  final int hash = text.indexOf('#');
  final String pathPart = hash < 0 ? text : text.substring(0, hash);
  final String? name = sanitizeVttImagePath(pathPart);
  if (name == null) return null;
  if (hash < 0) return _Payload(name, null, null, null, null);
  final String fragment = text.substring(hash + 1).trim();
  if (!fragment.startsWith('xywh=')) return null;
  final List<String> parts = fragment.substring(5).split(',');
  if (parts.length != 4) return null;
  final List<int> values = <int>[];
  for (final String part in parts) {
    final int? value = int.tryParse(part.trim());
    if (value == null) return null;
    values.add(value);
  }
  if (values[2] <= 0 || values[3] <= 0) return null;
  return _Payload(name, values[0], values[1], values[2], values[3]);
}

bool _isNonCueBlock(String firstLine) {
  final String trimmed = firstLine.trim();
  for (final String keyword in const <String>['NOTE', 'STYLE', 'REGION']) {
    if (trimmed == keyword ||
        trimmed.startsWith('$keyword ') ||
        trimmed.startsWith('$keyword\t')) {
      return true;
    }
  }
  return false;
}

/// Parses a `start --> end [settings]` timing line. Returns null when invalid
/// or when `end <= start`.
(Duration, Duration)? parseVttTimingLine(String line) {
  final int arrow = line.indexOf('-->');
  if (arrow < 0) return null;
  if (line.indexOf('-->', arrow + 3) >= 0) return null;
  final String left = line.substring(0, arrow).trim();
  final String right = line.substring(arrow + 3).trim();
  if (left.isEmpty || right.isEmpty) return null;
  final int split = _firstWhitespaceIndex(right);
  final String endText = split < 0 ? right : right.substring(0, split);
  final String settings = split < 0 ? '' : right.substring(split + 1).trim();
  if (!_validCueSettings(settings)) return null;
  final Duration? start = parseVttTimestamp(left);
  final Duration? end = parseVttTimestamp(endText);
  if (start == null || end == null) return null;
  if (end <= start) return null;
  return (start, end);
}

int _firstWhitespaceIndex(String value) {
  for (int i = 0; i < value.length; i++) {
    final int unit = value.codeUnitAt(i);
    if (unit == 0x20 || unit == 0x09) return i;
  }
  return -1;
}

bool _validCueSettings(String settings) {
  if (settings.isEmpty) return true;
  int i = 0;
  while (i < settings.length) {
    while (i < settings.length && _isSpace(settings.codeUnitAt(i))) {
      i++;
    }
    if (i >= settings.length) break;
    final int start = i;
    while (i < settings.length && !_isSpace(settings.codeUnitAt(i))) {
      i++;
    }
    final String token = settings.substring(start, i);
    final int colon = token.indexOf(':');
    if (colon <= 0 || colon >= token.length - 1) return false;
  }
  return true;
}

bool _isSpace(int unit) => unit == 0x20 || unit == 0x09;

/// Parses a WebVTT preview index.
///
/// Returns `null` when the file has no valid `WEBVTT` header or contains no
/// accepted image cue. Ordinary subtitle cues, malformed timestamps, invalid
/// payloads and unsafe image paths are ignored. At most [maxCues] accepted
/// image cues are indexed, in file order.
VttIndex? parseVttIndex(
  String source, {
  int maxCues = TimelineBudget.maxIndexCues,
}) {
  if (maxCues <= 0) return null;
  String text = source;
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final List<String> lines = text.split('\n');
  if (lines.isEmpty) return null;
  final String header = lines[0];
  if (!(header == 'WEBVTT' ||
      header.startsWith('WEBVTT ') ||
      header.startsWith('WEBVTT\t'))) {
    return null;
  }
  final List<VttImageCue> cues = <VttImageCue>[];
  int i = 1;
  while (i < lines.length && cues.length < maxCues) {
    if (lines[i].trim().isEmpty) {
      i++;
      continue;
    }
    final int blockStart = i;
    while (i < lines.length && lines[i].trim().isNotEmpty) {
      i++;
    }
    final List<String> block = lines.sublist(blockStart, i);
    if (_isNonCueBlock(block[0])) continue;
    int timingIndex = -1;
    for (int k = 0; k < block.length; k++) {
      if (block[k].contains('-->')) {
        timingIndex = k;
        break;
      }
    }
    if (timingIndex < 0) continue;
    if (timingIndex + 1 >= block.length) continue;
    final String payloadLine = block[timingIndex + 1].trim();
    if (payloadLine.isEmpty) continue;
    final (Duration, Duration)? range = parseVttTimingLine(block[timingIndex]);
    if (range == null) continue;
    final _Payload? payload = _parseImagePayload(payloadLine);
    if (payload == null) continue;
    cues.add(
      VttImageCue(
        index: cues.length,
        start: range.$1,
        end: range.$2,
        imagePath: payload.name,
        x: payload.x,
        y: payload.y,
        width: payload.width,
        height: payload.height,
      ),
    );
  }
  if (cues.isEmpty) return null;
  return VttIndex(cues);
}
