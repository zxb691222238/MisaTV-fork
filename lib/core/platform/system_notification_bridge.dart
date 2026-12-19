// 平台通知桥：Windows 用托盘气泡（原生），其它平台明确返回不支持。
//
// 模块只负责“真实投递”与点击事件；权限、去重、静默时段与内容权限由调用方
// （B 的提醒引擎）判断。投递失败必须返回 false，不能把“已保存事件”当成功。
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

class SystemNotificationBridge {
  SystemNotificationBridge._();

  static const MethodChannel _channel = MethodChannel('misatv/notifications');
  static final StreamController<String> _clicks =
      StreamController<String>.broadcast();
  static bool _bound = false;

  /// 通知点击事件（回传通知 id）；只绑定一次。
  static Stream<String> get clicks {
    _bind();
    return _clicks.stream;
  }

  static void _bind() {
    if (_bound) return;
    _bound = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'clicked') {
        _clicks.add(call.arguments?.toString() ?? '');
      }
      return null;
    });
  }

  static bool get supported => Platform.isWindows;

  static Future<bool> requestPermission() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('permission') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> supportsBackground() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('supportsBackground') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 真实展示一条系统通知；只有平台确认显示后才返回 true。
  static Future<bool> show({
    required String id,
    required String title,
    required String body,
  }) async {
    if (!supported) return false;
    _bind();
    try {
      return await _channel.invokeMethod<bool>('show', <String, String>{
            'id': id,
            'title': title,
            'body': body,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> cancelAll() async {
    if (!supported) return;
    _bind();
    try {
      await _channel.invokeMethod<void>('cancelAll');
    } catch (_) {}
  }

  /// 取消指定通知；Windows 托盘同一时刻只有一个气泡，取消即移除托盘图标。
  static Future<void> cancel(Iterable<String> ids) async {
    if (!supported) return;
    _bind();
    try {
      await _channel.invokeMethod<void>('cancel', <String, Object>{
        'ids': ids.toList(growable: false),
      });
    } catch (_) {}
  }
}
