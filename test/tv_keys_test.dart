import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/immersive/tv_keys.dart';

/// 遥控器按键 → 意图的统一映射。
void main() {
  TvIntent of(LogicalKeyboardKey key, {bool tv = true}) =>
      tvIntentOf(key, tvSemantics: tv);

  test('方向键', () {
    expect(of(LogicalKeyboardKey.arrowUp), TvIntent.up);
    expect(of(LogicalKeyboardKey.arrowDown), TvIntent.down);
    expect(of(LogicalKeyboardKey.arrowLeft), TvIntent.left);
    expect(of(LogicalKeyboardKey.arrowRight), TvIntent.right);
  });

  test('确定键：Enter / 小键盘 Enter / 遥控器 OK / 手柄 A', () {
    expect(of(LogicalKeyboardKey.enter), TvIntent.ok);
    expect(of(LogicalKeyboardKey.numpadEnter), TvIntent.ok);
    expect(of(LogicalKeyboardKey.select), TvIntent.ok);
    expect(of(LogicalKeyboardKey.gameButtonA), TvIntent.ok);
  });

  test('空格只在非 TV 语义下算确定键', () {
    expect(of(LogicalKeyboardKey.space, tv: false), TvIntent.ok);
    expect(of(LogicalKeyboardKey.space), TvIntent.none);
  });

  test('返回键：Esc / 遥控器返回 / 手柄 B', () {
    expect(of(LogicalKeyboardKey.escape), TvIntent.back);
    expect(of(LogicalKeyboardKey.browserBack), TvIntent.back);
    expect(of(LogicalKeyboardKey.goBack), TvIntent.back);
    expect(of(LogicalKeyboardKey.gameButtonB), TvIntent.back);
  });

  test('菜单键：遥控器菜单 / 键盘 C', () {
    expect(of(LogicalKeyboardKey.contextMenu), TvIntent.menu);
    expect(of(LogicalKeyboardKey.keyC), TvIntent.menu);
  });

  test('媒体键直通', () {
    expect(of(LogicalKeyboardKey.mediaPlayPause), TvIntent.playPause);
    expect(of(LogicalKeyboardKey.mediaPlay), TvIntent.playPause);
    expect(of(LogicalKeyboardKey.mediaPause), TvIntent.playPause);
    expect(of(LogicalKeyboardKey.mediaStop), TvIntent.stop);
    expect(of(LogicalKeyboardKey.mediaTrackNext), TvIntent.next);
    expect(of(LogicalKeyboardKey.mediaTrackPrevious), TvIntent.previous);
    expect(of(LogicalKeyboardKey.mediaFastForward), TvIntent.fastForward);
    expect(of(LogicalKeyboardKey.mediaRewind), TvIntent.rewind);
  });

  test('音量键直通', () {
    expect(of(LogicalKeyboardKey.audioVolumeUp), TvIntent.volumeUp);
    expect(of(LogicalKeyboardKey.audioVolumeDown), TvIntent.volumeDown);
    expect(of(LogicalKeyboardKey.audioVolumeMute), TvIntent.mute);
  });

  test('数字键：主键盘与小键盘都算数字意图', () {
    const main = <LogicalKeyboardKey>[
      LogicalKeyboardKey.digit0,
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit9,
    ];
    const pad = <LogicalKeyboardKey>[
      LogicalKeyboardKey.numpad0,
      LogicalKeyboardKey.numpad1,
      LogicalKeyboardKey.numpad2,
      LogicalKeyboardKey.numpad3,
      LogicalKeyboardKey.numpad4,
      LogicalKeyboardKey.numpad5,
      LogicalKeyboardKey.numpad6,
      LogicalKeyboardKey.numpad7,
      LogicalKeyboardKey.numpad8,
      LogicalKeyboardKey.numpad9,
    ];
    for (var i = 0; i <= 9; i++) {
      expect(of(main[i]), TvIntent.digit);
      expect(of(pad[i]), TvIntent.digit);
      expect(tvDigitOf(main[i]), i);
      expect(tvDigitOf(pad[i]), i);
    }
    expect(tvDigitOf(LogicalKeyboardKey.keyA), isNull);
  });

  test('其它按键不拦截，交回页面自己的快捷键', () {
    expect(of(LogicalKeyboardKey.keyF), TvIntent.none);
    expect(of(LogicalKeyboardKey.keyM), TvIntent.none);
    expect(of(LogicalKeyboardKey.keyH), TvIntent.none);
    expect(of(LogicalKeyboardKey.f1), TvIntent.none);
  });

  test('媒体键 / 音量键分类', () {
    expect(isMediaKey(LogicalKeyboardKey.mediaPlayPause), isTrue);
    expect(isMediaKey(LogicalKeyboardKey.mediaTrackNext), isTrue);
    expect(isMediaKey(LogicalKeyboardKey.audioVolumeUp), isFalse);
    expect(isVolumeKey(LogicalKeyboardKey.audioVolumeMute), isTrue);
    expect(isVolumeKey(LogicalKeyboardKey.mediaStop), isFalse);
  });
}
