/// 下载模块的本地文件操作（Web 桩实现：没有可写本地目录）。
library;

import 'dart:typed_data';

class DownloadFsInfo {
  const DownloadFsInfo({
    required this.path,
    required this.exists,
    required this.isDirectory,
    required this.isLink,
    required this.realPath,
    required this.size,
    this.modifiedMs = 0,
  });

  final String path;
  final bool exists;
  final bool isDirectory;
  final bool isLink;
  final String realPath;
  final int size;
  final int modifiedMs;
}

Future<DownloadFsInfo> inspectDownloadPath(String path) async => DownloadFsInfo(
  path: path,
  exists: false,
  isDirectory: false,
  isLink: false,
  realPath: '',
  size: 0,
);

Future<bool> downloadFileExists(String path) async => false;

Future<int> downloadFileLength(String path) async => 0;

Future<String> sha256OfFile(String path) async => '';

Future<bool> deleteFileIfExists(String path) async => false;

Future<bool> renameFileAtomically(String from, String to) async => false;

Future<bool> copyFileVerified(String from, String to) async => false;

Future<int?> freeDiskBytes(String dir) async => null;

Future<Uint8List> readDownloadBytes(String path) async => Uint8List(0);

Future<String> readDownloadText(String path) async => '';

Future<bool> writeDownloadText(String path, String content) async => false;
