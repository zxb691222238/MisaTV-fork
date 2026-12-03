import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/local_media.dart';
import 'package:kniephos/models/media_server.dart';

void main() {
  group('媒体服务器配置', () {
    test('JSON 往返保留类型与 API Key', () {
      const server = MediaServer(
        id: 'm1',
        kind: MediaServerKind.emby,
        name: '客厅',
        baseUrl: 'http://192.168.1.10:8096',
        apiKey: 'secret',
        userId: 'u1',
        userName: '爸爸',
      );
      final restored = MediaServer.fromJson(server.toJson());
      expect(restored.kind, MediaServerKind.emby);
      expect(restored.baseUrl, 'http://192.168.1.10:8096');
      expect(restored.apiKey, 'secret');
      expect(restored.userId, 'u1');
    });

    test('未知类型回落到 Jellyfin', () {
      expect(MediaServerKind.fromValue('plex'), MediaServerKind.jellyfin);
      expect(MediaServerKind.fromValue('emby'), MediaServerKind.emby);
    });

    test('条目解析：集号、时长与已看进度', () {
      final item = MediaItem.fromJson({
        'Id': 'e1',
        'Name': '试播集',
        'Type': 'Episode',
        'SeriesId': 's1',
        'SeriesName': '某剧',
        'ParentIndexNumber': 1,
        'IndexNumber': 2,
        'RunTimeTicks': 600000000,
        'ImageTags': {'Primary': 'tag123'},
        'UserData': {'PlaybackPositionTicks': 120000000, 'Played': false},
      });
      expect(item.subtitle, 'S1 E2');
      expect(item.runTimeMs, 60000);
      expect(item.positionMs, 12000);
      expect(item.imageTag, 'tag123');
      expect(item.isSeries, isFalse);
    });
  });

  group('本地媒体文件判定', () {
    test('常见容器都算视频', () {
      expect(isLocalVideoFile(r'D:\movies\a.mkv'), isTrue);
      expect(isLocalVideoFile('/mnt/a.MP4'), isTrue);
      expect(isLocalVideoFile('/mnt/a.nfo'), isFalse);
    });
  });
}
