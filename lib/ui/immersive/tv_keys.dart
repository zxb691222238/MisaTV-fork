import 'package:flutter/services.dart';

/// 遥控器 / 键盘按键的**意图**。
///
/// 遥控器、客厅键盘、桌面键盘的物理按键各不相同，但意图只有这几种。
/// 各页面只认意图，不直接比较 `LogicalKeyboardKey`，这样按键映射集中在一处，
/// 既能单测，也方便以后补新遥控器。
enum TvIntent {
  up,
  down,
  left,
  right,

  /// 确定键：遥控器 OK / 键盘 Enter / 手柄 A。
  ok,

  /// 返回键：遥控器返回 / 键盘 Esc / 手柄 B。
  back,

  /// 菜单键：遥控器菜单 / 键盘 C。
  menu,

  playPause,
  stop,
  next,
  previous,
  fastForward,
  rewind,

  volumeUp,
  volumeDown,
  mute,

  /// 数字键（直播换台）：具体数字用 [tvDigitOf] 取。
  digit,

  /// 不属于遥控器语义的按键：交回页面自己的快捷键处理。
  none,
}

/// 把物理按键翻译成遥控器意图。
///
/// [tvSemantics] 为真时按标准 TV 语义解释：空格不再算确定键（播放器里空格恒为
/// 播放 / 暂停，交给播放器自己处理），避免在遥控器语境下误触发。
TvIntent tvIntentOf(LogicalKeyboardKey key, {required bool tvSemantics}) {
  if (key == LogicalKeyboardKey.arrowUp) return TvIntent.up;
  if (key == LogicalKeyboardKey.arrowDown) return TvIntent.down;
  if (key == LogicalKeyboardKey.arrowLeft) return TvIntent.left;
  if (key == LogicalKeyboardKey.arrowRight) return TvIntent.right;

  if (key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.select ||
      key == LogicalKeyboardKey.gameButtonA) {
    return TvIntent.ok;
  }
  if (!tvSemantics && key == LogicalKeyboardKey.space) return TvIntent.ok;

  if (key == LogicalKeyboardKey.escape ||
      key == LogicalKeyboardKey.browserBack ||
      key == LogicalKeyboardKey.goBack ||
      key == LogicalKeyboardKey.gameButtonB) {
    return TvIntent.back;
  }
  if (key == LogicalKeyboardKey.contextMenu || key == LogicalKeyboardKey.keyC) {
    return TvIntent.menu;
  }

  if (key == LogicalKeyboardKey.mediaPlayPause ||
      key == LogicalKeyboardKey.mediaPlay ||
      key == LogicalKeyboardKey.mediaPause) {
    return TvIntent.playPause;
  }
  if (key == LogicalKeyboardKey.mediaStop) return TvIntent.stop;
  if (key == LogicalKeyboardKey.mediaTrackNext) return TvIntent.next;
  if (key == LogicalKeyboardKey.mediaTrackPrevious) return TvIntent.previous;
  if (key == LogicalKeyboardKey.mediaFastForward) return TvIntent.fastForward;
  if (key == LogicalKeyboardKey.mediaRewind) return TvIntent.rewind;

  if (key == LogicalKeyboardKey.audioVolumeUp) return TvIntent.volumeUp;
  if (key == LogicalKeyboardKey.audioVolumeDown) return TvIntent.volumeDown;
  if (key == LogicalKeyboardKey.audioVolumeMute) return TvIntent.mute;

  if (tvDigitOf(key) != null) return TvIntent.digit;
  return TvIntent.none;
}

/// 播放控制类按键（播放 / 暂停 / 停止 / 上一集 / 下一集 / 快进 / 快退）。
bool isMediaKey(LogicalKeyboardKey key) =>
    switch (tvIntentOf(key, tvSemantics: true)) {
      TvIntent.playPause ||
      TvIntent.stop ||
      TvIntent.next ||
      TvIntent.previous ||
      TvIntent.fastForward ||
      TvIntent.rewind => true,
      _ => false,
    };

/// 音量类按键。
bool isVolumeKey(LogicalKeyboardKey key) =>
    switch (tvIntentOf(key, tvSemantics: true)) {
      TvIntent.volumeUp || TvIntent.volumeDown || TvIntent.mute => true,
      _ => false,
    };

/// 数字键 → 0-9；不是数字键时返回 null。
///
/// 不能写成 `const` 映射：`LogicalKeyboardKey` 重写了 `==` / `hashCode`，
/// 常量映射的键必须是原始相等语义。
final Map<LogicalKeyboardKey, int> _digitKeys = <LogicalKeyboardKey, int>{
  LogicalKeyboardKey.digit0: 0,
  LogicalKeyboardKey.digit1: 1,
  LogicalKeyboardKey.digit2: 2,
  LogicalKeyboardKey.digit3: 3,
  LogicalKeyboardKey.digit4: 4,
  LogicalKeyboardKey.digit5: 5,
  LogicalKeyboardKey.digit6: 6,
  LogicalKeyboardKey.digit7: 7,
  LogicalKeyboardKey.digit8: 8,
  LogicalKeyboardKey.digit9: 9,
  LogicalKeyboardKey.numpad0: 0,
  LogicalKeyboardKey.numpad1: 1,
  LogicalKeyboardKey.numpad2: 2,
  LogicalKeyboardKey.numpad3: 3,
  LogicalKeyboardKey.numpad4: 4,
  LogicalKeyboardKey.numpad5: 5,
  LogicalKeyboardKey.numpad6: 6,
  LogicalKeyboardKey.numpad7: 7,
  LogicalKeyboardKey.numpad8: 8,
  LogicalKeyboardKey.numpad9: 9,
};

int? tvDigitOf(LogicalKeyboardKey key) => _digitKeys[key];
