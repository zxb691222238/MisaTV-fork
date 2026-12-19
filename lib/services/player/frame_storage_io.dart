import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class FrameStoreOutcome {
  const FrameStoreOutcome({this.path, this.errorCode = '', this.message = ''});

  final String? path;
  final String errorCode;
  final String message;
}

int _frameSeq = 0;

Future<FrameStoreOutcome> storeFramePng({
  required Uint8List png,
  required String title,
}) async {
  if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) {
    return const FrameStoreOutcome(
      errorCode: 'unsupported',
      message: '当前平台暂不支持保存视频帧截图',
    );
  }
  try {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'screenshots'));
    await dir.create(recursive: true);
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}-'
        '${now.millisecond.toString().padLeft(3, '0')}';
    File? target;
    for (var attempt = 0; attempt < 100; attempt++) {
      final seq = ++_frameSeq;
      final name = 'MisaTV_${title}_${stamp}_$seq.png';
      final candidate = File(p.join(dir.path, name));
      if (!await candidate.exists()) {
        target = candidate;
        break;
      }
    }
    if (target == null) {
      return const FrameStoreOutcome(
        errorCode: 'nameExhausted',
        message: '无法生成不重复的截图文件名',
      );
    }
    await target.writeAsBytes(png, flush: true);
    return FrameStoreOutcome(path: target.path);
  } catch (_) {
    return const FrameStoreOutcome(
      errorCode: 'writeFailed',
      message: '写入截图文件失败，请检查磁盘空间与目录权限',
    );
  }
}
