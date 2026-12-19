// 字幕偏移副本文件读写：只写应用支持目录下的偏移副本，不改写源字幕。
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'subtitle_shift.dart';

class SubtitleOffsetFiles {
  /// 仅测试使用：替代读取源字幕文本。
  static Future<String?> Function(String path)? debugReadText;

  /// 仅测试使用：替代写出偏移副本（返回路径），参数为已偏移文本。
  static Future<String> Function(
    String shiftedText,
    int offsetMs,
    String originalName,
  )?
  debugWriteShifted;

  static Future<String?> readSubtitleText(String path) {
    final hook = debugReadText;
    if (hook != null) return hook(path);
    return File(path).readAsString();
  }

  static Future<String> writeShifted({
    required String text,
    required int offsetMs,
    required String originalName,
    required int seq,
  }) async {
    final shifted = shiftSubtitleText(text, offsetMs);
    final hook = debugWriteShifted;
    if (hook != null) return hook(shifted, offsetMs, originalName);
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'subtitles', 'offset'));
    await dir.create(recursive: true);
    final name = shiftedSubtitleFileName(
      originalName: originalName.isEmpty ? 'subtitle.srt' : originalName,
      offsetMs: offsetMs,
      seq: seq,
    );
    final file = File(p.join(dir.path, name));
    await file.writeAsString(shifted, flush: true);
    return file.path;
  }

  /// 无痕会话的偏移副本：写系统临时目录，文件名不含原字幕名，由调用方用后删除。
  ///
  /// 内核需要真实文件路径才能显示外挂字幕，因此无法完全只存内存；这里保证
  /// 不写应用支持目录、不保留原文件名，并在切轨/切集/退出时清理。
  static Future<String> writeEphemeral({
    required String text,
    required int offsetMs,
    required String originalName,
    required int seq,
  }) async {
    final shifted = shiftSubtitleText(text, offsetMs);
    final hook = debugWriteShifted;
    if (hook != null) return hook(shifted, offsetMs, originalName);
    final dir = Directory(
      p.join(Directory.systemTemp.path, 'misatv_incognito'),
    );
    await dir.create(recursive: true);
    final ext = switch (p.extension(originalName).toLowerCase()) {
      '.ass' || '.ssa' => 'ass',
      '.vtt' => 'vtt',
      _ => 'srt',
    };
    final file = File(
      p.join(
        dir.path,
        'sub-${DateTime.now().microsecondsSinceEpoch}-$seq.$ext',
      ),
    );
    await file.writeAsString(shifted, flush: true);
    return file.path;
  }

  static void resetHooks() {
    debugReadText = null;
    debugWriteShifted = null;
  }
}
