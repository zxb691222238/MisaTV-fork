import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/core/app_version.dart';

void main() {
  test('应用版本号与 pubspec 保持一致', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(
      r'^version:\s*([^+\s]+)\+\d+\s*$',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml 缺少 version: x.y.z+n');
    expect(kAppVersion, match!.group(1));
  });
}
