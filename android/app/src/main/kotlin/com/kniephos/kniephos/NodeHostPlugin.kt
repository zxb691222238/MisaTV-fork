package com.kniephos.kniephos

import android.content.Context
import android.os.Build
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 普通 Android 版 Node 猫源运行库定位。
 *
 * Dart 仍通过 Process.start + stdio NDJSON 调用猫源，不在这里加载 Node：
 * Node 只能初始化一次，独立进程也便于超时回收和避免 V8 与 Flutter 引擎争资源。
 *
 * 可执行文件来自签名 APK 的 jniLibs，由系统解压到 nativeLibraryDir。
 * Android 10+ 会禁止 exec 应用 data 目录中的文件，因此不能把 Node 下载到
 * files/ 再 chmod；这里缺文件时只能提示更新或重装 APK。
 */
class NodeHostPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "com.kniephos.kniephos/node"
        const val NODE_VERSION = "24.22.1"
        private const val MIN_SDK = 29
        private const val LAUNCHER = "libnode_launcher.so"
        private const val NODE_LIBRARY = "libnode.so"
        private const val CXX_LIBRARY = "libc++_shared.so"
    }

    private var appContext: Context? = null
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        appContext = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "nodeRuntime") {
            result.notImplemented()
            return
        }
        val context = appContext
        if (context == null) {
            result.error("NODE_UNAVAILABLE", "Node 宿主尚未初始化", null)
            return
        }
        if (Build.VERSION.SDK_INT < MIN_SDK) {
            result.error(
                "NODE_UNSUPPORTED_ANDROID",
                "网络猫源需要 Android 10 或更高版本",
                null,
            )
            return
        }
        if (!Build.SUPPORTED_ABIS.contains("arm64-v8a")) {
            result.error(
                "NODE_UNSUPPORTED_ABI",
                "当前 APK 的 Node 猫源运行时仅支持 ARM64 设备",
                null,
            )
            return
        }

        val nativeDir = File(context.applicationInfo.nativeLibraryDir)
        val launcher = File(nativeDir, LAUNCHER)
        val missing = listOf(LAUNCHER, NODE_LIBRARY, CXX_LIBRARY).filter { name ->
            !File(nativeDir, name).isFile
        }
        if (missing.isNotEmpty() || !launcher.canExecute()) {
            // full APK 应内置这三个文件；TV 包按设计不包含 Node 猫源运行时。
            result.error(
                "NODE_UNAVAILABLE",
                "APK 缺少 Node 猫源运行库，请更新或重装普通安卓版",
                null,
            )
            return
        }

        result.success(
            mapOf(
                "executable" to launcher.absolutePath,
                "libraryDir" to nativeDir.absolutePath,
                "abi" to "arm64-v8a",
                "version" to NODE_VERSION,
            ),
        )
    }
}
