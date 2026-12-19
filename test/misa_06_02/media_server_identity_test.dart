// MISA-06-02 A2：媒体服务器条目身份解析回归。
//
// 只认明确的剧集标识；缺失、非标准或被改写时返回空串，由播放器停止写回，
// 防止连续切集把进度记到上一条目。
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/player/media_server_item_identity.dart';

void main() {
  test('标准 Jellyfin 直链解析条目 id', () {
    expect(
      mediaServerItemIdFromUrl(
        'http://nas:8096/Videos/abc123/stream?static=true&api_key=x',
      ),
      'abc123',
    );
  });

  test('大小写与非标准容器路径兼容', () {
    expect(
      mediaServerItemIdFromUrl('https://emby.local/videos/Episode-17/stream'),
      'Episode-17',
    );
    expect(
      mediaServerItemIdFromUrl('https://emby.local/Items/item-9/Download'),
      'item-9',
    );
  });

  test('缺失标识、只有 stream 或空地址时返回空串', () {
    expect(mediaServerItemIdFromUrl(''), '');
    expect(mediaServerItemIdFromUrl('not a url'), '');
    expect(mediaServerItemIdFromUrl('http://nas:8096/Videos/stream'), '');
    expect(mediaServerItemIdFromUrl('http://nas:8096/Videos//stream'), '');
    expect(mediaServerItemIdFromUrl('http://nas:8096/stream/abc'), '');
  });

  test('代理或本地改写地址不猜条目 id', () {
    expect(
      mediaServerItemIdFromUrl(
        'http://127.0.0.1:4567/proxy?url=http%3A%2F%2Fnas%2FVideos%2Fabc%2Fstream',
      ),
      '',
    );
    expect(mediaServerItemIdFromUrl('file:///D:/media/ep17.mp4'), '');
  });

  test('连续两集各自解析，不沿用上一集', () {
    final first = mediaServerItemIdFromUrl(
      'http://nas:8096/Videos/ep-16/stream',
    );
    final second = mediaServerItemIdFromUrl(
      'http://nas:8096/Videos/ep-17/stream',
    );
    final broken = mediaServerItemIdFromUrl('http://nas:8096/media/ep-18.mp4');
    expect(first, 'ep-16');
    expect(second, 'ep-17');
    expect(second, isNot(first));
    expect(broken, '');
  });
}
