// MISA-06-02 A2：Windows 音量标准化的可验证事实。
//
// 真实输出测量在 Windows 实播证据中记录；这里锁定：默认关、开关可持久化、
// 滤镜图包含真实响度归一与峰值保护（不是固定增益），不支持的平台不展示。
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/services/player/audio_loudness_capability.dart';
import 'package:kniephos/services/player/audio_loudness_processor.dart';

void main() {
  test('音量标准化默认关闭，旧配置缺字段也保持关闭', () {
    expect(const PlayerSettings().audioNormalize, isFalse);
    final loaded = PlayerSettings.fromJson(
      jsonDecode('{"speed": 1.25, "volume": 0.8}') as Map<String, dynamic>,
    );
    expect(loaded.audioNormalize, isFalse);
    expect(loaded.volume, 0.8);
    expect(loaded.speed, 1.25);
  });

  test('开关写入 JSON 并可往返读取', () {
    const settings = PlayerSettings(audioNormalize: true, volume: 0.6);
    final json =
        jsonDecode(jsonEncode(settings.toJson())) as Map<String, dynamic>;
    expect(json['audioNormalize'], isTrue);
    final restored = PlayerSettings.fromJson(json);
    expect(restored.audioNormalize, isTrue);
    expect(restored.volume, 0.6);
  });

  test('关闭开关不改变手调音量与静音语义', () {
    const settings = PlayerSettings(audioNormalize: false, volume: 0.35);
    final next = settings.copyWith(audioNormalize: true);
    expect(next.volume, 0.35);
    expect(next.copyWith(audioNormalize: false).volume, 0.35);
  });

  test('滤镜图是真实响度归一 + 峰值保护，而非固定增益', () {
    final graph = AudioLoudnessProcessor.filterGraph;
    expect(graph, contains('loudnorm'));
    expect(graph, contains('I=-16'));
    expect(graph, contains('TP=-1.5'));
    expect(graph, contains('[ai0]'));
    expect(graph, contains('[ao]'));
    // 不允许出现纯线性增益（volume=）冒充标准化。
    expect(graph.contains('volume='), isFalse);
    // 该 mdk/ffmpeg 构建不含 alimiter；峰值保护由 loudnorm 的 TP 限幅承担。
    expect(graph.contains('alimiter'), isFalse);
  });

  test('Windows fvp 能力表与处理器一致', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final capability = audioLoudnessCapabilityFor(
      PlaybackKernelId.windowsFvpLibmdk,
    );
    expect(capability.supportsLoudnessNormalization, isTrue);
    expect(capability.supportsPeakLimiter, isTrue);
    expect(capability.canOfferNormalizationToggle, isTrue);
    expect(AudioLoudnessProcessor.supported, isTrue);
    // 其它内核仍明确标记为不支持，不能展示无效开关。
    for (final kernel in PlaybackKernelId.values) {
      if (kernel == PlaybackKernelId.windowsFvpLibmdk) continue;
      final other = audioLoudnessCapabilityFor(kernel);
      expect(other.canOfferNormalizationToggle, isFalse, reason: '$kernel');
    }
  });
}
