// MISA-06-01 B：证据生成入口（默认不写文件；设置 MISA_EVIDENCE=1 时运行）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'tv_assist_evidence.dart';

void main() {
  test('脱敏配对服务证据生成器', () async {
    if (Platform.environment['MISA_EVIDENCE'] != '1') return;
    await generateTvAssistEvidence();
  });
}
