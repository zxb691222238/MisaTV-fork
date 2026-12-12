import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/jar_spider/dex_big_string.dart';

/// 构造一个最小的 DEX：只有 string_ids + string_data，不含 class_defs。
///
/// 真实 DEX 还要 map / type_ids 等表，但预修补只读 header 与 string_ids，
/// 其余表项不影响判定。
Uint8List _buildDex(List<String> strings, {bool little = true}) {
  final headerSize = 0x70;
  final stringIdsOff = headerSize;
  final dataOff = stringIdsOff + strings.length * 4;

  // 先算各 string_data_item 的偏移与字节。
  final items = <List<int>>[];
  for (final s in strings) {
    final units = s.codeUnits;
    final uleb = _uleb(units.length);
    final body = <int>[];
    for (final u in units) {
      body.addAll(_mutf8(u));
    }
    items.add([...uleb, ...body, 0]);
  }

  var total = dataOff;
  for (final it in items) {
    total += it.length;
  }
  final out = Uint8List(total);
  final view = ByteData.sublistView(out);
  // magic: "dex\n035\0"
  out.setRange(0, 8, utf8.encode('dex\n035\u0000'));
  view.setUint32(0x20, total, little ? Endian.little : Endian.big);
  view.setUint32(0x24, headerSize, little ? Endian.little : Endian.big);
  // endian_tag 按 DEX 规范固定是 0x12345678；小端 DEX 的字节序是 78 56 34 12。
  view.setUint32(0x28, 0x12345678, little ? Endian.little : Endian.big);
  view.setUint32(0x38, strings.length, little ? Endian.little : Endian.big);
  view.setUint32(0x3c, stringIdsOff, little ? Endian.little : Endian.big);

  var at = dataOff;
  for (var i = 0; i < items.length; i++) {
    view.setUint32(
      stringIdsOff + i * 4,
      at,
      little ? Endian.little : Endian.big,
    );
    out.setRange(at, at + items[i].length, items[i]);
    at += items[i].length;
  }
  return out;
}

List<int> _uleb(int v) {
  final out = <int>[];
  var value = v;
  do {
    var b = value & 0x7f;
    value >>= 7;
    if (value != 0) b |= 0x80;
    out.add(b);
  } while (value != 0);
  return out;
}

List<int> _mutf8(int unit) {
  if (unit < 0x80) return [unit];
  if (unit < 0x800) return [0xc0 | (unit >> 6), 0x80 | (unit & 0x3f)];
  return [
    0xe0 | (unit >> 12),
    0x80 | ((unit >> 6) & 0x3f),
    0x80 | (unit & 0x3f),
  ];
}

/// 读回 DEX 里第 [index] 个字符串（MUTF-8 解码）。
String _readString(Uint8List dex, int index) {
  final view = ByteData.sublistView(dex);
  final stringIdsOff = view.getUint32(0x3c, Endian.little);
  final dataOff = view.getUint32(stringIdsOff + index * 4, Endian.little);
  var at = dataOff;
  // 跳过 uleb128 的 utf16_size
  while (dex[at] & 0x80 != 0) {
    at++;
  }
  at++;
  var end = at;
  while (dex[end] != 0) {
    end++;
  }
  return decodeMutf8ForTest(dex, at, end);
}

void main() {
  group('patchDexBigStrings', () {
    test('没有超限字符串时原样返回', () {
      final dex = _buildDex(['hello', 'world']);
      final res = patchDexBigStrings(dex);
      expect(res.patched, isFalse);
      expect(res.hits, isEmpty);
      expect(identical(res.bytes, dex), isTrue);
    });

    test('超限字符串被换成占位符且文件大小不变', () {
      final big = 'A' * 70000;
      final dex = _buildDex(['small', big, 'tail']);
      final res = patchDexBigStrings(dex);

      expect(res.patched, isTrue);
      expect(res.hits.length, 1);
      expect(res.hits.first.value, big);
      expect(res.hits.first.utf16Size, 70000);
      // 文件大小必须不变：后续所有表项的偏移都靠它。
      expect(res.bytes.length, dex.length);
      // 占位符就位，且不再超限。
      final patched = _readString(res.bytes, 1);
      expect(patched, startsWith(kDexBigStringPrefix));
      expect(patched.length, lessThan(70000));
      // 其它字符串不受影响。
      expect(_readString(res.bytes, 0), 'small');
      expect(_readString(res.bytes, 2), 'tail');
    });

    test('非 DEX 输入原样返回', () {
      final junk = Uint8List.fromList(List<int>.filled(512, 7));
      final res = patchDexBigStrings(junk);
      expect(res.patched, isFalse);
      expect(identical(res.bytes, junk), isTrue);
    });

    test('恰好等于上限的字符串不修补', () {
      final dex = _buildDex(['B' * kDexUtf8Limit]);
      final res = patchDexBigStrings(dex);
      expect(res.patched, isFalse);
    });

    test('startIndex 让占位符序号不重复', () {
      final big = 'C' * 70000;
      final a = patchDexBigStrings(_buildDex([big]), startIndex: 0);
      final b = patchDexBigStrings(_buildDex([big]), startIndex: 1);
      expect(a.hits.first.placeholder, isNot(b.hits.first.placeholder));
    });

    test('大端 DEX 也能修补', () {
      final big = 'D' * 70000;
      final dex = _buildDex([big], little: false);
      final res = patchDexBigStrings(dex);
      expect(res.patched, isTrue);
      expect(res.hits.first.value, big);
    });

    test('修补后 signature 与 checksum 被重算', () {
      final big = 'E' * 70000;
      final dex = _buildDex([big]);
      final res = patchDexBigStrings(dex);
      final before = dex.sublist(8, 32);
      final after = res.bytes.sublist(8, 32);
      expect(after, isNot(equals(before)));
      // checksum 覆盖 offset 12 起的内容，必须与新内容自洽。
      final view = ByteData.sublistView(res.bytes);
      final stored = view.getUint32(8, Endian.little);
      expect(stored, adler32ForTest(res.bytes, 12, res.bytes.length));
    });
  });

  group('MUTF-8 与 uleb128', () {
    test('MUTF-8 解码覆盖 1/2/3 字节', () {
      final bytes = Uint8List.fromList([
        0x41, // A
        0xc3, 0xa9, // é
        0xe4, 0xb8, 0xad, // 中
      ]);
      expect(decodeMutf8ForTest(bytes, 0, bytes.length), 'Aé中');
    });

    test('固定宽度 uleb 可被读回', () {
      final b = Uint8List(4);
      writeUlebPaddedForTest(b, 0, 3, 65535);
      expect(readUlebForTest(b, 0), 65535);
      // 宽度不变：占 3 字节。
      expect(b[0] & 0x80, isNot(0));
      expect(b[2] & 0x80, 0);
    });
  });

  group('sidecar', () {
    test('编码后可无损读回占位符与完整串', () {
      final hits = [
        DexBigStringHit('__KNIEPHOS_BIGSTR_0_', 'x' * 70000, 70000),
        DexBigStringHit('__KNIEPHOS_BIGSTR_1_', '中文内容', 4),
      ];
      final bytes = encodeBigStringSidecar(hits);
      final view = ByteData.sublistView(bytes);
      var at = 0;
      expect(view.getUint32(at), 2);
      at += 4;
      for (final h in hits) {
        for (final expected in [h.placeholder, h.value]) {
          final len = view.getUint32(at);
          at += 4;
          final units = <int>[];
          for (var i = 0; i < len; i++) {
            units.add(view.getUint16(at));
            at += 2;
          }
          expect(String.fromCharCodes(units), expected);
        }
      }
      expect(at, bytes.length);
    });
  });

  group('失败判定', () {
    test('识别 dex2jar 超限常量报错', () {
      expect(looksLikeOversizedStringFailure('UTF8 string too large'), isTrue);
      expect(
        looksLikeOversizedStringFailure(
          'Unknown constant tag 108 in class file',
        ),
        isTrue,
      );
      expect(looksLikeOversizedStringFailure('OutOfMemoryError'), isFalse);
    });

    test('describeBigStringHits 说明规模', () {
      final text = describeBigStringHits([
        DexBigStringHit('__KNIEPHOS_BIGSTR_0_', 'y' * 10, 109248),
      ]);
      expect(text, contains('109248'));
      expect(text, contains('__KNIEPHOS_BIGSTR_0_'));
    });
  });
}
