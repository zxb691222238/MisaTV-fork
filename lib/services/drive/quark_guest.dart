// 夸克网盘「免登录（游客态）」直链解析。
//
// 与 [resolveQuarkDirect] 的账号链路并列：账号链路必须带已登录 Cookie，
// 这里全程不带 Cookie、不转存、不写用户网盘。链路（游客三步）：
//   1. POST /share/sharepage/token          { pwd_id, passcode } → data.stoken
//   2. GET  /share/sharepage/detail         递归列目录 → fid / share_fid_token
//   3. GET  share/sharepage/rich_text/preview（h5 入口）→ data.download_url
//      失败再试 share/sharepage/video/preview 的三组入口。
//
// ★ 与账号链路的两处关键差异（实测踩坑）：
//   · 直链走的是 `drive.quark.cn` 的 rich_text/preview，不是 `/file/download`
//     —— 后者在游客身份下一律 400 code=23018「download file size limit」。
//   · 播放直链**不能带 Cookie、也不能带 Referer**，否则 CDN 403。
import 'dart:async';
import 'dart:convert';

import 'drive_descriptor.dart';
import 'drive_guest.dart';
import 'quark_native.dart' show QuarkShareRef, extractQuarkShare;

const _api = 'https://drive-pc.quark.cn/1/clouddrive';
const _query = 'pr=ucpro&fr=pc';
const _richPreview =
    'https://drive.quark.cn/1/clouddrive/share/sharepage/rich_text/preview';
const _referer = 'https://pan.quark.cn/';
const _accept = 'application/json, text/plain, */*';

const _pageSize = 50;
const _maxPages = 10;

/// 整个分享最多列多少页（含所有子目录），超出就用手上已列到的文件匹配。
const _maxTotalPages = 60;

/// 转码预览的三组入口（h5 入口对游客最宽松）。
const _videoAttempts = <(String base, String fr, String site)>[
  ('https://drive.quark.cn/1/clouddrive', 'h5', 'https://vt.quark.cn'),
  ('https://drive.quark.cn/1/clouddrive', 'pc', 'https://pan.quark.cn'),
  ('https://drive-h.quark.cn/1/clouddrive', 'h5', 'https://pan.quark.cn'),
];

/// 播放直链必须用的请求头：游客 UA，**不带 Cookie / Referer**。
const _playHeaders = <String, String>{
  'User-Agent': guestBrowserUa,
  'Accept': '*/*',
  'Accept-Encoding': 'identity',
};

final _chain = GuestChain();

/// 把夸克分享解析为可播直链（全局串行；游客态、不转存）。
///
/// [transport] 仅供单测注入；[validate] 关掉后跳过 Range 探针（单测用）。
Future<NativeDriveLink> resolveQuarkGuest(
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
      return guestFailed('夸克免登录请求失败（${guestBriefError(e)}）');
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
  final ref = extractQuarkShare(trimmed, flag: flag);
  if (ref == null) return guestFailed('未识别夸克分享');
  if (ref.pwdId.trim().isEmpty) return guestFailed('分享 ID 为空');

  // 1) 游客 stoken：集参数自带就复用（fty 系每次播放下发新值），否则申请。
  var stoken = ref.stoken.trim();
  if (stoken.isEmpty) {
    final token = await _shareToken(send, ref);
    if (token.isEmpty) return guestFailed('分享不可用（游客取 token 失败）');
    stoken = token;
  }

  // 2) 定位目标文件：集参数自带 fid + share_fid_token 时无需列目录。
  var fid = ref.fileId.trim();
  var fileToken = ref.fileToken.trim();
  var fileName = ref.name.trim();
  var size = 0;
  if (fid.isEmpty || fileToken.isEmpty) {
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
  }
  if (fid.isEmpty) return guestFailed('目标文件 fid 为空');
  if (fileToken.isEmpty) {
    final label = fileName.isNotEmpty ? fileName : fid;
    return guestFailed('目标文件「${guestClip(label, 30)}」缺少分享令牌');
  }

  // 3) 游客直链：rich_text/preview 为主，video/preview 为备。
  var url = await _richPreviewUrl(send, ref.pwdId, stoken, fid, fileToken);
  if (url.isEmpty) {
    url = await _videoPreview(send, ref.pwdId, stoken, fid, fileToken);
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
  'User-Agent': guestBrowserUa,
  'Referer': _referer,
  'Accept': _accept,
};

Future<String> _shareToken(GuestTransport send, QuarkShareRef ref) async {
  final uri = Uri.parse(
    '$_api/share/sharepage/token?$_query&__t=${DateTime.now().millisecondsSinceEpoch}',
  );
  final res = await send(
    GuestRequest(
      uri: uri,
      method: 'POST',
      headers: <String, String>{
        ..._apiHeaders(),
        'Content-Type': 'application/json; charset=utf-8',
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
  required QuarkShareRef ref,
  required String stoken,
  required String preferName,
}) async {
  final queue = <(String fid, String token)>[
    (ref.dirFid.isEmpty ? '0' : ref.dirFid, ''),
  ];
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
              'pr': 'ucpro',
              'fr': 'pc',
              'pwd_id': ref.pwdId,
              'stoken': stoken,
              'pdir_fid': dir,
              'force': '0',
              '_fetch_banner': '0',
              '_fetch_share': '0',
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

/// 主通道：带签名的原文件直链（游客可用）。
Future<String> _richPreviewUrl(
  GuestTransport send,
  String pwdId,
  String stoken,
  String fid,
  String fidToken,
) async {
  final res = await send(
    GuestRequest(
      uri: Uri.parse(_richPreview).replace(
        queryParameters: <String, String>{
          'fid': fid,
          'fid_token': fidToken,
          'fr': 'h5',
          'pr': 'ucpro',
          'pwd_id': pwdId,
          'stoken': stoken,
        },
      ),
      headers: <String, String>{
        'User-Agent': guestBrowserUa,
        'Accept': _accept,
        'Referer': 'https://vt.quark.cn/',
        'Origin': 'https://vt.quark.cn',
        'x-clouddrive-st': 'null',
      },
    ),
  );
  if (res.looksLikeHtml || !res.ok) return '';
  return guestStr(guestDig(res.json, <Object>['data', 'download_url']));
}

/// 备通道：转码预览流。多入口逐个试，非 m3u8 优先。
Future<String> _videoPreview(
  GuestTransport send,
  String pwdId,
  String stoken,
  String fid,
  String fidToken,
) async {
  var m3u8 = '';
  for (final (base, fr, site) in _videoAttempts) {
    final res = await send(
      GuestRequest(
        uri: Uri.parse('$base/share/sharepage/video/preview').replace(
          queryParameters: <String, String>{
            'fid': fid,
            'fid_token': fidToken,
            'fr': fr,
            'pr': 'ucpro',
            'pwd_id': pwdId,
            'stoken': stoken,
            'resolution': 'low,normal,high,super,2k,4k',
            'supports': 'fmp4,m3u8,dolby_vision',
          },
        ),
        headers: <String, String>{
          'User-Agent': guestBrowserUa,
          'Accept': _accept,
          'Referer': '$site/',
          'Origin': site,
          'x-clouddrive-st': 'null',
        },
      ),
    );
    if (res.looksLikeHtml || !res.ok) continue;
    for (final url in guestIterUrls(guestDig(res.json, <Object>['data']))) {
      if (!url.contains('drive.quark.cn') && !url.contains('dl-c-')) continue;
      if (!url.toLowerCase().contains('.m3u8')) return url;
      m3u8 = m3u8.isEmpty ? url : m3u8;
    }
  }
  return m3u8;
}
