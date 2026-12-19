import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/js_spider/esm_transform.dart';
import 'package:kniephos/services/js_spider/js_bootstrap.dart';

/// 新版 drpy2（qist `lib/dual.js`）兼容层回归。
///
/// 线上故障：dual.js 首行 `import {Spider, net} from "catvod"`，MisaTV 没有
/// `catvod` 虚拟模块，`Spider` 退化为 undefined，`class App extends Spider`
/// 抛 `parent class must be constructor`，整批走 dual.js 的 JS 源全部不可用。
///
/// 所有 fixture 一律用**上游 ESM 原文**，测试内显式经 `transformToCjs` 转成
/// CJS 再喂给引擎（与 worker 的 `_invoke` / `_handleModule` 链路一致），不再手写
/// require/module.exports：这样「转换器坏掉」和「兼容层坏掉」能被分开定位。
/// 覆盖链路：`catvod` 虚拟模块、`__pickSpider` 的 class / 旧对象挑选、
/// catvod 网络通道、`__JS_SPIDER__` 跨源清理、装载告警回传与 ESM→CJS 转换。

/// 上游 `https://qist.wyfc.qzz.io/lib/dual.js`（2026-12-13 快照）的 ESM 原文。
/// 保留 `import {Spider, net} from "catvod"`、`class App extends Spider`、
/// `__JS_SPIDER__` 写入与 async legacy 方法；由测试侧 `transformToCjs` 转 CJS。
const _dualLibEsm = r'''
import {Spider, net} from "catvod";

// 3.3.2 的 js/lib/http.js 用顶层 let 定义 req（不是 globalThis.req），
// 所以用 typeof 判断；5.9.3 没有全局 req。
const LEGACY = typeof req === "function";

function isLegacy() {
    return LEGACY;
}

const DEFAULT_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0 Safari/537.36";

function headers(extra) {
    return Object.assign({"User-Agent": DEFAULT_UA}, extra || {});
}

async function http(url, options) {
    const opts = Object.assign({}, options || {});
    opts.headers = headers(opts.headers);
    if (opts.ua) {
        opts.headers["User-Agent"] = opts.ua;
        delete opts.ua;
    }
    if (LEGACY) {
        const res = req(url, opts);
        return res && res.content != null ? String(res.content) : "";
    }
    const res = await net.req(url, opts);
    if (res && res.error) throw new Error(String(res.error));
    return res && res.content != null ? String(res.content) : "";
}

async function getJSON(url, options) {
    return JSON.parse(await http(url, options));
}

// 把一份 async 业务逻辑同时包装成 3.3.2 旧对象和 5.9.3 新类。
function dual(logic) {
    const legacy = {
        init(ext) {
            return logic.init ? logic.init(ext) : undefined;
        },
        async home(filter) {
            return JSON.stringify(await logic.homeContent(filter));
        },
        async homeVod() {
            const data = logic.homeVideoContent ? await logic.homeVideoContent() : {list: []};
            return JSON.stringify(data);
        },
        async category(tid, pg, filter, extend) {
            return JSON.stringify(await logic.categoryContent(tid, pg, filter, extend));
        },
        async detail(id) {
            return JSON.stringify(await logic.detailContent([id]));
        },
        async search(wd, quick, pg) {
            return JSON.stringify(await logic.searchContent(wd, quick, pg || "1"));
        },
        async play(flag, id, flags) {
            return JSON.stringify(await logic.playerContent(flag, id, flags));
        }
    };

    if (LEGACY) {
        // 拼接键名，避免 3.3.2 对 __JS_SPIDER__ 的字符串替换
        globalThis["__JS" + "_SPIDER__"] = legacy;
    }

    class App extends Spider {
        init(ext) {
            return logic.init ? logic.init(ext) : undefined;
        }
        homeContent(filter) {
            return logic.homeContent(filter);
        }
        homeVideoContent() {
            return logic.homeVideoContent ? logic.homeVideoContent() : {list: []};
        }
        categoryContent(tid, pg, filter, extend) {
            return logic.categoryContent(tid, pg, filter, extend);
        }
        detailContent(ids) {
            return logic.detailContent(ids);
        }
        searchContent(wd, quick, pg) {
            return logic.searchContent(wd, quick, pg);
        }
        playerContent(flag, id, vipFlags) {
            return logic.playerContent(flag, id, vipFlags);
        }
    }

    return App;
}

export { isLegacy, DEFAULT_UA, http, getJSON, dual };
''';

/// `lib/dual.js` 在测试宿主里的可解析地址（配合 `_dualModule` 的
/// `import ... from "../lib/dual.js"`，按 api 目录解析成该 URL）。
final _dualLibModules = <String, String>{
  'https://example.com/lib/dual.js': transformToCjs(_dualLibEsm, 'lib/dual.js'),
};

/// 模拟 `js/豆瓣.js`：ESM 形态，`import {dual} from "../lib/dual.js"` +
/// `export default dual(logic)`，验证多模块依赖与默认导出。
const _dualModule = r'''
import {dual} from "../lib/dual.js";

const logic = {
    homeContent: function () {
        return { class: [], list: [{ vod_id: "1", vod_name: "测试" }] };
    },
    categoryContent: function (tid, pg, filter, extend) {
        return { page: pg, pagecount: 1, list: [], class: [] };
    },
    detailContent: function (ids) {
        return { list: [{ vod_id: ids[0] }] };
    },
    searchContent: function (wd, quick, pg) {
        return { list: [{ vod_id: "s1" }] };
    },
    playerContent: function (flag, id, flags) {
        return { parse: 0, url: "https://example.com/a.m3u8" };
    }
};

export default dual(logic);
''';

/// T1 生产路径 fixture：logic.init 读取 `ext.ext`（原文）与 `JSON.parse(ext).k`，
/// 并经 `dual()` 的 legacy 分支装载，验证 `__CATVOD_USED` 下 init 入参为包装对象。
const _dualInitModule = r'''
import {dual} from "../lib/dual.js";

const logic = {
    init: function (ext) {
        globalThis.__got = ext.ext;
        globalThis.__gotType = typeof ext.ext;
        globalThis.__stypeValue = ext.stype;
        globalThis.__parsed = JSON.parse(ext).k;
    },
    homeContent: function () { return { class: [], list: [] }; }
};

export default dual(logic);
''';

/// 5.9 class 路径素材（§11.2.1）：宿主未注入全局 `req` 时，dual.js 的
/// `LEGACY = typeof req === "function"` 为 false，走 `export default class App
/// extends Spider` 分支；logic.home 经 `net.fetch` 取数，验证 Response 形状可用。
const _fetchHomeModule = r'''
import {dual} from "../lib/dual.js";
import {net} from "catvod";

const logic = {
    homeContent: async function () {
        const res = await net.fetch("https://example.com/json");
        const body = await res.text();
        globalThis.__respOk = res.ok;
        globalThis.__respStatus = res.status;
        globalThis.__respTextType = typeof res.text;
        return { class: [], list: [{ vod_id: "1", vod_name: body }] };
    }
};

export default dual(logic);
''';

/// 只导出 class 默认值（不写 `__JS_SPIDER__`），验证 `new` 实例化路径。
const _classModule = r'''
import {Spider} from "catvod";
class App extends Spider {
  constructor() { super(); }
  init(ext) { globalThis.__catvodInit = ext; }
  homeContent() { return { class: [], list: [] }; }
}
export default App;
''';

/// catvod 类源的旧写法：老脚本对整参 `JSON.parse(ext)`，新写法读 `ext.ext`。
/// 宿主改喂 {stype,skey,ext} 后，靠对象上的 toString 让旧写法仍拿到原文。
const _legacyInitModule = r'''
import {Spider} from "catvod";
class App extends Spider {
  init(ext) {
    globalThis.__catvodInit = ext;
    globalThis.__got = JSON.parse(ext).k;
  }
  homeContent() { return { class: [], list: [] }; }
}
export default App;
''';

/// init 内主动抛错：不再被静默吞掉，`__kniephosInitError` 记录错误文本。
const _throwingInitModule = r'''
import {Spider} from "catvod";
class App extends Spider {
  init(ext) { throw new Error("boom"); }
  homeContent() { return { class: [], list: [] }; }
}
export default App;
''';

/// init 抛错 + 运行期方法也抛错：验证运行期错误文本前置 `init 阶段错误: `。
const _throwingInitAndHomeModule = r'''
import {Spider} from "catvod";
class App extends Spider {
  init(ext) { throw new Error("boom"); }
  homeContent() { throw new Error("runtime-fail"); }
}
export default App;
''';

/// T2 回归 pin：完全不用 catvod 的旧源，init 仍收 parsedExt（不是 catvod 包装）。
const _plainInitModule = r'''
export default {
  init: function (ext) {
    globalThis.__plainType = typeof ext;
    globalThis.__plainK = ext.k != null ? ext.k : JSON.parse(ext).k;
    globalThis.__plainStype = ext.stype;
  },
  homeContent: function () { return { class: [], list: [] }; }
};
''';

/// 普通工厂函数（箭头函数不能被 `new`），验证 `new` 失败后回退调用。
const _factoryModule = r'''
export default () => ({
  home: function () { return { class: [], list: [] }; },
  category: function () { return { class: [], list: [] }; }
});
''';

/// 普通 `function` 工厂：函数体带副作用（计数），返回值才是蜘蛛对象。
/// `new` 会直接采用返回的对象，因此不能再回退调用一次，否则计数变成 2。
const _functionFactoryModule = r'''
export default function () {
  globalThis.__factoryRuns = (globalThis.__factoryRuns || 0) + 1;
  return {
    home: function () { return { class: [], list: [] }; },
    category: function () { return { class: [], list: [] }; }
  };
};
''';

/// 旧格式对象默认导出。
const _objectModule = r'''
export default { homeContent: function () { return { class: [], list: [] }; } };
''';

/// 旧格式 `__jsEvalReturn`（优先级最高，不能被新逻辑抢走）。
const _evalReturnModule = r'''
export function __jsEvalReturn() {
  return {
    homeContent: function () { return { class: [], list: [] }; },
    detailContent: function () { return { list: [] }; }
  };
}
''';

/// `__jsEvalReturn` 返回带 init 的对象：验证 isCat 置位路径下 init 也收包装入参。
const _evalReturnInitModule = r'''
export function __jsEvalReturn() {
  return {
    init: function (ext) { globalThis.__catvodInit = ext; },
    homeContent: function () { return { class: [], list: [] }; }
  };
}
''';

/// 默认导出在构造时抛错：验证 __pickSpider 的 catch 不再完全吞掉根因。
const _ctorThrowsModule = r'''
class App {
  constructor() { throw new Error("ctor-boom"); }
  homeContent() { return { class: [], list: [] }; }
}
export default App;
''';

/// 依赖模块缺失（模拟旧版宿主没有 catvod 虚拟模块）：`Spider` 为 undefined，
/// `class App extends Spider` 会抛 `parent class must be constructor`。
const _missingBaseModule = r'''
import {Spider} from "./lib/spider-base.js";
class App extends Spider {
  homeContent() { return { class: [], list: [] }; }
}
export default App;
''';

/// T7 fixture：require 一批不存在的模块（m0 重复一次验证去重），共 21 个不同项，
/// 触发 `__moduleWarn` 的去重与 20 条封顶（第 21 条为 `…(已截断)`）。
String _warnModuleSource() {
  final b = StringBuffer();
  b.writeln('require("./m0.js");');
  b.writeln('require("./m0.js");');
  for (var i = 1; i <= 20; i++) {
    b.writeln('require("./m$i.js");');
  }
  b.writeln(
    'export default { homeContent: function () { return { class: [], list: [] }; } };',
  );
  return b.toString();
}

void main() {
  final bridge = _preloadQuickJsBridge();
  final skipReason = bridge == null
      ? '未找到 quickjs_c_bridge.dll（flutter_js 原生库缺失）'
      : null;

  // CI 只跑 windows-latest（.github/workflows/build.yml）。Windows 上若桥加载失败，
  // 必须报错而不是静默 skip，否则 catvod 兼容层在 CI 里是零覆盖；本机缺 dll 属环境
  // 问题，保持 skip 并说明原因，避免本地全量测试因此变红。
  setUpAll(() {
    if (Platform.isWindows && Platform.environment['CI'] == 'true') {
      expect(bridge, isNotNull, reason: 'Windows 上 quickjs_c_bridge.dll 必须可用');
    } else if (bridge == null) {
      stderr.writeln(
        '[js_catvod_compat_test] $skipReason，本组用例整体 skip；'
        'CI=true 时会改为失败。',
      );
    }
  });

  // 与 worker 的 _createRuntime 一致：注册 __net / __module / __b64d / __b64e，
  // 让脚本真的走宿主桥（buffer:2 的 base64 解码依赖 __b64d）。
  QuickJsRuntime2 newRuntime({
    Map<String, String> modules = const {},
    void Function(String spec)? onModule,
  }) {
    final js = QuickJsRuntime2();
    js.enableHandlePromises();
    final channels = _channelsOf(js);
    channels['__net'] = (dynamic payload) => _netChannel(payload);
    channels['__module'] = (dynamic payload) {
      final spec = payload is Map ? '${payload['spec'] ?? ''}' : '';
      onModule?.call(spec);
      return _moduleChannel(payload, modules);
    };
    channels['__b64d'] = (dynamic payload) {
      final s = payload is Map ? '${payload['s'] ?? ''}' : '';
      try {
        return latin1.decode(base64.decode(s));
      } catch (_) {
        return '';
      }
    };
    channels['__b64e'] = (dynamic payload) {
      final s = payload is Map ? '${payload['s'] ?? ''}' : '';
      return base64.encode(utf8.encode(s));
    };
    final r = js.evaluate(spiderJsBootstrap, name: 'kniephos:bootstrap');
    expect(r.isError, isFalse, reason: r.stringResult);
    return js;
  }

  /// 求值一个返回 Promise<string> 的脚本并把结果解析成 Map。
  Future<Map<String, dynamic>> evalJson(
    QuickJsRuntime2 js,
    String script,
  ) async {
    final pending = js.evaluate(script, name: 'kniephos:test');
    expect(pending.isError, isFalse, reason: pending.stringResult);
    final resolved = await js.handlePromise(
      pending,
      timeout: const Duration(seconds: 10),
    );
    expect(resolved.isError, isFalse, reason: resolved.stringResult);
    return jsonDecode(resolved.stringResult) as Map<String, dynamic>;
  }

  Map<String, dynamic> init(
    QuickJsRuntime2 js,
    String source,
    String api, {
    String? ext,
  }) {
    // 复刻 worker 的注入方式（js_spider_worker.dart:139、:142、:146）：
    // 先 transformToCjs 把 ESM 转 CJS，ext 编码一次，再整体编码成 JS 字符串字面量。
    final cjs = transformToCjs(source, api);
    final r = js.evaluate(
      'globalThis.__kniephosInitSpider('
      '${jsonEncode(cjs)}, ${jsonEncode(api)}, '
      '${jsonEncode(jsonEncode(ext ?? ''))}, true)',
    );
    expect(r.isError, isFalse, reason: r.stringResult);
    return jsonDecode(r.stringResult) as Map<String, dynamic>;
  }

  group('catvod 虚拟模块', () {
    test('导出可 extends 的 Spider 与网络通道', () {
      final js = newRuntime();
      final r = js.evaluate(r'''
(function () {
  var cv = require("catvod");
  var extended = false;
  try {
    class T extends cv.Spider {}
    new T();
    extended = true;
  } catch (e) {}
  return JSON.stringify({
    spider: typeof cv.Spider,
    netReq: typeof cv.net.req,
    netFetch: typeof cv.net.fetch,
    req: typeof cv.req,
    http: typeof cv.http,
    extended: extended,
    singleton: require("catvod") === cv
  });
})()
''');
      expect(r.isError, isFalse, reason: r.stringResult);
      final out = jsonDecode(r.stringResult) as Map<String, dynamic>;
      expect(out['spider'], 'function');
      expect(out['netReq'], 'function');
      expect(out['netFetch'], 'function');
      expect(out['req'], 'function');
      expect(out['http'], 'function');
      expect(out['extended'], isTrue);
      expect(out['singleton'], isTrue);
    });

    test('同名 catvod.js 取不到源码时回退虚拟模块', () {
      final js = newRuntime();
      final r = js.evaluate(r'''
(function () {
  var a = require("./catvod.js");
  var b = require("https://example.com/lib/catvod.js");
  var c = require("./lib/catvod.js?v=1");
  return JSON.stringify({ same: a === b && b === c, spider: typeof a.Spider });
})()
''');
      expect(r.isError, isFalse, reason: r.stringResult);
      final out = jsonDecode(r.stringResult) as Map<String, dynamic>;
      expect(out['same'], isTrue);
      expect(out['spider'], 'function');
    });

    test('同名的真实 catvod.js 优先于虚拟模块', () {
      final js = newRuntime(
        modules: const {
          'https://example.com/lib/catvod.js':
              'module.exports.marker = "real";',
        },
      );
      final r = js.evaluate(r'''
(function () {
  var m = require("https://example.com/lib/catvod.js");
  return JSON.stringify({ marker: m.marker || null, spider: typeof m.Spider });
})()
''');
      expect(r.isError, isFalse, reason: r.stringResult);
      final out = jsonDecode(r.stringResult) as Map<String, dynamic>;
      // 文件型说明符先按真实源码加载，不再被虚拟模块拦截。
      expect(out['marker'], 'real');
      expect(out['spider'], 'undefined');
    });

    test('裸 catvod.js 直接命中虚拟模块，不走宿主模块通道', () {
      final calls = <String>[];
      final js = newRuntime(
        modules: const {'catvod.js': 'module.exports.marker = "real";'},
        onModule: calls.add,
      );
      final r = js.evaluate(r'''
(function () {
  var m = require("catvod.js");
  return JSON.stringify({ marker: m.marker || null, spider: typeof m.Spider });
})()
''');
      expect(r.isError, isFalse, reason: r.stringResult);
      final out = jsonDecode(r.stringResult) as Map<String, dynamic>;
      // 裸说明符是模块名而非文件路径：不查宿主，也不会被同名真实文件抢走，
      // 避免站点不可达时多等一次最长 20s 的模块抓取。
      expect(out['marker'], isNull);
      expect(out['spider'], 'function');
      expect(calls, isEmpty);
    });

    test('路径型 catvod.js 回退结果被缓存，重复 require 只问宿主一次', () {
      final calls = <String>[];
      final js = newRuntime(
        modules: const {
          'https://example.com/lib/a.js':
              'module.exports.cv = require("./catvod.js");',
          'https://example.com/lib/b.js':
              'module.exports.cv = require("./catvod.js");',
        },
        onModule: calls.add,
      );
      final r = js.evaluate(r'''
(function () {
  var a = require("https://example.com/lib/a.js");
  var b = require("https://example.com/lib/b.js");
  return JSON.stringify({
    same: a.cv === b.cv,
    spider: typeof a.cv.Spider
  });
})()
''');
      expect(r.isError, isFalse, reason: r.stringResult);
      final out = jsonDecode(r.stringResult) as Map<String, dynamic>;
      expect(out['same'], isTrue);
      expect(out['spider'], 'function');
      expect(calls.where((s) => s == './catvod.js').length, 1);
    });

    test('依赖模块缺失时报 parent class 错误（线上故障文本）', () {
      final js = newRuntime();
      final out = init(
        js,
        _missingBaseModule,
        'https://example.com/js/broken.js',
      );
      expect(out['ok'], isFalse);
      expect('${out['error']}', contains('parent class'));
    });
  }, skip: skipReason);

  group('新版 dual.js 源初始化', () {
    test('class 继承 Spider 后按 legacy 对象装载为 drpy', () {
      final js = newRuntime(modules: _dualLibModules);
      final out = init(js, _dualModule, 'https://example.com/js/douban.js');
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect(out['style'], 'drpy');
    });

    test('legacy 的 async 方法经 __kniephosInvoke 能取回 JSON 结果', () async {
      final js = newRuntime(modules: _dualLibModules);
      final out = init(js, _dualModule, 'https://example.com/js/douban.js');
      expect(out['ok'], isTrue, reason: '${out['error']}');
      final pending = js.evaluate(
        'globalThis.__kniephosInvoke("home", [true])',
      );
      final resolved = await js.handlePromise(
        pending,
        timeout: const Duration(seconds: 10),
      );
      final data = jsonDecode(resolved.stringResult) as Map<String, dynamic>;
      expect(data['list'], isA<List<dynamic>>());
      expect((data['list'] as List<dynamic>).first['vod_name'], '测试');
    });

    test('T1 生产路径：ESM dual.js 的 legacy init 收 {stype,skey,ext}', () {
      final js = newRuntime(modules: _dualLibModules);
      final out = init(
        js,
        _dualInitModule,
        'https://example.com/js/douban_init.js',
        ext: '{"k":7}',
      );
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect(out['style'], 'drpy');
      final got = js.evaluate('String(globalThis.__got)');
      expect(got.stringResult, '{"k":7}');
      final gotType = js.evaluate('String(globalThis.__gotType)');
      expect(gotType.stringResult, 'string', reason: 'ext.ext 应是解码后的原文');
      final stype = js.evaluate('String(globalThis.__stypeValue)');
      expect(stype.stringResult, '3');
      final parsed = js.evaluate('String(globalThis.__parsed)');
      expect(parsed.stringResult, '7');
    });

    test('T2 非 catvod 源 init 收 parsedExt（不含 catvod 包装字段）', () {
      final js = newRuntime();
      final out = init(
        js,
        _plainInitModule,
        'https://example.com/js/plain.js',
        ext: '{"k":7}',
      );
      expect(out['ok'], isTrue, reason: '${out['error']}');
      // 宿主 ext 二次编码后，parsedExt 是解码一次的原文（字符串），旧写法 JSON.parse 仍得对象。
      final type = js.evaluate('String(globalThis.__plainType)');
      expect(type.stringResult, 'string');
      final k = js.evaluate('String(globalThis.__plainK)');
      expect(k.stringResult, '7');
      final stype = js.evaluate('String(globalThis.__plainStype)');
      expect(stype.stringResult, 'undefined', reason: '非 catvod 源不应收到包装字段');
    });

    test('只导出 class 时用 new 实例化并按方法集判为 hiker', () {
      final js = newRuntime();
      final out = init(js, _classModule, 'https://example.com/js/class.js');
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect(out['style'], 'hiker');
      final initArg = js.evaluate('JSON.stringify(globalThis.__catvodInit)');
      expect(initArg.isError, isFalse, reason: initArg.stringResult);
      final arg = jsonDecode(initArg.stringResult) as Map<String, dynamic>;
      expect(arg['stype'], 3);
      expect(arg['skey'], '');
    });

    test('旧写法 init(ext){JSON.parse(ext)} 仍能拿到 ext 原文', () {
      final js = newRuntime();
      final out = init(
        js,
        _legacyInitModule,
        'https://example.com/js/legacy_init.js',
        ext: '{"k":7}',
      );
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect(out['style'], 'hiker');
      final got = js.evaluate('String(globalThis.__got)');
      expect(got.isError, isFalse, reason: got.stringResult);
      expect(got.stringResult, '7');
      final stype = js.evaluate('String(globalThis.__catvodInit.stype)');
      expect(stype.isError, isFalse, reason: stype.stringResult);
      expect(stype.stringResult, '3');
      final extText = js.evaluate('String(globalThis.__catvodInit.ext)');
      expect(extText.isError, isFalse, reason: extText.stringResult);
      expect(extText.stringResult, '{"k":7}', reason: 'arg.ext 应是解码后的原文，不能带转义');
      final extType = js.evaluate('typeof globalThis.__catvodInit.ext');
      expect(extType.isError, isFalse, reason: extType.stringResult);
      expect(extType.stringResult, 'string', reason: 'arg.ext 应是原文字符串而非解析后的对象');
    });

    test('__jsEvalReturn 源的 init 收 {stype,skey,ext} 包装（isCat 置位路径）', () {
      final js = newRuntime();
      final out = init(
        js,
        _evalReturnInitModule,
        'https://example.com/js/eval_init.js',
        ext: '{"k":9}',
      );
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect(out['style'], 'hiker');
      final initArg = js.evaluate('JSON.stringify(globalThis.__catvodInit)');
      expect(initArg.isError, isFalse, reason: initArg.stringResult);
      final arg = jsonDecode(initArg.stringResult) as Map<String, dynamic>;
      expect(arg['stype'], 3);
      expect(arg['skey'], '');
      final extText = js.evaluate('String(globalThis.__catvodInit.ext)');
      expect(extText.isError, isFalse, reason: extText.stringResult);
      expect(extText.stringResult, '{"k":9}');
      final extType = js.evaluate('typeof globalThis.__catvodInit.ext');
      expect(extType.stringResult, 'string');
    });

    test('T8 init 内抛错：回传 initError，且下一次 init 前被清', () {
      final js = newRuntime();
      final out = init(
        js,
        _throwingInitModule,
        'https://example.com/js/throw_init.js',
      );
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect(out['style'], 'hiker');
      expect('${out['initError']}', contains('boom'));
      final err = js.evaluate('String(globalThis.__kniephosInitError || "")');
      expect(err.isError, isFalse, reason: err.stringResult);
      expect(err.stringResult, contains('boom'));

      // 换一个不抛错的源：__kniephosInitError 在新一轮 init 开头被重置。
      final next = init(js, _objectModule, 'https://example.com/js/clean.js');
      expect(next['ok'], isTrue, reason: '${next['error']}');
      expect(next['initError'], isNull);
      final cleared = js.evaluate(
        'String(globalThis.__kniephosInitError || "")',
      );
      expect(cleared.stringResult, isEmpty);
    });

    test('init 抛错后运行期方法报错文本前置「init 阶段错误」', () async {
      final js = newRuntime();
      final out = init(
        js,
        _throwingInitAndHomeModule,
        'https://example.com/js/init_then_runtime.js',
      );
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect('${out['initError']}', contains('boom'));
      final pending = js.evaluate(
        'globalThis.__kniephosInvoke("home", [true])',
      );
      final resolved = await js.handlePromise(
        pending,
        timeout: const Duration(seconds: 10),
      );
      final data = jsonDecode(resolved.stringResult) as Map<String, dynamic>;
      expect('${data['__error']}', contains('init 阶段错误'));
      expect('${data['__error']}', contains('runtime-fail'));
    });

    test('T7 warnings 回传：模块失败收集、去重并封顶', () {
      final js = newRuntime();
      final out = init(
        js,
        _warnModuleSource(),
        'https://example.com/js/warn.js',
      );
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect(out['initError'], isNull);
      final warnings = (out['warnings'] as List<dynamic>).cast<String>();
      expect(warnings, isNotEmpty);
      expect(warnings.first, contains('[module]'));
      // 21 个不同失败各 1 条，第 21 条为截断标记。
      expect(warnings.length, 21);
      expect(warnings.last, '…(已截断)');
      // 重复 require 同一缺失模块只记一次。
      expect(warnings.where((w) => w.contains('m0.js')).length, 1);
    });

    test('默认导出构造失败时最终错误文本带根因', () {
      final js = newRuntime();
      final cjs = transformToCjs(
        _ctorThrowsModule,
        'https://example.com/js/ctor_throw.js',
      );
      final r = js.evaluate(
        'globalThis.__kniephosInitSpider('
        '${jsonEncode(cjs)}, ${jsonEncode('https://example.com/js/ctor_throw.js')}, '
        '${jsonEncode(jsonEncode(''))}, true)',
      );
      expect(r.isError, isFalse, reason: r.stringResult);
      final out = jsonDecode(r.stringResult) as Map<String, dynamic>;
      expect(out['ok'], isFalse);
      expect('${out['error']}', contains('脚本未导出'));
      expect('${out['error']}', contains('ctor-boom'));
    });

    test('普通工厂函数（不能 new）回退为调用', () {
      final js = newRuntime();
      final out = init(js, _factoryModule, 'https://example.com/js/factory.js');
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect(out['style'], 'drpy');
    });

    test('普通 function 工厂的函数体只执行一次', () {
      final js = newRuntime();
      final out = init(
        js,
        _functionFactoryModule,
        'https://example.com/js/fn_factory.js',
      );
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect(out['style'], 'drpy');
      final runs = js.evaluate('String(globalThis.__factoryRuns || 0)');
      expect(runs.stringResult, '1');
    });

    test('同 URL 二次 init 仍能装载并调用', () async {
      final js = newRuntime(modules: _dualLibModules);
      final first = init(js, _dualModule, 'https://example.com/js/same.js');
      expect(first['ok'], isTrue, reason: '${first['error']}');
      // 模块缓存以 URL 为 key：第二次 init 复用已求值的模块体，legacy 对象不会
      // 重建（N1 已知限制；生产上 worker 每次带 script 重建运行时）。这里只保证
      // 不崩、且仍能调用（此时由 class 分支接管）。
      final second = init(js, _dualModule, 'https://example.com/js/same.js');
      expect(second['ok'], isTrue, reason: '${second['error']}');
      final pending = js.evaluate(
        'globalThis.__kniephosInvoke("home", [true])',
      );
      final resolved = await js.handlePromise(
        pending,
        timeout: const Duration(seconds: 10),
      );
      final data = jsonDecode(resolved.stringResult) as Map<String, dynamic>;
      expect((data['list'] as List<dynamic>).first['vod_name'], '测试');
    });
  }, skip: skipReason);

  // §11.2.1：本环境无法跑 GUI 真机 + 真实源，改用等价自动化用例模拟「临时去掉
  // G.req」——删掉宿主注入的全局 req 后，dual.js 走 5.9 class 分支，同一源 home
  // 端到端跑通并确认 net.fetch / Response 形状可用；不改 js_bootstrap.dart 生产代码。
  group('5.9 class 路径（去掉全局 req）', () {
    test('去 req 后同一源 home 端到端，net.fetch Response 形状可用', () async {
      final js = newRuntime(modules: _dualLibModules);
      // 去掉 G.req（js_bootstrap.dart:189 注入点）：dual.js 的
      // `LEGACY = typeof req === "function"` 因此为 false，走
      // `export default class App extends Spider` 的 5.9 分支。
      final del = js.evaluate('delete globalThis.req');
      expect(del.isError, isFalse, reason: del.stringResult);
      final legacy = js.evaluate('String(typeof req === "function")');
      expect(legacy.isError, isFalse, reason: legacy.stringResult);
      expect(
        legacy.stringResult,
        'false',
        reason: '去 req 后应走 class（非 legacy）路径',
      );

      final out = init(js, _fetchHomeModule, 'https://example.com/js/five9.js');
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect(
        out['style'],
        'hiker',
        reason: 'class 分支的 App 有 homeContent，判为 hiker',
      );

      // class 分支下源 home 端到端跑通：logic.homeContent 经 net.fetch 取数。
      final pending = js.evaluate(
        'globalThis.__kniephosInvoke("home", [true])',
      );
      final resolved = await js.handlePromise(
        pending,
        timeout: const Duration(seconds: 10),
      );
      final data = jsonDecode(resolved.stringResult) as Map<String, dynamic>;
      expect((data['list'] as List<dynamic>).first['vod_name'], '{"ok":1}');

      // net.fetch 的 Response 形状经 class 分支可用。
      expect(js.evaluate('String(globalThis.__respOk)').stringResult, 'true');
      expect(
        js.evaluate('String(globalThis.__respStatus)').stringResult,
        '200',
      );
      expect(
        js.evaluate('String(globalThis.__respTextType)').stringResult,
        'function',
      );
    });
  }, skip: skipReason);

  group('catvod 网络通道', () {
    test('T3 net.req 返回 Promise：.then 与 await 均可用', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  var net = require("catvod").net;
  var p = net.req("https://example.com/json");
  if (!p || typeof p.then !== "function") {
    return JSON.stringify({ promise: false });
  }
  return p.then(function (res) {
    return JSON.stringify({
      promise: true,
      status: res.status,
      content: res.content
    });
  });
})()
''');
      expect(out['promise'], isTrue);
      expect(out['status'], 200);
      expect(out['content'], '{"ok":1}');
    });

    test('T3b net.req 同步抛错转 reject', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  var net = require("catvod").net;
  var circular = {};
  circular.self = circular;
  return net.req("https://example.com/json", { data: circular, postType: "json" }).then(
    function () { return JSON.stringify({ rejected: false }); },
    function (e) { return JSON.stringify({ rejected: true, error: String((e && e.message) || e) }); }
  );
})()
''');
      expect(out['rejected'], isTrue);
    });

    test('T4 net.req 传输失败：resolve 且 error/ok 非枚举', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  return require("catvod").net.req("https://example.com/fail").then(function (res) {
    return JSON.stringify({
      status: res.status,
      ok: res.ok,
      error: res.error ? String(res.error) : null,
      keys: Object.keys(res)
    });
  });
})()
''');
      expect(out['status'], 0);
      expect(out['ok'], isFalse);
      expect('${out['error']}', contains('请求失败'));
      final keys = (out['keys'] as List<dynamic>).cast<String>();
      expect(keys.contains('error'), isFalse, reason: 'error 必须非枚举');
      expect(keys.contains('ok'), isFalse, reason: 'ok 必须非枚举');
    });

    test('T10 全局 req 不补 error/ok；catvod 路径非枚举补写', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  var g = req("");
  var gHasOk = Object.prototype.hasOwnProperty.call(g, "ok");
  var gHasError = Object.prototype.hasOwnProperty.call(g, "error");
  return require("catvod").net.req("").then(function (res) {
    return JSON.stringify({
      globalHasOk: gHasOk,
      globalHasError: gHasError,
      globalKeys: Object.keys(g),
      catError: res.error ? String(res.error) : null,
      catOk: res.ok,
      catKeys: Object.keys(res)
    });
  });
})()
''');
      expect(out['globalHasOk'], isFalse);
      expect(out['globalHasError'], isFalse);
      final gKeys = (out['globalKeys'] as List<dynamic>).cast<String>();
      expect(gKeys.contains('ok'), isFalse);
      expect(gKeys.contains('error'), isFalse);
      expect('${out['catError']}', contains('请求失败'));
      expect(out['catOk'], isFalse);
      final cKeys = (out['catKeys'] as List<dynamic>).cast<String>();
      expect(cKeys.contains('error'), isFalse, reason: 'catvod error 非枚举');
      expect(cKeys.contains('ok'), isFalse, reason: 'catvod ok 非枚举');
    });

    test('net.fetch 返回带 text()/json()/ok 的 Response 形状', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  return require("catvod").net.fetch("https://example.com/json").then(function (r) {
    return r.text().then(function (body) {
      return JSON.stringify({
        ok: r.ok,
        status: r.status,
        text: typeof r.text,
        json: typeof r.json,
        body: body
      });
    });
  });
})()
''');
      expect(out['ok'], isTrue);
      expect(out['status'], 200);
      expect(out['text'], 'function');
      expect(out['json'], 'function');
      expect(out['body'], '{"ok":1}');
    });

    test('net.fetch 的 Response 提供 arrayBuffer/blob/clone/body', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  return require("catvod").net.fetch("https://example.com/json").then(function (r) {
    return r.arrayBuffer().then(function (buf) {
      return r.blob().then(function (b) {
        return r.clone().text().then(function (t) {
          return JSON.stringify({
            bytes: new Uint8Array(buf).length,
            head: new Uint8Array(buf)[0],
            blobSize: b.size,
            blobType: b.type,
            body: r.body,
            cloneText: t,
            types: [typeof r.arrayBuffer, typeof r.blob, typeof r.clone].join(",")
          });
        });
      });
    });
  });
})()
''');
      expect(out['bytes'], 8);
      expect(out['head'], 123);
      expect(out['blobSize'], 8);
      expect(out['blobType'], 'application/json');
      expect(out['body'], isNull);
      expect(out['cloneText'], '{"ok":1}');
      expect(out['types'], 'function,function,function');
    });

    test('net.fetch 的 arrayBuffer 按 UTF-8 编码（含多字节与代理对）', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  return require("catvod").net.fetch("https://example.com/utf8").then(function (r) {
    return r.arrayBuffer().then(function (buf) {
      var bytes = [];
      var view = new Uint8Array(buf);
      for (var i = 0; i < view.length; i++) bytes.push(view[i]);
      return require("catvod").net.fetch("https://example.com/empty").then(function (r2) {
        return r2.arrayBuffer().then(function (buf2) {
          return JSON.stringify({ bytes: bytes, emptyLen: buf2.byteLength });
        });
      });
    });
  });
})()
''');
      // 中=E4 B8 AD，A=41，😀=F0 9F 98 80
      expect(out['bytes'], [0xE4, 0xB8, 0xAD, 0x41, 0xF0, 0x9F, 0x98, 0x80]);
      expect(out['emptyLen'], 0);
    });

    test('net.fetch 的 blob 用字节计 size，type 取 content-type', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  return require("catvod").net.fetch("https://example.com/utf8").then(function (r) {
    return r.blob().then(function (b) {
      return b.text().then(function (t) {
        return b.arrayBuffer().then(function (buf) {
          return require("catvod").net.fetch("https://example.com/empty").then(function (r2) {
            return r2.blob().then(function (b2) {
              return JSON.stringify({
                size: b.size,
                type: b.type,
                text: t,
                chars: t.length,
                bytes: new Uint8Array(buf).length,
                emptySize: b2.size,
                emptyType: b2.type
              });
            });
          });
        });
      });
    });
  });
})()
''');
      expect(out['size'], 8);
      expect(out['chars'], 4);
      expect(out['bytes'], 8);
      expect(out['type'], 'text/plain; charset=utf-8');
      expect(out['text'], '中A😀');
      expect(out['emptySize'], 0);
      expect(out['emptyType'], 'text/plain');
    });

    test('net.fetch 传输失败时 reject', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  return require("catvod").net.fetch("https://example.com/fail").then(
    function () { return JSON.stringify({ rejected: false }); },
    function (e) { return JSON.stringify({ rejected: true, error: String((e && e.message) || e) }); }
  );
})()
''');
      expect(out['rejected'], isTrue);
      expect('${out['error']}', contains('请求失败'));
    });

    test('ok 按 Web 语义：只有 200–299 为 true', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  var net = require("catvod").net;
  function pick(r) { return { ok: r.ok, status: r.status }; }
  return net.fetch("https://example.com/status304").then(function (a) {
    return net.fetch("https://example.com/status0").then(function (b) {
      return net.fetch("https://example.com/json").then(function (c) {
        return JSON.stringify({ a: pick(a), b: pick(b), c: pick(c) });
      });
    });
  });
})()
''');
      // 304：宿主 __net 的 ok 口径（2xx+3xx）为 true，但 catvod Response 必须判 false。
      final a = out['a'] as Map<String, dynamic>;
      expect(a['status'], 304);
      expect(a['ok'], isFalse);
      // status=0 且响应体无 ok 字段：不能因为 0 !== false 就当成成功。
      final b = out['b'] as Map<String, dynamic>;
      expect(b['status'], 0);
      expect(b['ok'], isFalse);
      final c = out['c'] as Map<String, dynamic>;
      expect(c['status'], 200);
      expect(c['ok'], isTrue);
    });

    test('net.fetch 只带 headers/timeout 正常返回（已无 buffer 守卫）', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  return require("catvod").net.fetch("https://example.com/json", {
    headers: { a: "b" },
    timeout: 3
  }).then(function (r) {
    return JSON.stringify({ ok: r.ok, status: r.status });
  });
})()
''');
      expect(out['ok'], isTrue);
      expect(out['status'], 200);
    });

    test('T5 net.fetch buffer:1：content 置空、text/json 拒绝、字节直通', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  var net = require("catvod").net;
  return net.fetch("https://example.com/bytes", { buffer: 1 }).then(function (r) {
    var content = r.content;
    return r.text().then(
      function () { return JSON.stringify({ textRejected: false }); },
      function (e) {
        return r.json().then(
          function () { return JSON.stringify({ jsonRejected: false }); },
          function () {
            return r.arrayBuffer().then(function (buf) {
              return r.blob().then(function (b) {
                var view = new Uint8Array(buf);
                var arr = [];
                for (var i = 0; i < view.length; i++) arr.push(view[i]);
                return JSON.stringify({
                  textRejected: true,
                  jsonRejected: true,
                  msg: String((e && e.message) || e),
                  content: content,
                  bytes: arr,
                  blobSize: b.size
                });
              });
            });
          }
        );
      }
    );
  });
})()
''');
      expect(out['textRejected'], isTrue);
      expect(out['jsonRejected'], isTrue);
      expect('${out['msg']}', contains('arrayBuffer'));
      expect(out['content'], '');
      expect(out['bytes'], [1, 2, 3]);
      expect(out['blobSize'], 3);
    });

    test(
      'T5b net.fetch buffer:2：content 为 base64、arrayBuffer 还原字节、text 拒绝',
      () async {
        final js = newRuntime();
        final out = await evalJson(js, r'''
(function () {
  var net = require("catvod").net;
  return net.fetch("https://example.com/bytes", { buffer: 2 }).then(function (r) {
    var content = r.content;
    return r.text().then(
      function () { return JSON.stringify({ textRejected: false }); },
      function (e) {
        return r.arrayBuffer().then(function (buf) {
          var view = new Uint8Array(buf);
          var arr = [];
          for (var i = 0; i < view.length; i++) arr.push(view[i]);
          return JSON.stringify({
            textRejected: true,
            msg: String((e && e.message) || e),
            content: content,
            bytes: arr
          });
        });
      }
    );
  });
})()
''');
        expect(out['textRejected'], isTrue);
        expect('${out['msg']}', contains('arrayBuffer'));
        expect(out['content'], 'AQID');
        expect(out['bytes'], [1, 2, 3]);
      },
    );

    test('arrayBuffer 对孤立代理项输出 U+FFFD，与 TextEncoder 一致', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  var net = require("catvod").net;
  function bytes(url) {
    return net.fetch(url).then(function (r) {
      return r.arrayBuffer().then(function (buf) {
        var view = new Uint8Array(buf);
        var out = [];
        for (var i = 0; i < view.length; i++) out.push(view[i]);
        return out;
      });
    });
  }
  return bytes("https://example.com/solo-high").then(function (a) {
    return bytes("https://example.com/solo-low").then(function (b) {
      return bytes("https://example.com/solo-pair").then(function (c) {
        return bytes("https://example.com/utf8").then(function (d) {
          return JSON.stringify({ high: a, low: b, pair: c, emoji: d });
        });
      });
    });
  });
})()
''');
      expect(out['high'], [0xEF, 0xBF, 0xBD]);
      expect(out['low'], [0xEF, 0xBF, 0xBD]);
      expect(out['pair'], [0x61, 0xEF, 0xBF, 0xBD, 0xEF, 0xBF, 0xBD, 0x62]);
      expect(out['emoji'], [0xE4, 0xB8, 0xAD, 0x41, 0xF0, 0x9F, 0x98, 0x80]);
    });

    test('clone 复用同一 headers 引用，get/ok/status 一致', () async {
      final js = newRuntime();
      final out = await evalJson(js, r'''
(function () {
  return require("catvod").net.fetch("https://example.com/json").then(function (r) {
    var c = r.clone();
    return JSON.stringify({
      same: r.headers === c.headers,
      type: c.headers.get("content-type"),
      ok: c.ok === r.ok,
      status: c.status === r.status
    });
  });
})()
''');
      expect(out['same'], isTrue);
      expect(out['type'], 'application/json');
      expect(out['ok'], isTrue);
      expect(out['status'], isTrue);
    });

    test('mock 通道对齐 worker：空 URL 短路与说明符去 query', () async {
      final js = newRuntime(
        modules: const {
          'https://example.com/lib/dep.js': 'module.exports.v = 42;',
        },
      );
      final out = await evalJson(js, r'''
(function () {
  return require("catvod").net.req("").then(function (raw) {
    var dep = require("https://example.com/lib/dep.js?v=1&x=2");
    return JSON.stringify({
      hasStatus: Object.prototype.hasOwnProperty.call(raw, "status"),
      status: raw.status == null ? null : raw.status,
      ok: raw.ok,
      dep: dep.v == null ? null : dep.v
    });
  });
})()
''');
      // 空 URL 与 worker 一致：响应体不带 status；catvod 路径补非枚举 error/ok=false。
      expect(out['hasStatus'], isFalse);
      expect(out['status'], isNull);
      expect(out['ok'], isFalse);
      // 带 query 的说明符按去参后的路径命中同一模块（worker 的 _cleanSpec 口径）。
      expect(out['dep'], 42);
    });

    test('dual.js 非 legacy 分支：请求失败抛「请求失败」而不是 JSON.parse 空串', () async {
      final js = newRuntime(
        modules: {'dual.js': transformToCjs(_dualLibEsm, 'dual.js')},
      );
      final out = await evalJson(js, r'''
(function () {
  // dual.js 用 typeof req 判断宿主版本；隐藏全局 req 走 CatVod 5.9.x 分支。
  delete globalThis.req;
  return require("dual.js").getJSON("https://example.com/fail").then(function (v) {
    return JSON.stringify({ ok: true, value: v });
  }, function (e) {
    return JSON.stringify({ ok: false, error: String((e && e.message) || e) });
  });
})()
''');
      expect(out['ok'], isFalse);
      expect('${out['error']}', contains('请求失败'));
    });

    test('dual.js legacy 分支：全局 req 存在时传输失败仍是 JSON.parse 空串', () async {
      final js = newRuntime(
        modules: {'dual.js': transformToCjs(_dualLibEsm, 'dual.js')},
      );
      final out = await evalJson(js, r'''
(function () {
  // bootstrap 注入了全局 req（js_bootstrap.dart:173），dual.js 的
  // `LEGACY = typeof req === "function"` 因此为 true，legacy 分支只读 res.content。
  var lib = require("dual.js");
  return lib.getJSON("https://example.com/fail").then(function (v) {
    return JSON.stringify({ legacy: lib.isLegacy(), ok: true, value: v });
  }, function (e) {
    return JSON.stringify({
      legacy: lib.isLegacy(),
      ok: false,
      error: String((e && e.message) || e)
    });
  });
})()
''');
      expect(out['legacy'], isTrue);
      expect(out['ok'], isFalse);
      // 现状（R1 已知限制）：错误来自 JSON.parse('')，而非 catvod 路径补的 error 字段。
      expect('${out['error']}', isNot(contains('请求失败')));
    });
  }, skip: skipReason);

  group('ESM→CJS 转换回归', () {
    test('T9 import 各形态与 export 尾置赋值', () {
      final cjs = transformToCjs(
        'import * as BUILTIN from "catvod";\n'
            'import def, { A, B as C } from "./x.js";\n'
            'import D from "./y.js";\n'
            'import "./z.js";\n'
            'export default dual(logic);\n'
            'export function foo() { return 1; }\n'
            'export const bar = 2;\n'
            'export { A, C };\n',
        'test.js',
      );
      expect(cjs, contains('const BUILTIN = require("catvod");'));
      expect(cjs, contains('require("./x.js")'));
      expect(cjs, contains('const A = _m0["A"];'));
      expect(cjs, contains('const C = _m0["B"];'));
      expect(cjs, contains('require("./y.js")'));
      expect(cjs, contains('require("./z.js");'));
      expect(cjs, contains('module.exports.default = dual(logic);'));
      expect(cjs, contains('module.exports["foo"] = foo;'));
      expect(cjs, contains('module.exports["bar"] = bar;'));
      expect(cjs, contains('module.exports["A"] = A;'));
      expect(cjs, contains('module.exports["C"] = C;'));
      expect(cjs, isNot(contains('import ')));
      expect(cjs, isNot(contains('export default')));
    });

    test('T9 export * from 抛 EsmTransformException', () {
      expect(
        () => transformToCjs('export * from "./x.js";', 'x.js'),
        throwsA(isA<EsmTransformException>()),
      );
    });

    test('转换后的 ESM 模块可运行时装载：export const/function', () {
      final js = newRuntime(
        modules: {
          'https://example.com/lib/dep.js': transformToCjs(
            'export const answer = 42;\n'
                'export function ping() { return "pong"; }\n',
            'dep.js',
          ),
        },
      );
      final r = js.evaluate(r'''
(function () {
  var dep = require("https://example.com/lib/dep.js");
  return JSON.stringify({ answer: dep.answer, ping: dep.ping() });
})()
''');
      expect(r.isError, isFalse, reason: r.stringResult);
      final out = jsonDecode(r.stringResult) as Map<String, dynamic>;
      expect(out['answer'], 42);
      expect(out['ping'], 'pong');
    });

    test('转换后 export default 函数/类经 default 取出', () {
      final js = newRuntime(
        modules: {
          'https://example.com/lib/fn.js': transformToCjs(
            'export default function () { return 7; }',
            'fn.js',
          ),
          'https://example.com/lib/cls.js': transformToCjs(
            'export default class A { tag() { return "A"; } }',
            'cls.js',
          ),
        },
      );
      final r = js.evaluate(r'''
(function () {
  var fn = require("https://example.com/lib/fn.js").default;
  var Cls = require("https://example.com/lib/cls.js").default;
  return JSON.stringify({ fn: fn(), tag: new Cls().tag() });
})()
''');
      expect(r.isError, isFalse, reason: r.stringResult);
      final out = jsonDecode(r.stringResult) as Map<String, dynamic>;
      expect(out['fn'], 7);
      expect(out['tag'], 'A');
    });

    test('同一 ESM 模块二次 require 命中缓存', () {
      final js = newRuntime(
        modules: {
          'https://example.com/lib/once.js': transformToCjs(
            'export const n = (globalThis.__once = (globalThis.__once || 0) + 1);',
            'once.js',
          ),
        },
      );
      final r = js.evaluate(r'''
(function () {
  var a = require("https://example.com/lib/once.js");
  var b = require("https://example.com/lib/once.js");
  return JSON.stringify({ same: a === b, once: globalThis.__once });
})()
''');
      expect(r.isError, isFalse, reason: r.stringResult);
      final out = jsonDecode(r.stringResult) as Map<String, dynamic>;
      expect(out['same'], isTrue);
      expect(out['once'], 1);
    });
  }, skip: skipReason);

  group('旧格式不回归', () {
    test('export default 对象仍然可用', () {
      final js = newRuntime();
      final out = init(js, _objectModule, 'https://example.com/js/object.js');
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect(out['style'], 'hiker');
    });

    test('__jsEvalReturn 仍是最高优先级', () {
      final js = newRuntime();
      final out = init(
        js,
        _evalReturnModule,
        'https://example.com/js/eval_return.js',
      );
      expect(out['ok'], isTrue, reason: '${out['error']}');
      expect(out['style'], 'hiker');
    });

    test('初始化会清空上一个源留下的 __JS_SPIDER__', () {
      final js = newRuntime(modules: _dualLibModules);
      final first = init(js, _dualModule, 'https://example.com/js/a.js');
      expect(first['ok'], isTrue, reason: '${first['error']}');

      final stale = js.evaluate('typeof globalThis.__JS_SPIDER__');
      expect(stale.stringResult, 'object');

      final second = init(js, _objectModule, 'https://example.com/js/b.js');
      expect(second['ok'], isTrue, reason: '${second['error']}');
      // 残留的 legacy 对象带 home/category，若没清理会被误判成 drpy。
      expect(second['style'], 'hiker');
    });
  }, skip: skipReason);
}

/// 取当前运行时已注册的宿主通道表。
///
/// `channelFunctionsRegistered` 是 flutter_js 的内部实现，升级后可能改名或改
/// 懒加载时机；集中一处取，取不到时报出实例 id，而不是空值断言。
Map<String, Function(dynamic)> _channelsOf(QuickJsRuntime2 js) {
  final id = js.getEngineInstanceId();
  final channels = JavascriptRuntime.channelFunctionsRegistered[id];
  if (channels == null) {
    throw StateError('flutter_js 未注册通道表，getEngineInstanceId=$id');
  }
  return channels;
}

/// 模拟 worker 的 `__net` 通道（对齐 js_spider_worker.dart:288-352）：
/// 空 URL 短路只回 `headers`/`content`（无 `status`/`ok`）；`fail` 走 curl 层失败；
/// `bytes` 按 buffer 值区分：1→字节数组、2→base64 文本、其余→文本。
String _netChannel(dynamic payload) {
  final map = payload is Map
      ? Map<String, dynamic>.from(payload)
      : <String, dynamic>{};
  final url = (map['url'] ?? '').toString();
  // 与 worker 的空 URL 短路一致：只有 headers/content，status 保持缺省。
  if (url.isEmpty) return '{"headers":{},"content":""}';
  if (url.contains('fail')) {
    return jsonEncode({
      'headers': <String, String>{},
      'content': '',
      'status': 0,
      'ok': false,
      'url': url,
    });
  }
  // 304：宿主口径 ok=true（2xx+3xx），用于验证 catvod Response 的 200–299 语义。
  if (url.contains('status304')) {
    return jsonEncode({
      'headers': <String, String>{'content-type': 'text/plain'},
      'content': '',
      'status': 304,
      'ok': true,
      'url': url,
    });
  }
  // status=0 且不带 ok：模拟宿主未补 error 的失败响应（Response.ok 必须为 false）。
  if (url.contains('status0')) {
    return '{"headers":{},"content":"","status":0,"error":""}';
  }
  // 二进制素材（对齐 worker 的 _decodeContent）：buffer:1 → 字节数组、
  // buffer:2 → base64 文本、其余 → 文本。
  if (url.contains('bytes')) {
    final buffer = int.tryParse('${map['buffer'] ?? 0}') ?? 0;
    final Object content;
    if (buffer == 1) {
      content = <int>[1, 2, 3];
    } else if (buffer == 2) {
      content = base64.encode(<int>[1, 2, 3]); // 'AQID'
    } else {
      content = '1,2,3';
    }
    return jsonEncode({
      'headers': <String, String>{'content-type': 'application/octet-stream'},
      'content': content,
      'status': 200,
      'ok': true,
      'url': url,
    });
  }
  // 孤立代理项素材：用 JSON 转义写法返回，避免 Dart 侧直接编码非法 UTF-16。
  if (url.contains('solo-high')) {
    return '{"headers":{},"content":"\\ud800","status":200,"ok":true}';
  }
  if (url.contains('solo-low')) {
    return '{"headers":{},"content":"\\udc00","status":200,"ok":true}';
  }
  if (url.contains('solo-pair')) {
    return '{"headers":{},"content":"a\\ud800\\ud800b","status":200,"ok":true}';
  }
  // 多字节回归素材：中文 3 字节、ASCII 1 字节、emoji（代理对）4 字节，共 8 字节。
  if (url.contains('utf8')) {
    return jsonEncode({
      'headers': <String, String>{'content-type': 'text/plain; charset=utf-8'},
      'content': '中A😀',
      'status': 200,
      'ok': true,
      'url': url,
    });
  }
  if (url.contains('empty')) {
    return jsonEncode({
      'headers': <String, String>{'content-type': 'text/plain'},
      'content': '',
      'status': 200,
      'ok': true,
      'url': url,
    });
  }
  return jsonEncode({
    'headers': <String, String>{'content-type': 'application/json'},
    'content': url.contains('json') ? '{"ok":1}' : 'hello',
    'status': 200,
    'ok': true,
    'url': url,
  });
}

/// 模拟 worker 的 `__module` 通道（对齐 js_spider_worker.dart:430-468 的 `_resolveModule`）：
/// 先去 `?query` / `#hash`，绝对 URL 直接用；相对说明符按 baseUrl 目录解析。
/// 未命中返回 `ok: false`，与线上「模块不存在或下载失败」一致。
String _moduleChannel(dynamic payload, Map<String, String> modules) {
  final map = payload is Map
      ? Map<String, dynamic>.from(payload)
      : <String, dynamic>{};
  final spec = (map['spec'] ?? '').toString();
  final baseUrl = (map['baseUrl'] ?? '').toString();
  final clean = spec.split('?').first.split('#').first;
  String resolved;
  if (clean.startsWith('http://') || clean.startsWith('https://')) {
    resolved = clean;
  } else if (clean.startsWith('//')) {
    resolved = 'https:$clean';
  } else {
    resolved = Uri.parse(baseUrl).resolve(clean).toString();
  }
  final source = modules[resolved] ?? modules[clean];
  if (source == null) return jsonEncode({'ok': false});
  return jsonEncode({'ok': true, 'key': resolved, 'source': source});
}

/// flutter_js 在 FLUTTER_TEST 下按名字加载 `quickjs_c_bridge.dll`；
/// `flutter test` 不会构建原生插件，这里先从 pub 缓存绝对路径预加载，
/// 之后按名字打开时 Windows 会复用已加载的同名模块。
String? _preloadQuickJsBridge() {
  if (!Platform.isWindows) return null;
  try {
    DynamicLibrary.open('quickjs_c_bridge.dll');
    return 'quickjs_c_bridge.dll';
  } catch (_) {}
  final config = File('.dart_tool/package_config.json');
  if (!config.existsSync()) return null;
  try {
    final data = jsonDecode(config.readAsStringSync()) as Map<String, dynamic>;
    for (final pkg in (data['packages'] as List).cast<Map<String, dynamic>>()) {
      if (pkg['name'] != 'flutter_js') continue;
      // rootUri 指向包目录本身（无结尾斜杠），必须手动补 `/` 再拼相对路径。
      final root = config.absolute.uri.resolve(pkg['rootUri'] as String);
      final dll = File.fromUri(
        Uri.parse('${root.toString()}/windows/shared/quickjs_c_bridge.dll'),
      );
      if (!dll.existsSync()) return null;
      DynamicLibrary.open(dll.path);
      return dll.path;
    }
  } catch (_) {}
  return null;
}
