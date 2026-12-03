import 'dart:io';

import 'package:archive/archive_io.dart';

/// 用 Dart 内置解压（不依赖系统 `tar.exe` / 7-Zip）。
Future<void> extractZipArchive(String zipPath, String targetDir) async {
  final input = InputFileStream(zipPath);
  try {
    final archive = ZipDecoder().decodeStream(input);
    await extractArchiveToDisk(archive, targetDir);
  } finally {
    input.closeSync();
  }
}

Future<void> extractTarGzArchive(String tarGzPath, String targetDir) async {
  final compressed = await File(tarGzPath).readAsBytes();
  final tarBytes = const GZipDecoder().decodeBytes(compressed);
  final archive = TarDecoder().decodeBytes(tarBytes);
  await extractArchiveToDisk(archive, targetDir);
}
