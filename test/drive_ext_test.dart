import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/drive/drive_ext.dart';

void main() {
  group('alistLoginOrigin', () {
    test('忽略全局配置并识别同站点的多个驱动', () {
      final ext = jsonEncode([
        {'type': 'global', 'syncWatch': true},
        {'server': 'https://alist.example/library'},
        {'server': 'https://alist.example:443/series'},
      ]);
      expect(alistLoginOrigin(ext), 'https://alist.example');
    });

    test('全局配置不掩盖无效或多站点的驱动', () {
      for (final drives in [
        [],
        [
          {'name': 'missing server'},
        ],
        [
          {'server': 'https://alist.example'},
          {'server': 'https://another.example'},
        ],
      ]) {
        expect(
          alistLoginOrigin(
            jsonEncode([
              {'type': 'global'},
              ...drives,
            ]),
          ),
          isNull,
        );
      }
    });
  });

  group('enrichSpiderExt', () {
    test('注入 provider 键（含 115 / bili）', () {
      final out = enrichSpiderExt(jsonEncode({'n': '哔哩合集'}), const {
        '115': 'UID=1',
        'bili': 'SESSDATA=x',
      });
      final decoded = jsonDecode(out) as Map;
      expect(decoded['n'], '哔哩合集');
      expect(decoded['115'], 'UID=1');
      expect(decoded['bili'], 'SESSDATA=x');
    });

    test('空 Cookie 不写入，避免把 ext 里的原值覆盖成空串', () {
      final out = enrichSpiderExt(jsonEncode({'quark': 'keep-me'}), const {
        'quark': '  ',
        'bili': '',
      });
      final decoded = jsonDecode(out) as Map;
      expect(decoded['quark'], 'keep-me');
      expect(decoded.containsKey('bili'), isFalse);
    });

    test('非 JSON ext 原样返回', () {
      expect(enrichSpiderExt('not json', const {'115': 'x'}), 'not json');
      expect(enrichSpiderExt('', const {'115': 'x'}), '');
    });
  });
}
