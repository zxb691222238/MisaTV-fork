import 'package:flutter/foundation.dart';

import '../core/logging/app_log.dart';
import 'jvm/arm_bridge_runtime.dart';
import 'jvm/jvm_runtime.dart';
import 'py_spider/py_runtime.dart';

/// 源调用链里用到的运行时。
enum RuntimeExtension { jvm, guard, python }

extension RuntimeExtensionInfo on RuntimeExtension {
  String get title => switch (this) {
    RuntimeExtension.jvm => 'JVM 运行时',
    RuntimeExtension.guard => '加固壳支持',
    RuntimeExtension.python => 'Python 运行时',
  };

  /// Windows / macOS 的 Python / JVM / 加固壳运行时均随发布包内置；
  /// Android 的 Python 由 Chaquopy 随 APK 内置，JAR 源走 ART / DexClassLoader。
  bool get supported => switch (this) {
    RuntimeExtension.python =>
      !kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.windows ||
              defaultTargetPlatform == TargetPlatform.macOS ||
              defaultTargetPlatform == TargetPlatform.android),
    _ =>
      !kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.windows ||
              defaultTargetPlatform == TargetPlatform.macOS),
  };

  Future<bool> installed() async {
    if (!supported) return false;
    return switch (this) {
      RuntimeExtension.jvm => JvmRuntime.instance.installed(),
      RuntimeExtension.guard => ArmBridgeRuntime.instance.installed(),
      RuntimeExtension.python => PyRuntime.instance.installed(),
    };
  }

  bool get installing => switch (this) {
    RuntimeExtension.jvm => JvmRuntime.instance.installing,
    RuntimeExtension.guard => ArmBridgeRuntime.instance.installing,
    RuntimeExtension.python => PyRuntime.instance.installing,
  };

  /// 从随包运行时完成本地准备。内部仍保留损坏包/旧包的下载兜底，
  /// 但正常发布包不会访问网络，也不会再要求用户手动点“下载”。
  Future<void> ensureReady() async {
    switch (this) {
      case RuntimeExtension.jvm:
        await JvmRuntime.instance.ensureInstalled();
      case RuntimeExtension.guard:
        await ArmBridgeRuntime.instance.ensureInstalled();
      case RuntimeExtension.python:
        await PyRuntime.instance.ensureInstalled();
    }
  }
}

/// 弹窗结果：调用方据此决定提示文案。
enum RuntimePromptResult { ready, preparing, unavailable }

extension RuntimePromptResultMessage on RuntimePromptResult {
  String messageFor(RuntimeExtension kind) => switch (this) {
    RuntimePromptResult.ready => '',
    RuntimePromptResult.preparing => '正在准备${kind.title}，完成后重试即可',
    RuntimePromptResult.unavailable =>
      defaultTargetPlatform == TargetPlatform.android &&
              kind == RuntimeExtension.python
          ? 'Python 运行时随 APK 内置，请重新安装应用后重试'
          : '${kind.title}随包内置，但初始化失败，请重新安装应用后重试',
  };
}

/// 运行时就绪检查：Windows / macOS 直接准备随包组件，不再弹下载确认框。
class RuntimeInstallPrompt {
  RuntimeInstallPrompt._();

  static final instance = RuntimeInstallPrompt._();

  Future<RuntimePromptResult> ensure(RuntimeExtension kind) async {
    if (await kind.installed()) return RuntimePromptResult.ready;
    if (!kind.supported) return RuntimePromptResult.unavailable;
    if (kind.installing) return RuntimePromptResult.preparing;
    if (defaultTargetPlatform != TargetPlatform.windows &&
        defaultTargetPlatform != TargetPlatform.macOS) {
      return RuntimePromptResult.unavailable;
    }
    try {
      await kind.ensureReady();
      return RuntimePromptResult.ready;
    } catch (e, s) {
      AppLog.e('runtime', '随包运行时准备失败：${kind.title}', e, s);
      return RuntimePromptResult.unavailable;
    }
  }
}
