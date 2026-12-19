// 03B 音量标准化：各播放内核能力事实表（只读，不作为无效 UI 开关）。
//
// 依据（当前依赖版本）：
// - Windows 桌面 fvp 0.39.1 自带的 libmdk 头文件明确支持
//   `Player.setProperty("audio.avfilter", graph)`（FFmpeg 音频滤镜图，
//   轨道 i → [ai{i}]，输出 [ao]），内置 ffmpeg 含 loudnorm / alimiter。
//   因此 Windows 走真实输出链的响度归一与峰值保护；开关默认关，只在
//   Windows 设置中展示（见 `AudioLoudnessProcessor`）。
// - Android 官方 video_player/ExoPlayer：video_player_platform_interface 仅
//   setVolume/play/pause/seek/speed，不含响度归一或限幅 API。
// - Web：video_player web 与 fvp dummy 均无上述能力。
// 不能以固定倍数增益冒充标准化；不支持的平台不展示开关。
enum PlaybackKernelId {
  windowsFvpLibmdk,
  macosFvpLibmdk,
  androidOfficialExoPlayer,
  androidFvpLibmdk,
  androidTv,
  web,
}

class AudioLoudnessCapability {
  const AudioLoudnessCapability({
    required this.kernel,
    required this.displayName,
    required this.platformPath,
    required this.supportsLoudnessNormalization,
    required this.supportsPeakLimiter,
    required this.evidence,
    required this.limitation,
  });

  final PlaybackKernelId kernel;
  final String displayName;
  final String platformPath;
  final bool supportsLoudnessNormalization;
  final bool supportsPeakLimiter;
  final String evidence;
  final String limitation;

  /// 只有真正支持响度处理与峰值保护时才可展示标准化开关。
  bool get canOfferNormalizationToggle =>
      supportsLoudnessNormalization && supportsPeakLimiter;
}

const List<AudioLoudnessCapability> kAudioLoudnessCapabilities = [
  AudioLoudnessCapability(
    kernel: PlaybackKernelId.windowsFvpLibmdk,
    displayName: 'Windows 桌面（fvp 0.39.1 / libmdk）',
    platformPath:
        'PlayerPage → VideoPlayerController → fvp MdkVideoPlayerPlatform',
    supportsLoudnessNormalization: true,
    supportsPeakLimiter: true,
    evidence: 'libmdk Player.h：audio.avfilter 支持 FFmpeg 音频滤镜图；内置 ffmpeg 含 loudnorm（含真峰值限幅），经 setProperty 接入真实输出链；实测该构建无 alimiter',
    limitation: '只处理播放输出；直播与原文件不变。开关默认关，需用户显式开启',
  ),
  AudioLoudnessCapability(
    kernel: PlaybackKernelId.macosFvpLibmdk,
    displayName: 'macOS 桌面（fvp / libmdk，若启用该平台目标）',
    platformPath: '同 fvp 桌面路径',
    supportsLoudnessNormalization: false,
    supportsPeakLimiter: false,
    evidence: '与 Windows 共用 fvp 0.39.1 Dart 接口；仓库含 macos/Runner.xcodeproj 与 .github/workflows/build-macos.yml',
    limitation: '同 fvp 限制；macOS 构建目标存在但本机未构建、未实播验证',
  ),
  AudioLoudnessCapability(
    kernel: PlaybackKernelId.androidOfficialExoPlayer,
    displayName: 'Android 官方内核（video_player / ExoPlayer）',
    platformPath: 'PlayerPage → VideoPlayerController → 官方 Android 实现',
    supportsLoudnessNormalization: false,
    supportsPeakLimiter: false,
    evidence: 'video_player_platform_interface 仅暴露 setVolume 等基础控制；无响度/限幅接口',
    limitation: '仅线性音量；标准化需集成 ExoPlayer AudioProcessor（未接入）',
  ),
  AudioLoudnessCapability(
    kernel: PlaybackKernelId.androidFvpLibmdk,
    displayName: 'Android 可选 fvp（libmdk）',
    platformPath: '设置开启 FFmpeg 内核 → registerWith → fvp Android',
    supportsLoudnessNormalization: false,
    supportsPeakLimiter: false,
    evidence: '同 fvp 0.39.1 接口，仅音量控制',
    limitation: '同 fvp 限制；另使用 SurfaceView 输出，帧截图亦不可用',
  ),
  AudioLoudnessCapability(
    kernel: PlaybackKernelId.androidTv,
    displayName: 'Android TV 精简版（MISA_TV）',
    platformPath: '与 Android 相同播放内核，仅界面/遥控语义不同',
    supportsLoudnessNormalization: false,
    supportsPeakLimiter: false,
    evidence: '复用 Android 官方/可选 fvp 路径',
    limitation: '同 Android 内核限制',
  ),
  AudioLoudnessCapability(
    kernel: PlaybackKernelId.web,
    displayName: 'Web 预览版',
    platformPath: 'video_player web / fvp dummy',
    supportsLoudnessNormalization: false,
    supportsPeakLimiter: false,
    evidence: 'Web 仅浏览器媒体元素与 dummy 控制接口',
    limitation: '无响度处理/限幅接口；Web 仅界面预览',
  ),
];

AudioLoudnessCapability audioLoudnessCapabilityFor(PlaybackKernelId id) =>
    kAudioLoudnessCapabilities.firstWhere((e) => e.kernel == id);

/// 若后续内核升级提供真实响度/限幅能力，可按此路径落地与验收。
class AudioLoudnessPlan {
  static const List<String> remainingWork = [
    '为 fvp/libmdk 暴露可开关的音频滤波链路（例如 FFmpeg loudnorm 或双阶段响度测量 + 限幅器），保持播放/切轨/seek 稳定',
    'Android 官方内核通过 ExoPlayer AudioProcessor 接入响度归一与 limiter，并处理与系统音量/静音的叠加语义',
    '准备已知高低响度的合成测试音频（-24 LUFS 与 -10 LUFS 正弦/语音），在相同输出路径对比启用前后积分响度差、峰值与削波计数',
    '验收通过后再在播放设置展示可关闭开关，并在持久化偏好中记录开关但保留用户音量/静音值',
  ];
}
