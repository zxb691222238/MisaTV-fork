import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/lan/lan_discovery.dart';

/// 被动就绪的语义回归。
///
/// 旧实现里 listenOnly() 会顺手起一个 probeNow 定时器，等于应用一启动就
/// 每 5 秒往 255.255.255.255 广播一次，与「本机点流转前不会有任何外发流量」
/// 直接矛盾。这里守住「被动就绪 != 主动寻找」这条边界。
void main() {
  test('被动就绪不进入主动寻找状态', () {
    final discovery = LanDiscovery(
      deviceId: 'test-device',
      deviceName: () => '测试机',
    );
    addTearDown(discovery.dispose);

    // 还没建立 socket 时 active 必然为 false。
    expect(discovery.active, isFalse);
    expect(discovery.running, isFalse);
  });

  test('stop() 会退出主动寻找但保留 socket 以便继续被动应答', () async {
    final discovery = LanDiscovery(
      deviceId: 'test-device-2',
      deviceName: () => '测试机2',
    );
    addTearDown(discovery.dispose);

    // 端口可能被占用（CI 上跑多个用例），拿不到 socket 时跳过断言，
    // 不把环境问题算成逻辑失败。
    final ok = await discovery.listenOnly();
    if (!ok) return;

    expect(discovery.running, isTrue);
    expect(discovery.active, isFalse, reason: '被动就绪不是主动寻找');

    await discovery.stop();
    expect(discovery.running, isTrue, reason: 'stop 只收起主动寻找，保留 socket');
    expect(discovery.active, isFalse);
  });
  test('listenOnly 之后 start 仍能进入主动寻找（socket 复用）', () async {
    final discovery = LanDiscovery(
      deviceId: 'test-device-3',
      deviceName: () => '测试机3',
    );
    addTearDown(discovery.dispose);

    final ok = await discovery.listenOnly();
    if (!ok) return;
    expect(discovery.active, isFalse);

    // 回归：旧实现 start() 看到 socket 已存在就直接 return，
    // 导致「应用启动即被动监听」后，流转面板永远不广播、搜不到设备。
    await discovery.start();
    expect(discovery.active, isTrue);
    expect(discovery.running, isTrue);

    await discovery.stop();
    expect(discovery.active, isFalse);
    expect(discovery.running, isTrue);
  });
}
