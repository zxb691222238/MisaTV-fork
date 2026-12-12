import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/user_data.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/drive/drive_guest.dart';
import 'package:kniephos/services/drive/quark_guest.dart';
import 'package:kniephos/services/drive/uc_guest.dart';

GuestResponse _json(Map<String, Object?> body) => GuestResponse(
  status: 200,
  text: jsonEncode(body),
  contentType: 'application/json',
);

GuestResponse _html() => const GuestResponse(
  status: 200,
  text: '<html><body>challenge</body></html>',
  contentType: 'text/html',
);

/// 记录所有请求并按 path 分发假响应。
class _Fake {
  _Fake(this.handler);

  final GuestResponse Function(GuestRequest request) handler;
  final List<GuestRequest> calls = [];

  Future<GuestResponse> send(GuestRequest request) async {
    calls.add(request);
    return handler(request);
  }

  List<GuestRequest> ofPath(String path) =>
      calls.where((c) => c.uri.path == path).toList();
}

void main() {
  group('夸克免登录（游客）取链', () {
    const link = 'https://pan.quark.cn/s/abcdef123456?pwd=ab12';

    test('token → detail → rich_text/preview，全程不带 Cookie', () async {
      final fake = _Fake((request) {
        switch (request.uri.path) {
          case '/1/clouddrive/share/sharepage/token':
            return _json({
              'code': 0,
              'data': {'stoken': 'st-1'},
            });
          case '/1/clouddrive/share/sharepage/detail':
            return _json({
              'code': 0,
              'data': {
                'list': [
                  {
                    'fid': 'fid-1',
                    'file_name': '01.mp4',
                    'size': 2048,
                    'share_fid_token': 'tok-1',
                    'file_type': 1,
                  },
                ],
              },
            });
          default:
            return _json({
              'code': 0,
              'data': {
                'download_url': 'https://dl-c-zb.drive.quark.cn/f?sign=x',
              },
            });
        }
      });

      final result = await resolveQuarkGuest(
        link,
        transport: fake.send,
        validate: false,
      );

      expect(result.ok, isTrue);
      expect(result.url, contains('dl-c-zb.drive.quark.cn'));

      // 播放头：游客 UA，且绝不能带 Cookie / Referer。
      expect(result.headers['User-Agent'], guestBrowserUa);
      expect(
        result.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('cookie')),
      );
      expect(
        result.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('referer')),
      );

      // token 请求：POST、drive-pc 主机、pr=ucpro&fr=pc、无 Cookie。
      final token = fake.ofPath('/1/clouddrive/share/sharepage/token').single;
      expect(token.method, 'POST');
      expect(token.uri.host, 'drive-pc.quark.cn');
      expect(token.uri.queryParameters['pr'], 'ucpro');
      expect(token.uri.queryParameters['fr'], 'pc');
      expect(
        token.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('cookie')),
      );
      final tokenBody = jsonDecode(token.body!) as Map<String, dynamic>;
      expect(tokenBody['pwd_id'], 'abcdef123456');
      expect(tokenBody['passcode'], 'ab12');

      // detail：带上 stoken。
      final detail = fake.ofPath('/1/clouddrive/share/sharepage/detail').single;
      expect(detail.uri.queryParameters['stoken'], 'st-1');
      expect(detail.uri.queryParameters['pwd_id'], 'abcdef123456');

      // 直链走 drive.quark.cn 的 h5 入口。
      final preview = fake
          .ofPath('/1/clouddrive/share/sharepage/rich_text/preview')
          .single;
      expect(preview.uri.host, 'drive.quark.cn');
      expect(preview.uri.queryParameters['fr'], 'h5');
      expect(preview.uri.queryParameters['fid'], 'fid-1');
      expect(preview.uri.queryParameters['fid_token'], 'tok-1');
      expect(preview.headers['x-clouddrive-st'], 'null');
      expect(preview.headers['Referer'], 'https://vt.quark.cn/');
    });

    test('子目录递归要带 share_fid_token', () async {
      final fake = _Fake((request) {
        switch (request.uri.path) {
          case '/1/clouddrive/share/sharepage/token':
            return _json({
              'code': 0,
              'data': {'stoken': 'st-1'},
            });
          case '/1/clouddrive/share/sharepage/detail':
            if (request.uri.queryParameters['pdir_fid'] == '0') {
              return _json({
                'code': 0,
                'data': {
                  'list': [
                    {
                      'fid': 'dir-1',
                      'file_name': '第一季',
                      'dir': true,
                      'share_fid_token': 'dir-tok',
                    },
                  ],
                },
              });
            }
            // 子目录：必须带对 pdir_fid 与 share_fid_token 才给内容。
            expect(request.uri.queryParameters['pdir_fid'], 'dir-1');
            expect(request.uri.queryParameters['share_fid_token'], 'dir-tok');
            return _json({
              'code': 0,
              'data': {
                'list': [
                  {
                    'fid': 'fid-9',
                    'file_name': 'E01.mkv',
                    'size': 4096,
                    'share_fid_token': 'tok-9',
                    'file_type': 1,
                  },
                ],
              },
            });
          default:
            return _json({
              'code': 0,
              'data': {'download_url': 'https://dl-c-zb.drive.quark.cn/e01'},
            });
        }
      });

      final result = await resolveQuarkGuest(
        link,
        transport: fake.send,
        validate: false,
      );
      expect(result.ok, isTrue);
      final preview = fake
          .ofPath('/1/clouddrive/share/sharepage/rich_text/preview')
          .single;
      expect(preview.uri.queryParameters['fid'], 'fid-9');
      expect(preview.uri.queryParameters['fid_token'], 'tok-9');
    });

    test('rich_text 失败时回退 video/preview，且非 m3u8 优先', () async {
      final fake = _Fake((request) {
        switch (request.uri.path) {
          case '/1/clouddrive/share/sharepage/token':
            return _json({
              'code': 0,
              'data': {'stoken': 'st-1'},
            });
          case '/1/clouddrive/share/sharepage/detail':
            return _json({
              'code': 0,
              'data': {
                'list': [
                  {
                    'fid': 'fid-1',
                    'file_name': '01.mp4',
                    'share_fid_token': 'tok-1',
                    'file_type': 1,
                  },
                ],
              },
            });
          case '/1/clouddrive/share/sharepage/rich_text/preview':
            return _json({'code': 40001, 'message': '需要登录'});
          default:
            return _json({
              'code': 0,
              'data': {
                'video_list': [
                  {'url': 'https://dl-c-zb.drive.quark.cn/a.m3u8'},
                  {'url': 'https://dl-c-zb.drive.quark.cn/a.mp4'},
                ],
              },
            });
        }
      });

      final result = await resolveQuarkGuest(
        link,
        transport: fake.send,
        validate: false,
      );
      expect(result.ok, isTrue);
      expect(result.url, 'https://dl-c-zb.drive.quark.cn/a.mp4');
    });

    test('挑战页（HTML）按失败处理，不把网页当直链', () async {
      final fake = _Fake((request) {
        if (request.uri.path.endsWith('/token')) {
          return _json({
            'code': 0,
            'data': {'stoken': 'st-1'},
          });
        }
        if (request.uri.path.endsWith('/detail')) {
          return _json({
            'code': 0,
            'data': {
              'list': [
                {
                  'fid': 'fid-1',
                  'file_name': '01.mp4',
                  'share_fid_token': 'tok-1',
                  'file_type': 1,
                },
              ],
            },
          });
        }
        return _html();
      });

      final result = await resolveQuarkGuest(
        link,
        transport: fake.send,
        validate: false,
      );
      expect(result.ok, isFalse);
      expect(result.reason, contains('未取到免登录直链'));
    });

    test('token 拿不到时直接失败，不去列目录', () async {
      final fake = _Fake(
        (request) => _json({'code': 41010, 'message': '分享已失效'}),
      );
      final result = await resolveQuarkGuest(
        link,
        transport: fake.send,
        validate: false,
      );
      expect(result.ok, isFalse);
      expect(fake.ofPath('/1/clouddrive/share/sharepage/detail'), isEmpty);
    });
  });

  group('UC 免登录（游客）取链', () {
    const link = 'https://drive.uc.cn/s/abcdef123456?pwd=ab12';

    test('token → detail → file/download（微信端入口 + fids_token）', () async {
      final fake = _Fake((request) {
        switch (request.uri.path) {
          case '/1/clouddrive/share/sharepage/token':
            return _json({
              'code': 0,
              'data': {'stoken': 'st-uc'},
            });
          case '/1/clouddrive/share/sharepage/detail':
            return _json({
              'code': 0,
              'data': {
                'list': [
                  {
                    'fid': 'fid-1',
                    'file_name': '01.mkv',
                    'size': 8192,
                    'share_fid_token': 'tok-1',
                    'file_type': 1,
                  },
                ],
              },
            });
          default:
            return _json({
              'code': 0,
              'data': [
                {'download_url': 'https://dl.uc.cn/file?sign=y'},
              ],
            });
        }
      });

      final result = await resolveUcGuest(
        link,
        transport: fake.send,
        validate: false,
      );

      expect(result.ok, isTrue);
      expect(result.url, contains('dl.uc.cn'));
      // 播放头：UC 客户端 UA + Referer，不带 Cookie。
      expect(result.headers['User-Agent'], guestClientUa);
      expect(result.headers['Referer'], 'https://drive.uc.cn/');
      expect(
        result.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('cookie')),
      );

      final token = fake.ofPath('/1/clouddrive/share/sharepage/token').single;
      expect(token.uri.host, 'pc-api.uc.cn');
      expect(token.uri.queryParameters['pr'], 'UCBrowser');
      expect(token.uri.queryParameters['fr'], 'pc');
      expect(token.headers['User-Agent'], guestClientUa);
      expect(
        token.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('cookie')),
      );

      final download = fake.ofPath('/1/clouddrive/file/download').single;
      expect(download.method, 'POST');
      expect(download.uri.queryParameters['fr'], 'wechat');
      final body = jsonDecode(download.body!) as Map<String, dynamic>;
      expect(body['fids'], ['fid-1']);
      expect(body['fids_token'], ['tok-1']);
      expect(body['stoken'], 'st-uc');
      expect(body['speedup_session'], '');
    });

    test('微信端失败后回退 fr=pc', () async {
      var downloads = 0;
      final fake = _Fake((request) {
        switch (request.uri.path) {
          case '/1/clouddrive/share/sharepage/token':
            return _json({
              'code': 0,
              'data': {'stoken': 'st-uc'},
            });
          case '/1/clouddrive/share/sharepage/detail':
            return _json({
              'code': 0,
              'data': {
                'list': [
                  {
                    'fid': 'fid-1',
                    'file_name': '01.mkv',
                    'share_fid_token': 'tok-1',
                    'file_type': 1,
                  },
                ],
              },
            });
          default:
            downloads++;
            if (downloads == 1) {
              return _json({'code': 50000, 'message': '入口不可用'});
            }
            return _json({
              'code': 0,
              'data': {'download_url': 'https://dl.uc.cn/pc'},
            });
        }
      });

      final result = await resolveUcGuest(
        link,
        transport: fake.send,
        validate: false,
      );
      expect(result.ok, isTrue);
      expect(result.url, 'https://dl.uc.cn/pc');
      final calls = fake.ofPath('/1/clouddrive/file/download');
      expect(calls.length, 2);
      expect(calls.first.uri.queryParameters['fr'], 'wechat');
      expect(calls.last.uri.queryParameters['fr'], 'pc');
    });

    test('复合串自带 share_fid_token 时不列目录', () async {
      const compound =
          '01.mkv__0123456789abcdef0123456789abcdef+abcdef123456'
          '+fedcba9876543210fedcba9876543210';
      final fake = _Fake((request) {
        if (request.uri.path.endsWith('/token')) {
          return _json({
            'code': 0,
            'data': {'stoken': 'st-uc'},
          });
        }
        return _json({
          'code': 0,
          'data': [
            {'download_url': 'https://dl.uc.cn/compound'},
          ],
        });
      });

      final result = await resolveUcGuest(
        compound,
        transport: fake.send,
        validate: false,
      );
      expect(result.ok, isTrue);
      expect(result.url, 'https://dl.uc.cn/compound');
      expect(fake.ofPath('/1/clouddrive/share/sharepage/detail'), isEmpty);
      final body = jsonDecode(
        fake.ofPath('/1/clouddrive/file/download').single.body!,
      ) as Map<String, dynamic>;
      expect(body['fids_token'], ['fedcba9876543210fedcba9876543210']);
    });
  });

  group('定位护栏', () {
    const a = GuestShareFile(fid: 'a', token: 'ta', name: '01.mp4', size: 1);
    const b = GuestShareFile(fid: 'b', token: 'tb', name: '02.mp4', size: 2);

    test('fid 精确命中优先', () {
      expect(pickGuestShareFile([a, b], preferFid: 'b')?.fid, 'b');
    });

    test('fid 未命中且集名不唯一时不盲选', () {
      expect(
        pickGuestShareFile([a, b], preferFid: 'zzz', preferName: '0'),
        isNull,
      );
    });

    test('集名唯一匹配', () {
      expect(pickGuestShareFile([a, b], preferName: '02.mp4')?.fid, 'b');
    });

    test('整树只有一个文件时自动选中', () {
      expect(pickGuestShareFile([a])?.fid, 'a');
    });

    test('空树返回 null', () {
      expect(pickGuestShareFile(const []), isNull);
    });
  });

  group('guest 标记贯通', () {
    test('PlayResult 序列化保留 guest', () {
      const result = PlayResult(url: 'https://x/y', guest: true);
      final round = PlayResult.fromJson(
        jsonDecode(jsonEncode(result.toJson())) as Map<String, dynamic>,
      );
      expect(round.guest, isTrue);
      expect(PlayResult.fromJson(const {'url': 'https://x'}).guest, isFalse);
    });

    test('免登录开关默认关闭且可持久化', () {
      expect(const PlayerSettings().driveGuestLinks, isFalse);
      final on = const PlayerSettings().copyWith(driveGuestLinks: true);
      expect(on.driveGuestLinks, isTrue);
      final round = PlayerSettings.fromJson(on.toJson());
      expect(round.driveGuestLinks, isTrue);
      expect(PlayerSettings.fromJson(const {}).driveGuestLinks, isFalse);
    });
  });
}
