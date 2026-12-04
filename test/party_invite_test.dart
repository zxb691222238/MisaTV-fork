import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/party/party_invite.dart';
import 'package:kniephos/services/party/watch_party.dart';

void main() {
  group('一起看邀请码', () {
    test('服务器与房间名往返一致', () {
      final invite = createPartyInvite(
        endPoint: 'syncplay.pl:8996',
        room: 'MisaTV-ABC123',
      );
      expect(invite, startsWith(partyInvitePrefix));
      final parsed = parsePartyInvite(invite);
      expect(parsed, isNotNull);
      expect(parsed!.endPoint, 'syncplay.pl:8996');
      expect(parsed.room, 'MisaTV-ABC123');
    });

    test('自建 IPv6 地址也能往返', () {
      final invite = createPartyInvite(
        endPoint: '[2001:db8::1]:8996',
        room: 'MisaTV-IPV6',
      );
      final parsed = parsePartyInvite(invite);
      expect(parsed, isNotNull);
      expect(parsed!.endPoint, '[2001:db8::1]:8996');
      expect(parsed.room, 'MisaTV-IPV6');
    });

    test('邀请码不包含明文服务器或房间名', () {
      final invite = createPartyInvite(
        endPoint: '1.2.3.4:8996',
        room: 'MisaTV-SECRET',
      );
      expect(invite.contains('1.2.3.4'), isFalse);
      expect(invite.contains('SECRET'), isFalse);
    });

    test('每次生成的密文不同（随机 IV）但都能解析', () {
      final a = createPartyInvite(endPoint: '1.2.3.4:8996', room: 'R1');
      final b = createPartyInvite(endPoint: '1.2.3.4:8996', room: 'R1');
      expect(a, isNot(equals(b)));
      expect(parsePartyInvite(a)?.room, 'R1');
      expect(parsePartyInvite(b)?.room, 'R1');
    });

    test('容忍首尾空白与换行', () {
      final invite = createPartyInvite(
        endPoint: 'syncplay.pl:8996',
        room: 'MisaTV-ABC123',
      );
      final parsed = parsePartyInvite('\n  $invite  \r\n');
      expect(parsed?.room, 'MisaTV-ABC123');
    });

    test('篡改任意一位后校验失败', () {
      final invite = createPartyInvite(
        endPoint: 'syncplay.pl:8996',
        room: 'MisaTV-ABC123',
      );
      final body = invite.substring(partyInvitePrefix.length);
      final index = body.length ~/ 2;
      final wrong = body[index] == 'A' ? 'B' : 'A';
      final tampered =
          '${invite.substring(0, partyInvitePrefix.length)}'
          '${body.substring(0, index)}$wrong${body.substring(index + 1)}';
      expect(parsePartyInvite(tampered), isNull);
    });

    test('房间邀请码按房间缓存：界面反复重建也不会变', () {
      final party = WatchPartyService(deviceName: () => '测试机');
      party.endPointText = 'syncplay.pl:8996';
      party.roomCode = 'MisaTV-CACHE';
      final first = party.inviteCode;
      expect(party.inviteCode, first);
      expect(parsePartyInvite(first)?.room, 'MisaTV-CACHE');
      party.roomCode = 'MisaTV-OTHER';
      expect(party.inviteCode, isNot(first));
      expect(parsePartyInvite(party.inviteCode)?.room, 'MisaTV-OTHER');
      party.dispose();
    });

    test('空值、错误前缀、非法服务器与垃圾输入都返回 null', () {
      expect(parsePartyInvite(''), isNull);
      expect(parsePartyInvite('MisaTV-ABC123'), isNull);
      expect(parsePartyInvite('MISAPARTY1.!!!!'), isNull);
      expect(parsePartyInvite('MISAPARTY1.'), isNull);
      expect(
        parsePartyInvite(
          'MISAPARTY1.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        ),
        isNull,
      );
      // 端口非法 / 房间为空：即使能解开，也不会被接受。
      expect(
        parsePartyInvite(
          createPartyInvite(endPoint: 'not-a-server', room: 'MisaTV-X'),
        ),
        isNull,
      );
      expect(createPartyInvite(endPoint: '', room: 'R1'), isEmpty);
      expect(createPartyInvite(endPoint: '1.2.3.4:8996', room: ' '), isEmpty);
    });
  });
}
