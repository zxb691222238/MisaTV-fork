/// DEX 字符串常量预修补：把超过 class 文件 UTF8 常量上限的字符串换成短占位符。
///
/// 为什么要这一步：DEX 的 `string_data_item` 没有长度上限，而 class 文件常量池的
/// `CONSTANT_Utf8` 硬上限是 65535 字节。dex2jar（ASM）遇到超限常量会抛
/// `IllegalArgumentException: UTF8 string too large`，并把**常量池已损坏**的 class
/// 写进产物 —— 该 class 一被加载就是 `ClassFormatError`，而它常在蜘蛛的共用环境
/// 初始化阶段被引用，于是同一份 jar 下**所有**源一起挂掉（实测：78 个源全灭）。
///
/// 做法：原地把超限的 `string_data_item` 数据区改写成一个短占位符，尾部填 0。
/// **文件大小、string_data_item 起始偏移、uleb128 的字节宽度全部不变**，因此不需要
/// 重排 map / 后续任何表项；改完重算 signature(SHA-1) 与 checksum(Adler-32)。
/// 完整内容由调用方写进 sidecar，转换完成后交给 `BigStrRepair` 用
/// `StringBuilder` 分片拼回（同样绕开 65535 上限）。
///
/// 纯逻辑、无 IO，便于单测。
library;

import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// class 文件 `CONSTANT_Utf8` 的字节长度硬上限。
const int kDexUtf8Limit = 65535;

/// 占位符前缀。够独特，不会与真实字符串常量撞车。
const String kDexBigStringPrefix = r'__KNIEPHOS_BIGSTR_';

/// 一次修补命中：占位符 → 完整字符串。
class DexBigStringHit {
  const DexBigStringHit(this.placeholder, this.value, this.utf16Size);
  final String placeholder;
  final String value;

  /// 原字符串在 DEX 里声明的 UTF-16 码元数（uleb128 的值）。
  final int utf16Size;
}

/// DEX 预修补结果。
class DexBigStringPatch {
  const DexBigStringPatch(this.bytes, this.hits);

  /// 修补后的 DEX 字节；未命中时与输入完全相同。
  final Uint8List bytes;

  /// 命中的超限字符串。
  final List<DexBigStringHit> hits;

  bool get patched => hits.isNotEmpty;
}

/// 修补后的 DEX 是否可安全交给 dex2jar（未修补时一律 true）。
bool isDexPatchable(Uint8List dex) {
  if (dex.length < 0x70) return false;
  // magic: "dex\n"
  if (dex[0] != 0x64 || dex[1] != 0x65 || dex[2] != 0x78 || dex[3] != 0x0a) {
    return false;
  }
  final endian = _u32(dex, 0x28);
  return endian == 0x12345678 || endian == 0x78563412;
}

/// 原地修补 DEX：把 UTF-8 编码长度 > [limit] 的字符串常量换成占位符。
///
/// [startIndex] 用于跨多个 `classes*.dex` 时让占位符序号不重复。
/// 非 DEX / 解析失败时原样返回（hits 为空），调用方应继续按普通源处理。
DexBigStringPatch patchDexBigStrings(
  Uint8List dex, {
  int startIndex = 0,
  int limit = kDexUtf8Limit,
}) {
  final hits = <DexBigStringHit>[];
  if (!isDexPatchable(dex)) return DexBigStringPatch(dex, hits);

  final little = _u32(dex, 0x28) == 0x12345678;
  final stringIdsSize = _u32(dex, 0x38, little);
  final stringIdsOff = _u32(dex, 0x3c, little);
  if (stringIdsSize == 0 ||
      stringIdsOff == 0 ||
      stringIdsOff + stringIdsSize * 4 > dex.length) {
    return DexBigStringPatch(dex, hits);
  }

  final out = Uint8List.fromList(dex);
  var seq = startIndex;
  for (var i = 0; i < stringIdsSize; i++) {
    final dataOff = _u32(out, stringIdsOff + i * 4, little);
    if (dataOff <= 0 || dataOff >= out.length) continue;
    final uleb = _readUleb(out, dataOff);
    if (uleb == null) continue;
    final bodyOff = uleb.next;
    final end = _findNul(out, bodyOff);
    if (end < 0) continue;
    final byteLen = end - bodyOff;
    if (byteLen <= limit) continue;

    final placeholder = '$kDexBigStringPrefix${seq}_';
    seq++;
    // 占位符必须比原数据区短，否则会覆盖下一个 item。
    if (placeholder.length >= byteLen) continue;
    final full = _decodeMutf8(out, bodyOff, end);

    // uleb128 按**原宽度**写回（高位补 continuation 位），保持 item 长度不变。
    _writeUlebPadded(out, dataOff, uleb.width, placeholder.length);
    for (var k = 0; k < placeholder.length; k++) {
      out[bodyOff + k] = placeholder.codeUnitAt(k) & 0xff;
    }
    for (var k = bodyOff + placeholder.length; k <= end; k++) {
      out[k] = 0;
    }
    hits.add(DexBigStringHit(placeholder, full, uleb.value));
  }

  if (hits.isEmpty) return DexBigStringPatch(dex, hits);
  _refreshSignature(out, little);
  return DexBigStringPatch(out, hits);
}

/// sidecar 编码：占位符与完整串都按 UTF-16 码元写。
///
/// 不用 UTF-8 字节：MUTF-8（DEX 用）与标准 UTF-8 对 U+0000 / 代理对的编码不同，
/// 走码元可保证 Java 侧还原出的 String 与 DEX 里完全一致。
Uint8List encodeBigStringSidecar(List<DexBigStringHit> hits) {
  var size = 4;
  for (final h in hits) {
    size += 4 + h.placeholder.length * 2 + 4 + h.value.length * 2;
  }
  final out = Uint8List(size);
  final view = ByteData.sublistView(out);
  var at = 0;
  view.setUint32(at, hits.length);
  at += 4;
  for (final h in hits) {
    at = _writeChars(view, at, h.placeholder);
    at = _writeChars(view, at, h.value);
  }
  return out;
}

int _writeChars(ByteData view, int at, String s) {
  view.setUint32(at, s.length);
  at += 4;
  for (var i = 0; i < s.length; i++) {
    view.setUint16(at, s.codeUnitAt(i));
    at += 2;
  }
  return at;
}

class _Uleb {
  const _Uleb(this.value, this.next, this.width);
  final int value;
  final int next;
  final int width;
}

_Uleb? _readUleb(Uint8List b, int offset) {
  var result = 0;
  var shift = 0;
  var o = offset;
  while (true) {
    if (o >= b.length || shift > 28) return null;
    final byte = b[o];
    o++;
    result |= (byte & 0x7f) << shift;
    if ((byte & 0x80) == 0) break;
    shift += 7;
  }
  return _Uleb(result, o, o - offset);
}

/// 按固定 [width] 字节写 uleb128（允许非最短形式，解析器只看 continuation 位）。
void _writeUlebPadded(Uint8List b, int at, int width, int value) {
  var v = value;
  for (var i = 0; i < width; i++) {
    var byte = v & 0x7f;
    v >>= 7;
    if (i != width - 1) byte |= 0x80;
    b[at + i] = byte;
  }
}

int _findNul(Uint8List b, int from) {
  for (var i = from; i < b.length; i++) {
    if (b[i] == 0) return i;
  }
  return -1;
}

/// MUTF-8 解码：BMP 外字符在 DEX 里是两个 3 字节代理项，按码元逐个还原。
String _decodeMutf8(Uint8List b, int start, int end) {
  final units = <int>[];
  var i = start;
  while (i < end) {
    final c = b[i];
    if (c < 0x80) {
      units.add(c);
      i += 1;
    } else if ((c & 0xe0) == 0xc0 && i + 1 < end) {
      units.add(((c & 0x1f) << 6) | (b[i + 1] & 0x3f));
      i += 2;
    } else if ((c & 0xf0) == 0xe0 && i + 2 < end) {
      units.add(
        ((c & 0x0f) << 12) | ((b[i + 1] & 0x3f) << 6) | (b[i + 2] & 0x3f),
      );
      i += 3;
    } else {
      // 非法序列：按单字节跳过，避免死循环。
      units.add(0xfffd);
      i += 1;
    }
  }
  return String.fromCharCodes(units);
}

int _u32(Uint8List b, int at, [bool little = true]) {
  final view = ByteData.sublistView(b, at, at + 4);
  return little
      ? view.getUint32(0, Endian.little)
      : view.getUint32(0, Endian.big);
}

/// 重算 DEX 的 signature（offset 32 起的 SHA-1）与 checksum（offset 12 起的 Adler-32）。
void _refreshSignature(Uint8List b, bool little) {
  final fileSize = _u32(b, 0x20, little);
  final end = fileSize > 0 && fileSize <= b.length ? fileSize : b.length;
  if (end <= 32) return;
  final sig = crypto.sha1.convert(b.sublist(32, end)).bytes;
  b.setRange(12, 32, sig);
  final sum = _adler32(b, 12, end);
  final view = ByteData.sublistView(b, 8, 12);
  view.setUint32(0, sum, little ? Endian.little : Endian.big);
}

int _adler32(Uint8List b, int start, int end) {
  const mod = 65521;
  var a = 1;
  var s = 0;
  var i = start;
  while (i < end) {
    final chunk = end - i < 5552 ? end - i : 5552;
    for (var k = 0; k < chunk; k++) {
      a += b[i + k];
      s += a;
    }
    a %= mod;
    s %= mod;
    i += chunk;
  }
  return ((s << 16) | a) & 0xffffffff;
}

/// 判断 dex2jar 的失败是否就是「超限字符串常量」这一类。
///
/// 命中后调用方应改走「预修补 DEX → 转换 → BigStrRepair 还原」而不是直接报错，
/// 否则整份 jar 下所有源都会因为一个常量而全灭。
bool looksLikeOversizedStringFailure(String message) =>
    message.contains('UTF8 string too large') ||
    message.contains('Unknown constant tag') ||
    message.contains('ClassFormatError');

/// 供日志展示：把超限字符串的规模说清楚。
String describeBigStringHits(List<DexBigStringHit> hits) {
  if (hits.isEmpty) return '';
  final parts = hits
      .map((h) => '${h.utf16Size} 字符 → 占位符 ${h.placeholder}')
      .join('；');
  return 'DEX 超限字符串常量 ${hits.length} 个（$parts）';
}

/// 占位符是否出现在转换产物的报错里（用于判断「修补后仍失败」）。
bool mentionsPlaceholder(String message) =>
    message.contains(kDexBigStringPrefix);

/// 便于单测的便捷入口：解码一段 MUTF-8。
String decodeMutf8ForTest(Uint8List b, int start, int end) =>
    _decodeMutf8(b, start, end);

/// 便于单测的便捷入口：按固定宽度写 uleb128。
void writeUlebPaddedForTest(Uint8List b, int at, int width, int value) =>
    _writeUlebPadded(b, at, width, value);

/// 便于单测的便捷入口：读 uleb128。
int? readUlebForTest(Uint8List b, int at) => _readUleb(b, at)?.value;

/// 便于单测的便捷入口：Adler-32。
int adler32ForTest(Uint8List b, int start, int end) => _adler32(b, start, end);
