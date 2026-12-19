// MISA-06-01 S2：05 根因回归——取消后的预取状态必须能被新剧集重新建立，
// 旧取消不能永久卡死；仅 Wi-Fi 在网络未知时保守不启动。
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/download/download_adapters.dart';
import 'package:kniephos/services/download/download_settings.dart';
import 'package:kniephos/services/player/next_episode_preload.dart';

void main() {
  test('暂停/切集取消后，startEpisode 建立可工作的新状态', () {
    final controller = PrefetchController();
    addTearDown(controller.cancel);
    controller.startEpisode(workId: 'w1', episodeToken: 'S-E1');
    expect(controller.isCanceled, isFalse);
    controller.cancel();
    expect(controller.isCanceled, isTrue);

    // 同一集恢复：播放器先 startEpisode 再判断 canceled，必须重新可工作。
    controller.startEpisode(workId: 'w1', episodeToken: 'S-E1');
    expect(controller.isCanceled, isFalse);

    controller.cancel();
    controller.startEpisode(workId: 'w1', episodeToken: 'S-E2');
    expect(controller.isCanceled, isFalse);
  });

  test('仅 Wi-Fi：网络未知不启动，明确可读原因', () {
    const env = PrefetchEnvironment(
      isPlaying: true,
      isStalled: false,
      memberAllowed: true,
      platformSupportsPrefetch: true,
      networkType: 'unknown',
      freeBytes: 1024 * 1024 * 1024,
      trafficUsedBytes: 0,
      activeWorkId: 'w1',
      activeEpisodeToken: 'S-E1',
    );
    final decision = PrefetchGate.evaluate(
      settings: const PrefetchSettings(mode: PrefetchMode.next, wifiOnly: true),
      env: env,
      nextIndex: 1,
      episodeCount: 3,
    );
    expect(decision.allowed, isFalse);
    expect(decision.reason, PrefetchSkipReason.networkUnknown);
    expect(decision.reason.label, contains('网络类型未知'));
  });
}
