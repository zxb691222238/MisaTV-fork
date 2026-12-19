import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/download/download_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('默认值：预取关闭、仅 Wi-Fi、空间 512MB、流量 200MB、自动清理关闭、配额 1024MB', () {
    const settings = DownloadSettings();
    expect(settings.prefetch.mode, PrefetchMode.off);
    expect(settings.prefetch.enabled, isFalse);
    expect(settings.prefetch.wifiOnly, isTrue);
    expect(settings.prefetch.spaceLimitMb, 512);
    expect(settings.prefetch.trafficLimitMb, 200);
    expect(settings.prefetch.estimatedSegmentBytes, 4 * 1024 * 1024);
    expect(settings.autoCleanWatched, isFalse);
    expect(settings.cacheQuotaMb, 1024);
    expect(settings.prefetch.maxEpisodes, 0);
    expect(const PrefetchSettings(mode: PrefetchMode.next).maxEpisodes, 1);
    expect(const PrefetchSettings(mode: PrefetchMode.nextTwo).maxEpisodes, 2);
  });

  test('保存后按成员隔离读回', () async {
    final store = DownloadSettingsStore();
    final custom = const DownloadSettings(
      prefetch: PrefetchSettings(
        mode: PrefetchMode.nextTwo,
        wifiOnly: false,
        spaceLimitMb: 2048,
        trafficLimitMb: 500,
      ),
      autoCleanWatched: true,
      cacheQuotaMb: 4096,
    );
    expect(await store.save('viewer-a', custom), isTrue);
    final loadedA = await store.load('viewer-a');
    expect(loadedA.prefetch.mode, PrefetchMode.nextTwo);
    expect(loadedA.prefetch.wifiOnly, isFalse);
    expect(loadedA.prefetch.spaceLimitMb, 2048);
    expect(loadedA.prefetch.trafficLimitMb, 500);
    expect(loadedA.autoCleanWatched, isTrue);
    expect(loadedA.cacheQuotaMb, 4096);
    final loadedB = await store.load('viewer-b');
    expect(loadedB.prefetch.mode, PrefetchMode.off);
    expect(loadedB.autoCleanWatched, isFalse);
    expect(loadedB.cacheQuotaMb, 1024);
    expect(DownloadSettingsStore.keyFor('viewer-a'), contains('viewer-a'));
  });

  test('损坏数据回退默认；越界值夹紧', () async {
    SharedPreferences.setMockInitialValues({
      DownloadSettingsStore.keyFor('v1'): '{not json',
      DownloadSettingsStore.keyFor('v2'):
          '{"prefetch":{"mode":"nextTwo","wifiOnly":false,'
          '"spaceLimitMb":-5,"trafficLimitMb":999999999999},'
          '"cacheQuotaMb":-1,"autoCleanWatched":true}',
    });
    final store = DownloadSettingsStore();
    final broken = await store.load('v1');
    expect(broken.prefetch.mode, PrefetchMode.off);
    expect(broken.cacheQuotaMb, 1024);
    final clamped = await store.load('v2');
    expect(clamped.prefetch.mode, PrefetchMode.nextTwo);
    expect(clamped.prefetch.wifiOnly, isFalse);
    expect(clamped.prefetch.spaceLimitMb, 0);
    expect(clamped.prefetch.trafficLimitMb, 1 << 30);
    expect(clamped.cacheQuotaMb, 0);
    expect(clamped.autoCleanWatched, isTrue);
  });

  test('旧 playerSettings.preloadNext 迁移：仅无新设置时写入且不覆盖', () async {
    final store = DownloadSettingsStore();
    final migrated = await store.load('legacy-a', legacyPreloadNext: true);
    expect(migrated.prefetch.mode, PrefetchMode.next);
    expect(migrated.autoCleanWatched, isFalse);
    // 已迁移写入：之后不带旧参数读取仍保留新设置。
    final loaded = await store.load('legacy-a');
    expect(loaded.prefetch.mode, PrefetchMode.next);
    // 已有新设置（用户选择关闭）时不被旧开关覆盖。
    await store.save(
      'legacy-b',
      const DownloadSettings(
        prefetch: PrefetchSettings(mode: PrefetchMode.off),
      ),
    );
    final kept = await store.load('legacy-b', legacyPreloadNext: true);
    expect(kept.prefetch.mode, PrefetchMode.off);
    final again = await store.migrateLegacy(
      'legacy-b',
      legacyPreloadNext: true,
    );
    expect(again.prefetch.mode, PrefetchMode.off);
    // 旧开关 false 迁移为关闭。
    final off = await store.load('legacy-c', legacyPreloadNext: false);
    expect(off.prefetch.mode, PrefetchMode.off);
  });

  test('JSON 往返与 copyWith', () {
    const prefetch = PrefetchSettings(
      mode: PrefetchMode.next,
      wifiOnly: false,
      spaceLimitMb: 300,
      trafficLimitMb: 50,
    );
    final restored = PrefetchSettings.fromJson(prefetch.toJson());
    expect(restored.mode, PrefetchMode.next);
    expect(restored.wifiOnly, isFalse);
    expect(restored.spaceLimitMb, 300);
    expect(restored.trafficLimitMb, 50);
    final next = prefetch.copyWith(mode: PrefetchMode.off);
    expect(next.mode, PrefetchMode.off);
    expect(next.wifiOnly, isFalse);
    expect(next.spaceLimitMb, 300);
    final settings = const DownloadSettings().copyWith(cacheQuotaMb: 256);
    expect(settings.cacheQuotaMb, 256);
    expect(DownloadSettings.fromJson(settings.toJson()).cacheQuotaMb, 256);
  });
}
