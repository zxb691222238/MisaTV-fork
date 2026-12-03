import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/utils/file_url.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/jar_spider/jar_spider_android.dart';
import 'package:path/path.dart' as p;

List<int> _spiderJarBytes() {
  final random = Random(42);
  final archive = Archive()
    ..addFile(ArchiveFile.bytes('classes.dex', utf8.encode('dex\n035')))
    ..addFile(
      ArchiveFile.bytes(
        'assets/padding.bin',
        List<int>.generate(2048, (_) => random.nextInt(256)),
      ),
    );
  return ZipEncoder().encode(archive);
}

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('kniephos-android-jar-');
  });

  tearDown(() {
    root.deleteSync(recursive: true);
  });

  test('file:// JAR 校验后复制到安卓缓存，支持空格和中文路径', () async {
    final source = File(p.join(root.path, '本地 蜘蛛.jar'))
      ..writeAsBytesSync(_spiderJarBytes());
    final destination = File(p.join(root.path, 'cache', 'spider.jar'));

    final staged = await stageLocalJarForAndroid(
      fileUrlOf(source.path),
      destination,
    );

    expect(staged.path, destination.path);
    expect(staged.existsSync(), isTrue);
    expect(staged.readAsBytesSync(), source.readAsBytesSync());
    expect(File('${destination.path}.part').existsSync(), isFalse);
  });

  test('本地 JAR 不存在时给出明确错误', () async {
    final destination = File(p.join(root.path, 'cache', 'missing.jar'));

    await expectLater(
      stageLocalJarForAndroid(
        fileUrlOf(File(p.join(root.path, 'missing.jar')).path),
        destination,
      ),
      throwsA(
        isA<SourceException>().having(
          (e) => e.message,
          'message',
          contains('本地 JAR 不存在'),
        ),
      ),
    );
    expect(destination.existsSync(), isFalse);
  });

  test('损坏或非蜘蛛 JAR 不会进入缓存，并清理临时文件', () async {
    final source = File(p.join(root.path, 'broken.jar'))
      ..writeAsStringSync('x' * 2048);
    final destination = File(p.join(root.path, 'cache', 'broken.jar'));

    await expectLater(
      stageLocalJarForAndroid(fileUrlOf(source.path), destination),
      throwsA(isA<SourceException>()),
    );
    expect(destination.existsSync(), isFalse);
    expect(File('${destination.path}.part').existsSync(), isFalse);
  });

  test('ZIP 里没有 class / dex / so / assets 时拒绝缓存', () async {
    final archive = Archive()
      ..addFile(
        ArchiveFile.bytes(
          'README.txt',
          List<int>.generate(2048, (i) => (i * 73) % 256),
        ),
      );
    final source = File(p.join(root.path, 'empty.jar'))
      ..writeAsBytesSync(ZipEncoder().encode(archive));
    final destination = File(p.join(root.path, 'cache', 'empty.jar'));

    await expectLater(
      stageLocalJarForAndroid(fileUrlOf(source.path), destination),
      throwsA(isA<SourceException>()),
    );
    expect(destination.existsSync(), isFalse);
    expect(File('${destination.path}.part').existsSync(), isFalse);
  });
}
