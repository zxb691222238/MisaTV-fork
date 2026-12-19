import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/live.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/services/local_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('直播线路按源和频道记忆，重排后仍可命中，失效后回退', () async {
    SharedPreferences.setMockInitialValues({});
    final store = await LocalStore.create();
    const source = LiveBean(name: 'TV', api: '', type: '0', url: 'one');
    const other = LiveBean(name: 'TV', api: '', type: '0', url: 'two');
    const channel = LiveChannel(name: 'A', urls: ['a', 'b']);
    final lines = channelLines(channel);
    await store.rememberLine(source, channel, lines.last);
    final loaded = await LocalStore.create();
    String pick(LiveBean bean, LiveChannel ch) =>
        loaded.preferredLine(bean, ch, channelLines(ch).first).url;
    expect(pick(source, channel), 'b');
    expect(pick(other, channel), 'a');
    expect(pick(source, const LiveChannel(name: 'B', urls: ['a', 'b'])), 'a');
    expect(
      pick(source, const LiveChannel(name: 'A', urls: ['c', 'a', 'b'])),
      'b',
    );
    expect(pick(source, const LiveChannel(name: 'A', urls: ['c', 'a'])), 'c');
  });
}
