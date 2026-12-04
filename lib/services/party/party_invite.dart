import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart';

import 'syncplay_endpoint.dart';

/// 一起看邀请码：把「服务器 + 房间名」打包成只有 MisaTV 能读的密文。
///
/// 格式：`MISAPARTY1.` + base64url(版本(1) + IV(16) + AES-256-CBC/PKCS7 密文 +
/// HMAC-SHA256 前 12 字节)。
///
/// **安全边界**：密钥随客户端分发，目标是让普通用户看不出内容、手改后校验
/// 失败，不是对抗逆向工程 —— 拿到客户端的人总能提取密钥。因此不要把任何
/// 机密信息放进邀请码。房间本身也没有密码，邀请码只是「省去手填服务器和
/// 房间名」的便利封装。
class PartyInvite {
  const PartyInvite({required this.endPoint, required this.room});

  /// 服务器地址，`host:port`。
  final String endPoint;

  /// 房间名。
  final String room;
}

const String partyInvitePrefix = 'MISAPARTY1.';

const int _version = 1;
const int _ivLength = 16;
const int _tagLength = 12;
const int _blockSize = 16;
const int _maxRoomLength = 64;
const int _maxEndPointLength = 255;

/// 密钥固定随包分发：见类注释里的安全边界说明。
final Uint8List _encKey = Uint8List.fromList(
  crypto.sha256.convert(utf8.encode('kniephos.party.invite.v1.enc')).bytes,
);
final crypto.Hmac _mac = crypto.Hmac(
  crypto.sha256,
  utf8.encode('kniephos.party.invite.v1.mac'),
);

/// 生成邀请码。服务器或房间名为空时返回空串（界面不应展示空邀请码）。
String createPartyInvite({required String endPoint, required String room}) {
  final server = endPoint.trim();
  final roomName = room.trim();
  if (server.isEmpty || roomName.isEmpty) return '';

  final payload = utf8.encode(jsonEncode({'s': server, 'r': roomName}));
  final iv = _randomBytes(_ivLength);
  final cipher = CBCBlockCipher(AESEngine())
    ..init(true, ParametersWithIV(KeyParameter(_encKey), iv));
  final padded = _pkcs7Pad(payload, _blockSize);
  final encrypted = Uint8List(padded.length);
  for (var offset = 0; offset < padded.length; offset += _blockSize) {
    cipher.processBlock(padded, offset, encrypted, offset);
  }

  final body = Uint8List(1 + _ivLength + encrypted.length);
  body[0] = _version;
  body.setRange(1, 1 + _ivLength, iv);
  body.setRange(1 + _ivLength, body.length, encrypted);
  final tag = _mac.convert(body).bytes;
  final full = Uint8List(body.length + _tagLength)
    ..setRange(0, body.length, body)
    ..setRange(body.length, body.length + _tagLength, tag);
  return '$partyInvitePrefix${base64Url.encode(full).replaceAll('=', '')}';
}

/// 解析邀请码；格式、版本、校验或内容任一不符都返回 null。
PartyInvite? parsePartyInvite(String input) {
  var text = input.trim().replaceAll(RegExp(r'\s+'), '');
  if (!text.startsWith(partyInvitePrefix)) return null;
  text = text.substring(partyInvitePrefix.length);
  if (text.isEmpty) return null;

  final padding = (4 - text.length % 4) % 4;
  final Uint8List bytes;
  try {
    bytes = base64Url.decode(text + '=' * padding);
  } catch (_) {
    return null;
  }
  if (bytes.length < 1 + _ivLength + _blockSize + _tagLength) return null;
  if (bytes[0] != _version) return null;

  final body = Uint8List.sublistView(bytes, 0, bytes.length - _tagLength);
  final tag = Uint8List.sublistView(bytes, bytes.length - _tagLength);
  final expected = _mac.convert(body).bytes;
  var matched = true;
  for (var i = 0; i < _tagLength; i++) {
    if (tag[i] != expected[i]) matched = false;
  }
  if (!matched) return null;

  final iv = Uint8List.sublistView(bytes, 1, 1 + _ivLength);
  final encrypted = Uint8List.sublistView(
    bytes,
    1 + _ivLength,
    bytes.length - _tagLength,
  );
  if (encrypted.isEmpty || encrypted.length % _blockSize != 0) return null;

  try {
    final cipher = CBCBlockCipher(AESEngine())
      ..init(false, ParametersWithIV(KeyParameter(_encKey), iv));
    final decrypted = Uint8List(encrypted.length);
    for (var offset = 0; offset < encrypted.length; offset += _blockSize) {
      cipher.processBlock(encrypted, offset, decrypted, offset);
    }
    final plain = _pkcs7Unpad(decrypted);
    if (plain == null) return null;
    final decoded = jsonDecode(utf8.decode(plain));
    if (decoded is! Map) return null;
    final server = decoded['s'];
    final room = decoded['r'];
    if (server is! String || room is! String) return null;
    final parsed = parseSyncPlayEndpoint(server);
    final roomName = room.trim();
    if (parsed == null) return null;
    if (roomName.isEmpty || roomName.length > _maxRoomLength) return null;
    if (server.trim().length > _maxEndPointLength) return null;
    return PartyInvite(endPoint: parsed.label, room: roomName);
  } catch (_) {
    return null;
  }
}

Uint8List _randomBytes(int length) {
  final random = Random.secure();
  return Uint8List.fromList(
    List<int>.generate(length, (_) => random.nextInt(256)),
  );
}

Uint8List _pkcs7Pad(Uint8List data, int blockSize) {
  final pad = blockSize - data.length % blockSize;
  final out = Uint8List(data.length + pad)..setRange(0, data.length, data);
  out.fillRange(data.length, out.length, pad);
  return out;
}

Uint8List? _pkcs7Unpad(Uint8List data) {
  if (data.isEmpty) return null;
  final pad = data.last;
  if (pad < 1 || pad > _blockSize || pad > data.length) return null;
  for (var i = data.length - pad; i < data.length; i++) {
    if (data[i] != pad) return null;
  }
  return Uint8List.sublistView(data, 0, data.length - pad);
}
