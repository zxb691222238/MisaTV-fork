/// Web 版没有本地文件：首页缓存直接退化为纯网络请求。
Future<String?> homeCacheRead(String key) async => null;

Future<void> homeCacheWrite(String key, String text) async {}

Future<void> homeCachePrune() async {}
