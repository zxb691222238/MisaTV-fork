// 03B 视频帧截图：把 fvp 当前渲染帧（RGBA 原始字节）编码为 PNG 并唯一落盘。
//
// 只在用户主动操作时写出；不包含片源地址/选集 URL；文件已存在时自动换名不覆盖。
import 'dart:async';
import 'dart:typed_data';

import 'frame_storage.dart';
import 'png_encoder.dart';

class RawVideoFrame {
  const RawVideoFrame({
    required this.rgba,
    required this.width,
    required this.height,
  });

  final Uint8List rgba;
  final int width;
  final int height;
}

/// 仅测试使用：替代真实文件落盘（返回路径/错误），便于在 widget 测试中验证
/// PlayerPage 调用链；真实文件写入由独立用例覆盖。
Future<FrameStoreOutcome> Function(Uint8List png, String title)?
debugFrameStoreOverride;

class FrameCaptureResult {
  const FrameCaptureResult({
    required this.ok,
    this.path,
    this.width = 0,
    this.height = 0,
    this.bytes = 0,
    this.errorCode = '',
    this.message = '',
  });

  final bool ok;
  final String? path;
  final int width;
  final int height;
  final int bytes;
  final String errorCode;
  final String message;
}

String sanitizeFrameTitle(String title) {
  var cleaned = title.replaceAll(RegExp(r'https?://\S+'), '');
  cleaned = cleaned.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  if (cleaned.isEmpty) return 'frame';
  return cleaned.length > 32 ? cleaned.substring(0, 32) : cleaned;
}

Future<FrameCaptureResult> captureFrameToPng({
  required Future<RawVideoFrame?> Function() snapshot,
  required String title,
  Duration timeout = const Duration(seconds: 3),
}) async {
  RawVideoFrame? frame;
  try {
    frame = await snapshot().timeout(timeout);
  } on TimeoutException {
    return const FrameCaptureResult(
      ok: false,
      errorCode: 'timeout',
      message: '截图超时：当前内核未返回视频帧，未写出文件',
    );
  } catch (_) {
    return const FrameCaptureResult(
      ok: false,
      errorCode: 'captureFailed',
      message: '当前画面无法捕获（受保护媒体或内核不支持），未写出文件',
    );
  }
  if (frame == null) {
    return const FrameCaptureResult(
      ok: false,
      errorCode: 'noFrame',
      message: '当前没有可捕获的视频帧（受保护媒体、未渲染或已切集）',
    );
  }
  if (frame.width <= 0 || frame.height <= 0) {
    return const FrameCaptureResult(
      ok: false,
      errorCode: 'badSize',
      message: '无法确定视频帧尺寸，未写出文件',
    );
  }
  final expected = frame.width * frame.height * 4;
  if (frame.rgba.length != expected) {
    return const FrameCaptureResult(
      ok: false,
      errorCode: 'badData',
      message: '视频帧像素格式异常，未写出文件',
    );
  }
  Uint8List png;
  try {
    png = encodeRgbaPng(frame.rgba, frame.width, frame.height);
  } catch (_) {
    return const FrameCaptureResult(
      ok: false,
      errorCode: 'encodeFailed',
      message: '截图编码失败，未写出文件',
    );
  }
  final safeTitle = sanitizeFrameTitle(title);
  final override = debugFrameStoreOverride;
  final stored = override != null
      ? await override(png, safeTitle)
      : await storeFramePng(png: png, title: safeTitle);
  if (stored.path == null) {
    return FrameCaptureResult(
      ok: false,
      width: frame.width,
      height: frame.height,
      bytes: png.length,
      errorCode: stored.errorCode,
      message: stored.message,
    );
  }
  return FrameCaptureResult(
    ok: true,
    path: stored.path,
    width: frame.width,
    height: frame.height,
    bytes: png.length,
  );
}
