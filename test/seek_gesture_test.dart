import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/pages/player/seek_gesture.dart';

void main() {
  test('长片滑动四分之一屏移动 30 秒，往返以起点为准', () {
    const start = Duration(minutes: 60);
    const film = Duration(hours: 2);
    expect(swipeSeekTarget(start, film, .25), const Duration(seconds: 3630));
    expect(swipeSeekTarget(start, film, -0.25), const Duration(seconds: 3570));
    expect(swipeSeekTarget(start, film, 2), const Duration(minutes: 62));
    expect(swipeSeekTarget(start, film, 0), start);
  });
  test('短片按实际时长计算，限制首尾和无效时长', () {
    const start = Duration(seconds: 10);
    const clip = Duration(seconds: 40);
    expect(swipeSeekTarget(start, clip, .25), const Duration(seconds: 20));
    expect(swipeSeekTarget(start, clip, 1), clip);
    expect(swipeSeekTarget(start, clip, -1), Duration.zero);
    expect(swipeSeekTarget(start, Duration.zero, 1), Duration.zero);
  });
}
