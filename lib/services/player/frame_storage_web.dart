import 'dart:typed_data';

class FrameStoreOutcome {
  const FrameStoreOutcome({this.path, this.errorCode = '', this.message = ''});

  final String? path;
  final String errorCode;
  final String message;
}

Future<FrameStoreOutcome> storeFramePng({
  required Uint8List png,
  required String title,
}) async => const FrameStoreOutcome(
  errorCode: 'unsupported',
  message: 'Web 版不支持保存视频帧截图',
);
