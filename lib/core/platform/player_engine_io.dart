import 'package:flutter/foundation.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'package:video_player_media_kit/video_player_media_kit.dart';

/// Windows 端切换为 media_kit（libmpv）作为 video_player 底层实现；
/// Linux / macOS 继续使用 fvp；Android 继续使用官方 ExoPlayer。
void setupPlayerEngine() {
  if (defaultTargetPlatform == TargetPlatform.windows) {
   VideoPlayerMediaKit.ensureInitialized(windows: true);
  } else if (defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.macOS) {
    fvp.registerWith(
      options: {
        'platforms': ['linux', 'macos'],
      },
    );
  }
}
