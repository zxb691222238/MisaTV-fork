// MISA-04-02 A3：本地媒体路径识别（中文/空格/百分号）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/player/local_media_open_path.dart';

void main() {
  test('ASCII file URI 还原为真实路径', () {
    expect(
      localMediaFilePath('file:///C:/media/ElephantsDream.mp4'),
      Platform.isWindows
          ? r'C:\media\ElephantsDream.mp4'
          : '/C:/media/ElephantsDream.mp4',
    );
  });

  test('中文目录与空格解码后交给 file 控制器', () {
    const encoded =
        'file:///C:/Users/example/Documents/%E5%8D%8F%E4%BD%9C/media/%E7%94%B5%E5%BD%B1%20A.mp4';
    final path = localMediaFilePath(encoded);
    expect(path, isNotNull);
    expect(path, contains('协作'));
    expect(path, contains('电影 A.mp4'));
  });

  test('Windows 盘符路径与 UNC 原样使用', () {
    if (!Platform.isWindows) return;
    expect(localMediaFilePath(r'C:\媒体\片 1.mp4'), r'C:\媒体\片 1.mp4');
    expect(localMediaFilePath(r'\\nas\share\片.mp4'), r'\\nas\share\片.mp4');
  });

  test('网络地址与相对路径不当作本地文件', () {
    expect(localMediaFilePath('https://a.example/v.mp4'), isNull);
    expect(localMediaFilePath('http://127.0.0.1:1234/media/x.mp4'), isNull);
    expect(localMediaFilePath('media/x.mp4'), isNull);
    expect(localMediaFilePath(''), isNull);
  });
}
