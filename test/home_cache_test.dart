import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/models/site_config.dart';
import 'package:kniephos/models/vod.dart';
import 'package:kniephos/services/home_cache.dart';

SourceBean _jar(String key, {String api = '', String jar = ''}) => SourceBean(
  key: key,
  name: key,
  type: 3,
  api: api.isEmpty ? 'csp_$key' : api,
  jar: jar,
);

CmsResult _result({int items = 2}) => CmsResult(
  classes: const [
    SortClass(
      id: '1',
      name: '电影',
      flag: 'f',
      filters: [
        FilterGroup(
          key: 'type',
          name: '类型',
          values: [FilterOption(tab: 't', n: '动作', v: 'action')],
        ),
      ],
    ),
    SortClass(id: '2', name: '剧集'),
  ],
  items: [
    for (var i = 0; i < items; i++)
      VodItem(
        id: 'id$i',
        name: '片$i',
        pic: 'https://e.com/$i.jpg',
        remarks: '更新至 $i',
        year: '2024',
        area: '中国',
        type: '电影',
        sourceKey: 'src',
        sourceName: '源',
      ),
  ],
  page: 1,
  pagecount: 3,
  total: 42,
  homeFallback: true,
);

void main() {
  const now = 1700000000000;

  group('homeCacheKey', () {
    test('同一站点同一订阅的 key 稳定', () {
      final a = homeCacheKey(profileId: 'p1', site: _jar('cat'));
      final b = homeCacheKey(profileId: 'p1', site: _jar('cat'));
      expect(a, b);
      expect(a, isNotEmpty);
    });

    test('换订阅 / 站点 / api / jar 后 key 变化', () {
      final base = homeCacheKey(profileId: 'p1', site: _jar('cat'));
      expect(homeCacheKey(profileId: 'p2', site: _jar('cat')), isNot(base));
      expect(homeCacheKey(profileId: 'p1', site: _jar('dog')), isNot(base));
      expect(
        homeCacheKey(
          profileId: 'p1',
          site: _jar('cat', api: 'csp_other'),
        ),
        isNot(base),
      );
      expect(
        homeCacheKey(
          profileId: 'p1',
          site: _jar('cat', jar: 'https://a.jar'),
        ),
        isNot(base),
      );
    });
  });

  group('编解码', () {
    test('往返保留分类、筛选、条目与分页字段', () {
      final text = encodeHomeCache(_result(), savedAtMs: now);
      final entry = decodeHomeCache(text, nowMs: now);
      expect(entry, isNotNull);
      expect(entry!.savedAtMs, now);

      final result = entry.result;
      expect(result.page, 1);
      expect(result.pagecount, 3);
      expect(result.total, 42);
      expect(result.homeFallback, isTrue);

      expect(result.classes.length, 2);
      final first = result.classes.first;
      expect(first.id, '1');
      expect(first.name, '电影');
      expect(first.flag, 'f');
      expect(first.filters.length, 1);
      expect(first.filters.first.key, 'type');
      expect(first.filters.first.values.first.n, '动作');
      expect(first.filters.first.values.first.v, 'action');
      expect(result.classes[1].flag, isNull);
      expect(result.classes[1].filters, isEmpty);

      expect(result.items.length, 2);
      final item = result.items.first;
      expect(item.id, 'id0');
      expect(item.name, '片0');
      expect(item.pic, 'https://e.com/0.jpg');
      expect(item.remarks, '更新至 0');
      expect(item.year, '2024');
      expect(item.sourceKey, 'src');
      expect(item.sourceName, '源');
    });

    test('条目数超过上限时截断', () {
      final text = encodeHomeCache(_result(items: 250), savedAtMs: now);
      final entry = decodeHomeCache(text, nowMs: now);
      expect(entry!.result.items.length, kHomeCacheMaxItems);
    });

    test('坏 JSON / 非对象 / 版本不符 / 缺时间戳都返回 null 且不抛', () {
      expect(decodeHomeCache('not json', nowMs: now), isNull);
      expect(decodeHomeCache('[1,2,3]', nowMs: now), isNull);
      expect(
        decodeHomeCache(
          jsonEncode({'v': kHomeCacheVersion + 1, 'savedAt': now}),
          nowMs: now,
        ),
        isNull,
      );
      expect(
        decodeHomeCache(jsonEncode({'v': kHomeCacheVersion}), nowMs: now),
        isNull,
      );
      expect(
        decodeHomeCache(
          jsonEncode({'v': kHomeCacheVersion, 'savedAt': 'x'}),
          nowMs: now,
        ),
        isNull,
      );
    });

    test('超过 TTL 或时间戳来自「未来」都作废', () {
      final text = encodeHomeCache(_result(), savedAtMs: now);
      expect(
        decodeHomeCache(text, nowMs: now + kHomeCacheTtl.inMilliseconds),
        isNotNull,
      );
      expect(
        decodeHomeCache(text, nowMs: now + kHomeCacheTtl.inMilliseconds + 1),
        isNull,
      );
      expect(
        decodeHomeCache(
          text,
          nowMs: now - kHomeCacheClockSkew.inMilliseconds - 1,
        ),
        isNull,
      );
    });

    test('字段类型不对时跳过坏元素，不抛异常', () {
      final text = jsonEncode({
        'v': kHomeCacheVersion,
        'savedAt': now,
        'classes': [
          'x',
          1,
          {'id': '', 'name': ''},
          {'id': '3', 'name': '动漫'},
        ],
        'items': [
          'x',
          {'id': '', 'name': ''},
          {'id': 'a', 'name': '片'},
        ],
        'page': 'x',
        'pagecount': null,
        'total': 7,
      });
      final entry = decodeHomeCache(text, nowMs: now);
      expect(entry, isNotNull);
      expect(entry!.result.classes.map((c) => c.id), ['3']);
      expect(entry.result.items.map((i) => i.id), ['a']);
      expect(entry.result.page, 0);
      expect(entry.result.pagecount, 0);
      expect(entry.result.total, 7);
      expect(entry.result.homeFallback, isFalse);
    });

    test('items / classes 不是列表时按空处理', () {
      final entry = decodeHomeCache(
        jsonEncode({
          'v': kHomeCacheVersion,
          'savedAt': now,
          'classes': {'a': 1},
          'items': 'x',
        }),
        nowMs: now,
      );
      expect(entry, isNotNull);
      expect(entry!.result.items, isEmpty);
      expect(entry.result.classes, isEmpty);
    });
  });

  group('selectHomeCachePruneTargets', () {
    test('超龄文件一律删除', () {
      final targets = selectHomeCachePruneTargets([
        (
          path: 'old.json',
          modifiedMs: now - kHomeCacheMaxAge.inMilliseconds - 1,
        ),
        (path: 'new.json', modifiedMs: now),
      ], nowMs: now);
      expect(targets, ['old.json']);
    });

    test('只保留最新的 keep 个', () {
      final files = [
        for (var i = 0; i < 5; i++)
          (path: 'f$i.json', modifiedMs: now - i * 1000),
      ];
      final targets = selectHomeCachePruneTargets(files, nowMs: now, keep: 2);
      expect(targets, ['f2.json', 'f3.json', 'f4.json']);
    });

    test('数量不超过上限且都没超龄时什么都不删', () {
      final files = [
        for (var i = 0; i < 3; i++)
          (path: 'f$i.json', modifiedMs: now - i * 1000),
      ];
      expect(selectHomeCachePruneTargets(files, nowMs: now), isEmpty);
    });
  });
}
