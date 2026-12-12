// UC 网盘「免登录（游客态）」直链解析。
//
// 与 [resolveUcDirect] 的账号链路并列：账号链路必须带已登录 Cookie，
// 这里全程不带 Cookie、不转存、不写用户网盘。链路（游客三步）：
//   1. POST /share/sharepage/token   { pwd_id, passcode } → data.stoken
//   2. GET  /share/sharepage/detail  递归列目录 → fid / share_fid_token
//   3. POST /file/download?pr=UCBrowser&fr=wechat
//                                    { fids, fids_token, pwd_id, stoken } → download_url
//
// ★ 与账号链路的两处关键差异：
//   · 直链走**微信端入口**（`fr=wechat`），字段名是 `fids_token`（账号链路用
//     `fid_token_list`）；失败再退回 `fr=pc`，两种字段名都试。
//   · 播放直链**不能带 Cookie**，UA 必须是 UC 客户端（浏览器 UA 会被判非法）。
import 'dart:async';
import 'dart:convert';

import 'drive_descriptor.dart';
import 'drive_guest.dart';
import 'uc_native.dart' show UcShareRef, extractUcShare;

const _api = 'https://pc-api.uc.cn/1/clouddrive';
const _query = 'pr=UCBrowser&fr=pc';
const _wechatQuery = 'pr=UCBrowser&fr=wechat';
const _referer = 'https://drive.uc.cn';
const _accept = 'application/json, text/plain, */*';

const _pageSize = 100;
const _maxPages = 10;
const _maxTotalPages = 60;

/// 播放直链必须用的请求头：UC 客户端 UA + Referer，**不带 Cookie**。
const _playHeaders = <String, String>{
  'User-Agent': guestClientUa,
  'Referer': 'https://drive.uc.cn/',
  'Accept': '*/*',
  'Accept-Encoding': 'identity',
};

/// FTY 系复合集地址 `<name>__<fid>+<pwdId>+<share_fid_token>`。
///
/// [extractUcShare] 只取 fid / pwdId / name，这里额外把第 4 段的
/// `share_fid_token` 拿出来：有了它就不必列整棵目录。
final _compoundRe = RegExp(
  r'^(.*?)__([0-9a-f]{32})\+([0-9a-z]{10,32})\+([0-9a-f]{32})$',
  caseSensitive: false,
);

/// 直链接口的尝试顺序：(query, 字段名)。
const _downloadAttempts = <(String query, String tokenField)>[
  (_wechatQuery, 'fids_token'),
  (_query, 'fids_token'),
  (_wechatQuery, 'fid_token_list'),
  (_query, 'fid_token_list'),
];

final _chain = GuestChain();

/// 把 UC 分享解析为可播直链（全局串行；游客态、不转存）。
///
/// [transport] 仅供单测注入；[validate] 关掉后跳过 Range 探针（单测用）。
Future<NativeDriveLink> resolveUcGuest(
  String text, {
  String flag = '',
  String episodeName = '',
  GuestTransport? transport,
  bool validate = true,
}) {
  final send = transport ?? defaultGuestTransport;
  return _chain.run(() async {
    try {
      return await _resolveInner(
        text,
        flag: flag,
        episodeName: episodeName,
        send: send,
        validate: validate,
      );
    } catch (e) {
      return guestFailed('UC 免登录请求失败（${guestBriefError(e)}）');
    }
  });
}

Future<NativeDriveLink> _resolveInner(
  String text, {
  required String flag,
  required String episodeName,
  required GuestTransport send,
  required bool validate,
}) async {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return guestFailed('播放地址为空');
  final ref = extractUcShare(trimmed, flag: flag);
  if (ref == null) return guestFailed('未识别 UC 分享');
  if (ref.pwdId.trim().isEmpty) return guestFailed('分享 ID 为空');

  // 1) 游客 stoken。
  final stoken = await _shareToken(send, ref);
  if (stoken.isEmpty) return guestFailed('分享不可用（游客取 token 失败）');

  // 2) 定位目标文件：复合串自带 share_fid_token 时先直接试，失败再列目录。
  final compound = _compoundRe.firstMatch(trimmed);
  final compoundToken = compound == null ? '' : compound.group(4)!.trim();
  var fid = ref.fileId.trim();
  var fileToken = compoundToken;
  var fileName = ref.name.trim();
  var size = 0;

  var url = '';
  if (fid.isNotEmpty && fileToken.isNotEmpty) {
    url = await _download(send, ref.pwdId, stoken, fid, fileToken);
  }
  if (url.isEmpty) {
    final located = await _locateFile(
      send,
      ref: ref,
      stoken: stoken,
      preferName: episodeName.trim().isNotEmpty ? episodeName.trim() : fileName,
    );
    if (located == null) {
      return guestFailed('分享内未定位到目标文件（可能已失效或集数不匹配）');
    }
    fid = located.fid;
    fileToken = located.token;
    size = located.size;
    if (located.name.isNotEmpty) fileName = located.name;
    if (fileToken.isEmpty) {
      final label = fileName.isNotEmpty ? fileName : fid;
      return guestFailed('目标文件「${guestClip(label, 30)}」缺少分享令牌');
    }
    url = await _download(send, ref.pwdId, stoken, fid, fileToken);
  }
  if (url.isEmpty) return guestFailed('未取到免登录直链（接口拒绝或分享受限）');

  if (validate) {
    final invalid = await validateGuestMediaUrl(
      url,
      _playHeaders,
      expectedSize: size,
    );
    if (invalid != null) return guestFailed('免登录直链不可用（$invalid）');
  }
  return NativeDriveLink(ok: true, url: url, headers: _playHeaders);
}

Map<String, String> _apiHeaders() => <String, String>{
  'User-Agent': guestClientUa,
  'Referer': _referer,
  'Accept': _accept,
};

Future<String> _shareToken(GuestTransport send, UcShareRef ref) async {
  final res = await send(
    GuestRequest(
      uri: Uri.parse('$_api/share/sharepage/token?$_query'),
      method: 'POST',
      headers: <String, String>{
        ..._apiHeaders(),
        'Content-Type': 'application/json',
      },
      body: jsonEncode(<String, Object?>{
        'pwd_id': ref.pwdId,
        'passcode': ref.passcode,
      }),
    ),
  );
  if (!res.ok) return '';
  return guestStr(guestDig(res.json, <Object>['data', 'stoken']));
}

/// 列分享目录树并定位目标文件。
Future<GuestShareFile?> _locateFile(
  GuestTransport send, {
  required UcShareRef ref,
  required String stoken,
  required String preferName,
}) async {
  final queue = <(String fid, String token)>[('0', '')];
  final visited = <String>{};
  final all = <GuestShareFile>[];
  var pages = 0;
  outer:
  while (queue.isNotEmpty) {
    final (dir, dirToken) = queue.removeAt(0);
    if (!visited.add(dir)) continue;
    for (var page = 1; page <= _maxPages; page++) {
      if (pages >= _maxTotalPages) break outer;
      pages++;
      final res = await send(
        GuestRequest(
          uri: Uri.parse('$_api/share/sharepage/detail').replace(
            queryParameters: <String, String>{
              'pr': 'UCBrowser',
              'fr': 'pc',
              'pwd_id': ref.pwdId,
              'stoken': stoken,
              'pdir_fid': dir,
              'force': '0',
              '_fetch_total': '1',
              '_sort': 'file_type:asc,file_name:asc',
              'share_fid_token': dirToken,
              '_page': '$page',
              '_size': '$_pageSize',
            },
          ),
          headers: _apiHeaders(),
        ),
      );
      if (!res.ok) return null;
      final list = guestDig(res.json, <Object>['data', 'list']);
      if (list is! List || list.isEmpty) break;
      for (final raw in list) {
        if (raw is! Map) continue;
        final fid = guestStr(raw['fid']);
        if (fid.isEmpty) continue;
        final isDir = raw['dir'] == true || guestInt(raw['file_type']) == 0;
        if (isDir) {
          queue.add((fid, guestStr(raw['share_fid_token'])));
          continue;
        }
        all.add(
          GuestShareFile(
            fid: fid,
            token: guestStr(raw['share_fid_token']),
            name: guestStr(raw['file_name']),
            size: guestInt(raw['size']) ?? 0,
          ),
        );
      }
      if (list.length < _pageSize) break;
    }
  }
  return pickGuestShareFile(
    all,
    preferFid: ref.fileId.trim(),
    preferName: preferName,
  );
}

/// 直链：微信端入口优先，字段名与 query 逐个回退。
Future<String> _download(
  GuestTransport send,
  String pwdId,
  String stoken,
  String fid,
  String fidToken,
) async {
  for (final (query, tokenField) in _downloadAttempts) {
    final res = await send(
      GuestRequest(
        uri: Uri.parse('$_api/file/download?$query'),
        method: 'POST',
        headers: <String, String>{
          ..._apiHeaders(),
          'Content-Type': 'application/json',
        },
        body: jsonEncode(<String, Object?>{
          'fids': <String>[fid],
          tokenField: <String>[fidToken],
          'pwd_id': pwdId,
          'stoken': stoken,
          'speedup_session': '',
        }),
      ),
    );
    if (res.looksLikeHtml || !res.ok) continue;
    final data = res.json['data'];
    final item = (data is List && data.isNotEmpty ? data.first : data);
    final url = item is Map ? guestStr(item['download_url']) : '';
    if (url.startsWith('http')) return url;
  }
  return '';
}
