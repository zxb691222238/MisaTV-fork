// 字幕毫秒偏移：对字幕文本生成偏移副本（正值 = 字幕推迟）。
//
// 只做纯文本变换，不改写源字幕文件；支持 SRT / WebVTT / ASS-SSA。
// 负偏移导致结束时间 <= 0 的条目会被丢弃，开始时间早于 0 的钳到 0。
import 'dart:convert';

enum SubtitleFormat { srt, vtt, ass }

SubtitleFormat detectSubtitleFormat(String text) {
  final trimmed = text.trimLeft();
  if (trimmed.startsWith('WEBVTT')) return SubtitleFormat.vtt;
  final head = trimmed.length > 4096 ? trimmed.substring(0, 4096) : trimmed;
  if (head.contains('[Events]') ||
      RegExp(r'^Dialogue:', multiLine: true).hasMatch(head)) {
    return SubtitleFormat.ass;
  }
  if (RegExp(r'-->').hasMatch(head)) {
    return RegExp(r'\d{2}:\d{2}\.\d{3}').hasMatch(head)
        ? SubtitleFormat.vtt
        : SubtitleFormat.srt;
  }
  return SubtitleFormat.srt;
}

String shiftSubtitleText(String text, int offsetMs, {SubtitleFormat? format}) {
  if (offsetMs == 0) return text;
  final fmt = format ?? detectSubtitleFormat(text);
  return switch (fmt) {
    SubtitleFormat.ass => _shiftAss(text, offsetMs),
    SubtitleFormat.vtt => _shiftCueBlocks(text, offsetMs, vtt: true),
    SubtitleFormat.srt => _shiftCueBlocks(text, offsetMs, vtt: false),
  };
}

final RegExp _arrowLine = RegExp(
  r'^(\s*)((?:\d{1,3}:)?\d{1,3}:\d{2}[,.]\d{3})(\s*-->\s*)((?:\d{1,3}:)?\d{1,3}:\d{2}[,.]\d{3})(.*)$',
);

int? _parseCueTimeMs(String token) {
  final m = RegExp(r'^(?:(\d{1,3}):)?(\d{1,3}):(\d{2})[,.](\d{3})$')
      .firstMatch(token.trim());
  if (m == null) return null;
  final h = int.tryParse(m.group(1) ?? '') ?? 0;
  final mi = int.parse(m.group(2)!);
  final s = int.parse(m.group(3)!);
  final ms = int.parse(m.group(4)!);
  return ((h * 60 + mi) * 60 + s) * 1000 + ms;
}

String _formatCueTimeMs(int ms, {required bool vtt, required String sample}) {
  final sep = sample.contains(',') ? ',' : '.';
  final value = ms < 0 ? 0 : ms;
  final h = value ~/ 3600000;
  final m = (value ~/ 60000) % 60;
  final s = (value ~/ 1000) % 60;
  final milli = value % 1000;
  String two(int v) => v.toString().padLeft(2, '0');
  String three(int v) => v.toString().padLeft(3, '0');
  final shortForm = vtt && sample.split(':').length == 2;
  if (shortForm) {
    return '${two(m + h * 60)}:${two(s)}$sep${three(milli)}';
  }
  return '${two(h)}:${two(m)}:${two(s)}$sep${three(milli)}';
}

String _shiftCueBlocks(String text, int offsetMs, {required bool vtt}) {
  final normalized = text.replaceAll('\r\n', '\n');
  final blocks = normalized.split(RegExp(r'\n{2,}'));
  final kept = <String>[];
  var dropped = false;
  for (final block in blocks) {
    final lines = block.split('\n');
    var replaced = false;
    final out = <String>[];
    for (final line in lines) {
      final m = _arrowLine.firstMatch(line);
      if (m == null || replaced) {
        out.add(line);
        continue;
      }
      final start = _parseCueTimeMs(m.group(2)!);
      final end = _parseCueTimeMs(m.group(4)!);
      if (start == null || end == null) {
        out.add(line);
        continue;
      }
      final nextStart = start + offsetMs;
      final nextEnd = end + offsetMs;
      if (nextEnd <= 0) {
        dropped = true;
        replaced = true;
        break;
      }
      final a = _formatCueTimeMs(
        nextStart < 0 ? 0 : nextStart,
        vtt: vtt,
        sample: m.group(2)!,
      );
      final b = _formatCueTimeMs(nextEnd, vtt: vtt, sample: m.group(4)!);
      out.add('${m.group(1)}$a${m.group(3)}$b${m.group(5)}');
      replaced = true;
    }
    if (dropped) {
      dropped = false;
      continue;
    }
    if (out.isNotEmpty) kept.add(out.join('\n'));
  }
  return kept.join('\n\n') + (text.endsWith('\n') ? '\n' : '');
}

int? _parseAssTimeMs(String token) {
  final m = RegExp(r'^\s*(\d+):(\d{2}):(\d{2})[.:](\d{2})\s*$')
      .firstMatch(token);
  if (m == null) return null;
  final h = int.parse(m.group(1)!);
  final mi = int.parse(m.group(2)!);
  final s = int.parse(m.group(3)!);
  final cs = int.parse(m.group(4)!);
  return ((h * 60 + mi) * 60 + s) * 1000 + cs * 10;
}

String _formatAssTimeMs(int ms) {
  final value = ms < 0 ? 0 : ms;
  // ASS 精度为 10ms（厘秒）：四舍五入到最接近的 10ms。
  final centis = ((value + 5) ~/ 10);
  final totalCs = centis;
  final cs = totalCs % 100;
  final totalSec = totalCs ~/ 100;
  final s = totalSec % 60;
  final totalMin = totalSec ~/ 60;
  final mi = totalMin % 60;
  final h = totalMin ~/ 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return '$h:${two(mi)}:${two(s)}.${two(cs)}';
}

String _shiftAss(String text, int offsetMs) {
  final newline = text.contains('\r\n') ? '\r\n' : '\n';
  final lines = text.split(RegExp(r'\r?\n'));
  var inEvents = false;
  var startIdx = 1;
  var endIdx = 2;
  var fieldsCount = 10;
  final out = <String>[];
  for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.startsWith('[')) {
      inEvents = trimmed.toLowerCase() == '[events]';
      out.add(line);
      continue;
    }
    if (inEvents && trimmed.toLowerCase().startsWith('format:')) {
      final fields = trimmed
          .substring(trimmed.indexOf(':') + 1)
          .split(',')
          .map((e) => e.trim().toLowerCase())
          .toList();
      fieldsCount = fields.length;
      final s = fields.indexOf('start');
      final e = fields.indexOf('end');
      if (s >= 0 && e >= 0) {
        startIdx = s;
        endIdx = e;
      }
      out.add(line);
      continue;
    }
    if (inEvents && trimmed.startsWith('Dialogue:')) {
      final body = line.substring(line.indexOf(':') + 1);
      final parts = body.split(',');
      if (parts.length >= fieldsCount && endIdx < parts.length) {
        final start = _parseAssTimeMs(parts[startIdx]);
        final end = _parseAssTimeMs(parts[endIdx]);
        if (start != null && end != null) {
          final nextStart = start + offsetMs;
          final nextEnd = end + offsetMs;
          if (nextEnd <= 0) continue;
          parts[startIdx] = _formatAssTimeMs(nextStart < 0 ? 0 : nextStart);
          parts[endIdx] = _formatAssTimeMs(nextEnd);
          out.add(
            '${line.substring(0, line.indexOf(':') + 1)}${parts.join(',')}',
          );
          continue;
        }
      }
    }
    out.add(line);
  }
  return out.join(newline);
}

/// 生成仅用于显示的外挂字幕副本文件名（带偏移值，便于诊断，不含片源地址）。
String shiftedSubtitleFileName({
  required String originalName,
  required int offsetMs,
  required int seq,
}) {
  final base = originalName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  final dot = base.lastIndexOf('.');
  final stem = dot > 0 ? base.substring(0, dot) : base;
  final ext = dot > 0 ? base.substring(dot) : '.srt';
  final sign = offsetMs >= 0 ? 'p' : 'n';
  return '${stem}_offset_$sign${offsetMs.abs()}_$seq$ext';
}

/// 把文本编码成 UTF-8 字节（独立函数便于测试无 BOM 行为）。
List<int> encodeSubtitleUtf8(String text) => utf8.encode(text);
