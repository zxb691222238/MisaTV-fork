/// 注入 QuickJS 的宿主 API（与 TVBox 安卓沙箱语义对齐的常用子集）。
///
/// 这里只放「与宿主交互」和「海阔规则 DSL」的纯 JS 实现；第三方库
/// （cheerio / crypto-js / cat.js / gbk.js / 模板.js …）由 Dart 侧从
/// `assets/js_lib` 提供源码，JS 里按需 require。
const String spiderJsBootstrap = r'''
(function () {
  var G = globalThis;

  function __callNative(name, payload) {
    try {
      var r = sendMessage(name, JSON.stringify(payload || {}));
      return r == null ? '' : String(r);
    } catch (e) {
      return '';
    }
  }
  function __json(text, def) {
    if (text == null) return def;
    try { return JSON.parse(String(text)); } catch (e) { return def; }
  }
  function __errText(e) {
    try {
      var msg = String((e && e.message) || e);
      var stack = e && e.stack ? String(e.stack) : '';
      if (stack) {
        var lines = stack.split('\n');
        for (var i = 0; i < lines.length && i < 6; i++) {
          var line = lines[i];
          if (line && line !== msg && msg.indexOf(line) < 0) msg += '\n' + line;
        }
      }
      return msg;
    } catch (_) {
      return 'unknown error';
    }
  }

  // ---------------- 网络 ----------------
  function __headersOf(raw) {
    var out = {};
    if (!raw) return out;
    if (typeof raw === 'string') {
      var parsed = __json(raw, null);
      if (parsed && typeof parsed === 'object') raw = parsed; else return out;
    }
    for (var k in raw) {
      if (Object.prototype.hasOwnProperty.call(raw, k) && raw[k] != null) out[k] = String(raw[k]);
    }
    return out;
  }
  function __buildBody(opts) {
    var headers = __headersOf(opts.headers);
    if (opts.body != null) return { headers: headers, body: String(opts.body) };
    if (opts.data == null) return { headers: headers, body: '' };
    var pt = opts.postType || 'json';
    if (pt === 'json') {
      if (!headers['Content-Type']) headers['Content-Type'] = 'application/json';
      return { headers: headers, body: typeof opts.data === 'string' ? opts.data : JSON.stringify(opts.data) };
    }
    if (pt === 'form') {
      if (!headers['Content-Type']) headers['Content-Type'] = 'application/x-www-form-urlencoded';
      var parts = [];
      var data = opts.data;
      if (typeof data === 'string') {
        try { data = JSON.parse(data); } catch (e) {}
      }
      if (data && typeof data === 'object') {
        for (var k in data) {
          if (Object.prototype.hasOwnProperty.call(data, k)) {
            parts.push(encodeURIComponent(k) + '=' + encodeURIComponent(String(data[k])));
          }
        }
      } else {
        parts.push(String(data));
      }
      return { headers: headers, body: parts.join('&') };
    }
    if (pt === 'form-data') {
      var boundary = '----KniephosBoundary' + Math.floor(Math.random() * 1e9);
      var lines = [];
      var fd = opts.data;
      if (fd && typeof fd === 'object') {
        for (var fk in fd) {
          if (!Object.prototype.hasOwnProperty.call(fd, fk)) continue;
          lines.push('--' + boundary + '\r\nContent-Disposition: form-data; name="' + fk + '"\r\n\r\n' + String(fd[fk]) + '\r\n');
        }
      }
      lines.push('--' + boundary + '--\r\n');
      headers['Content-Type'] = headers['Content-Type'] || ('multipart/form-data; boundary=' + boundary);
      return { headers: headers, body: lines.join('') };
    }
    return { headers: headers, body: String(opts.data) };
  }
  function __request(url, options) {
    var opts = options || {};
    var built = __buildBody(opts);
    var res = __json(__callNative('__net', {
      url: String(url == null ? '' : url),
      method: String(opts.method || 'get').toLowerCase(),
      headers: built.headers,
      body: built.body,
      timeout: opts.timeout ? Math.round(Number(opts.timeout) * 1000) : 10000,
      charset: opts.charset ? String(opts.charset) : '',
      buffer: Number(opts.buffer == null ? 0 : opts.buffer),
      redirect: opts.redirect === 0 ? 0 : 1
    }), null);
    if (!res || typeof res !== 'object') {
      return {
        headers: {},
        content: '',
        status: 0,
        ok: false,
        url: String(url == null ? '' : url),
        error: '请求失败：宿主无响应 ' + String(url == null ? '' : url)
      };
    }
    if (res.headers == null) res.headers = {};
    if (res.content == null) res.content = '';
    return res;
  }
  function req(url, options) { return __request(url, options); }
  // curl 层失败（DNS / 连接 / 超时 / TLS）没有 HTTP 状态码。只有 catvod 路径
  // （net.req / net.fetch）需要显式 error 字段；用 Object.defineProperty 非枚举挂载，
  // 既不进 JSON.stringify(res)，也不会被 for...in 枚举成伪 header。全局 req / http
  // 不补写，避免旧 drpy 源的 res 多出字段（回归面不可控）。
  function __markCatVodFailure(res, url) {
    if (!res || typeof res !== 'object') return res;
    if (Number(res.status || 0) === 0 && res.error == null) {
      try {
        Object.defineProperty(res, 'error', {
          enumerable: false, configurable: true, writable: true,
          value: '请求失败：' + String(url == null ? '' : url)
        });
        Object.defineProperty(res, 'ok', {
          enumerable: false, configurable: true, writable: true,
          value: false
        });
      } catch (e) {}
    }
    return res;
  }
  function __catReq(url, opts) { return __markCatVodFailure(req(url, opts), url); }
  function _http(url, options) {
    if (options && options.async === false) return __request(url, options);
    var p = Promise.resolve(__request(url, options));
    if (options && typeof options.complete === 'function') {
      return p.then(function (r) {
        try { options.complete(r); } catch (e) {}
        return undefined;
      });
    }
    return p;
  }
  function http(url, options) {
    if (options && options.async === false) return _http(url, options);
    return _http(url, options).catch(function () {
      return { ok: false, status: 500, url: url };
    });
  }

  // ---------------- 存储 / 加解密 ----------------
  var local = {
    get: function (key, def) {
      var v = __callNative('__local', { op: 'get', key: String(key == null ? '' : key) });
      if (v === '') return def === undefined ? '' : def;
      return v;
    },
    set: function (key, value) {
      __callNative('__local', {
        op: 'set',
        key: String(key == null ? '' : key),
        value: typeof value === 'string' ? value : JSON.stringify(value)
      });
      return true;
    },
    del: function (key) {
      __callNative('__local', { op: 'del', key: String(key == null ? '' : key) });
      return true;
    }
  };
  function md5(s) { return __callNative('__md5', { s: String(s == null ? '' : s) }); }
  function sha1(s) { return __callNative('__sha1', { s: String(s == null ? '' : s) }); }
  function sha256(s) { return __callNative('__sha256', { s: String(s == null ? '' : s) }); }
  function base64Encode(s) { return __callNative('__b64e', { s: String(s == null ? '' : s) }); }
  function base64Decode(s) { return __callNative('__b64d', { s: String(s == null ? '' : s) }); }
  if (typeof G.btoa !== 'function') G.btoa = base64Encode;
  if (typeof G.atob !== 'function') G.atob = base64Decode;
  G.req = req;
  G.http = http;
  G._http = _http;
  G.local = local;
  G.md5 = md5;
  G.sha1 = sha1;
  G.sha256 = sha256;
  G.base64Encode = base64Encode;
  G.base64Decode = base64Decode;

  function joinUrl(parent, child) {
    parent = String(parent == null ? '' : parent);
    child = String(child == null ? '' : child);
    if (!parent) return child;
    if (!child) return parent;
    try { return new URL(child, parent).toString(); } catch (e) {}
    if (/^https?:\/\//i.test(child)) return child;
    if (child.charAt(0) === '/') {
      var m = /^(https?:\/\/[^\/]+)/i.exec(parent);
      return m ? m[1] + child : child;
    }
    if (parent.charAt(parent.length - 1) === '/') return parent + child.replace(/^\.\//, '');
    return parent.replace(/\/[^\/]*$/, '') + '/' + child.replace(/^\.\//, '');
  }

  // ---------------- console / timers ----------------
  function __stringifyArg(v) {
    if (typeof v === 'string') return v;
    try { return JSON.stringify(v); } catch (e) { return String(v); }
  }
  var __consoleFn = function () {
    var parts = [];
    for (var i = 0; i < arguments.length; i++) parts.push(__stringifyArg(arguments[i]));
    if (typeof print === 'function') {
      try { print(parts.join(' ')); return; } catch (e) {}
    }
  };
  G.console = { log: __consoleFn, info: __consoleFn, warn: __consoleFn, error: __consoleFn, debug: __consoleFn };
  if (typeof G.setInterval !== 'function') {
    G.setInterval = function (fn, ms) {
      var token = { alive: true };
      function tick() {
        if (!token.alive) return;
        try { fn(); } catch (e) {}
        if (typeof G.setTimeout === 'function') G.setTimeout(tick, ms || 0);
      }
      if (typeof G.setTimeout === 'function') G.setTimeout(tick, ms || 0);
      return token;
    };
    G.clearInterval = function (token) { if (token) token.alive = false; };
  }
  if (typeof G.clearTimeout !== 'function') G.clearTimeout = function () {};

  // ---------------- 模块系统 ----------------
  var __MODULES = {};
  var __LOADING = {};
  var __MAIN_URL = '';

  // catvod 虚拟模块：CatVod 5.9.x 宿主注入，提供可 `extends` 的 Spider 基类与网络通道。
  // 新版 drpy2 脚本（qist lib/dual.js）首行就是 `import {Spider, net} from "catvod"`；
  // 缺了它 Spider 为 undefined，`class App extends Spider` 直接抛
  // 「parent class must be constructor」，整批源加载失败。
  var __CATVOD = null;
  // 运行级标记：本 QuickJS 引擎是否 import 过 catvod 虚拟模块。引擎按站点 key 创建
  // （js_spider_worker.dart:129 `_runtimes[key]`），一源一引擎，标记即「该源用过 catvod」。
  // 不在 __initSpider 里重置——模块体只在首次 init 执行，重置会让第二次 init 丢失形状。
  var __CATVOD_USED = false;
  function CatVodSpider() {}
  // CatVod 的 fetch 是 Web 语义（Response）：源里常见 `fetch(url).then(r => r.text())`，
  // 只回 {content,headers,status} 会在取 text()/json() 时 TypeError。这里按 Web Response
  // 的常用面（text / json / arrayBuffer / blob / clone）做最小实现；
  // QuickJS 没有 ReadableStream，`body` 只能是 null。
  function __utf8Bytes(str) {
    var out = [];
    for (var i = 0; i < str.length; i++) {
      var c = str.charCodeAt(i);
      if (c < 0x80) {
        out.push(c);
      } else if (c < 0x800) {
        out.push(0xc0 | (c >> 6), 0x80 | (c & 0x3f));
      } else if (c >= 0xd800 && c <= 0xdbff) {
        // 高位代理项：只有后继落在低位代理区才算成对。孤立高位代理项（末尾或后跟
        // 另一个高位）按 TextEncoder 语义输出 U+FFFD（EF BF BD），且不吞掉后继码元。
        var d = i + 1 < str.length ? str.charCodeAt(i + 1) : -1;
        if (d >= 0xdc00 && d <= 0xdfff) {
          i++;
          var cp = 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00);
          out.push(
            0xf0 | (cp >> 18),
            0x80 | ((cp >> 12) & 0x3f),
            0x80 | ((cp >> 6) & 0x3f),
            0x80 | (cp & 0x3f)
          );
        } else {
          out.push(0xef, 0xbf, 0xbd);
        }
      } else if (c >= 0xdc00 && c <= 0xdfff) {
        // 孤立低位代理项：同样输出 U+FFFD。
        out.push(0xef, 0xbf, 0xbd);
      } else {
        out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 0x3f), 0x80 | (c & 0x3f));
      }
    }
    return out;
  }
  function __bytesToArrayBuffer(bytes) {
    var buf = new ArrayBuffer(bytes.length);
    var view = new Uint8Array(buf);
    for (var i = 0; i < bytes.length; i++) view[i] = bytes[i];
    return buf;
  }
  // base64 → 原始字节（buffer:2 时宿主原生输出 base64，作为无损字节来源）。base64Decode
  // 走宿主 __b64d，返回「每字符一字节」的字符串，逐字符取低 8 位即原始字节。
  function __b64ToBytes(b64) {
    var out = [];
    try {
      var decoded = base64Decode(String(b64 == null ? '' : b64));
      for (var i = 0; i < decoded.length; i++) out.push(decoded.charCodeAt(i) & 0xff);
    } catch (e) {}
    return out;
  }
  // Web Headers 的常用面（get / has / forEach）。用非枚举属性挂到原对象上，
  // 保留 headers['content-type'] 直读，也不会让上面的 for...in 把方法当成 header。
  function __extendHeaders(h) {
    if (!h || typeof h !== 'object' || typeof h.get === 'function') return h;
    var lower = function (name) { return String(name == null ? '' : name).toLowerCase(); };
    Object.defineProperty(h, 'get', {
      enumerable: false, configurable: true, writable: true,
      value: function (name) {
        var key = lower(name);
        for (var k in this) {
          if (Object.prototype.hasOwnProperty.call(this, k) && String(k).toLowerCase() === key) {
            return String(this[k]);
          }
        }
        return null;
      }
    });
    Object.defineProperty(h, 'has', {
      enumerable: false, configurable: true, writable: true,
      value: function (name) { return this.get(name) !== null; }
    });
    Object.defineProperty(h, 'forEach', {
      enumerable: false, configurable: true, writable: true,
      value: function (cb, thisArg) {
        for (var k in this) {
          if (Object.prototype.hasOwnProperty.call(this, k)) cb.call(thisArg, this[k], k, this);
        }
      }
    });
    return h;
  }
  function __catvodResponse(res, buffer, sharedBytes) {
    var r = (res && typeof res === 'object') ? res : {};
    var bufMode = Number(buffer == null ? 0 : buffer);
    // 二进制模式：宿主 buffer:1 回字节数组（js_spider_worker.dart:342）、buffer:2 回 base64
    // 文本（:343）。两者都不该被当文本 String 化（否则得到 "1,2,3" / base64 伪文本），
    // 统一按二进制处理，字节走 arrayBuffer()/blob()。
    var rawBytes = Array.isArray(r.content) ? r.content : null;
    var content = r.content == null ? '' : String(r.content);
    var binary = bufMode === 2 || rawBytes != null;
    if (rawBytes != null) content = ''; // buffer:1：字节经 arrayBuffer() 取，content 置空
    var status = Number(r.status || 0);
    var headers = r.headers || {};
    __extendHeaders(headers);
    var type = '';
    for (var k in headers) {
      if (String(k).toLowerCase() === 'content-type') { type = String(headers[k]); break; }
    }
    // 字节只在首次 arrayBuffer()/blob() 时算一次；clone() 共享同一份缓存，
    // 避免大 JSON 在每次 fetch / 每个方法 / clone 时重复全量编码。
    var __bytesCache = null;
    function __bytes() {
      if (sharedBytes) return sharedBytes();
      if (__bytesCache == null) {
        if (rawBytes != null) __bytesCache = rawBytes;
        else if (bufMode === 2) __bytesCache = __b64ToBytes(content);
        else __bytesCache = __utf8Bytes(content);
      }
      return __bytesCache;
    }
    // 二进制响应上的文本方法必须显式拒绝：文案含 arrayBuffer，便于脚本作者定位。
    function __rejectBinary() {
      return Promise.reject(new Error('catvod net.fetch 的响应是二进制（buffer），请用 arrayBuffer()/blob()'));
    }
    return {
      // catvod Response 按 Web fetch 语义：只有 200–299 才算 ok。
      // 宿主 __net 的 ok 字段是 2xx+3xx 口径（js_spider_worker.dart:331），两者不共用；
      // 这里只额外尊重宿主显式给的 ok:false（curl 层失败时 status 可能缺失）。
      ok: (r.ok !== false) && status >= 200 && status < 300,
      status: status,
      url: r.url == null ? '' : String(r.url),
      headers: headers,
      body: null,
      content: content,
      text: function () { return binary ? __rejectBinary() : Promise.resolve(content); },
      json: function () {
        if (binary) return __rejectBinary();
        return new Promise(function (resolve, reject) {
          try { resolve(JSON.parse(content)); } catch (e) { reject(e); }
        });
      },
      arrayBuffer: function () { return Promise.resolve(__bytesToArrayBuffer(__bytes())); },
      blob: function () {
        return Promise.resolve({
          size: __bytes().length,
          type: type,
          text: function () { return binary ? __rejectBinary() : Promise.resolve(content); },
          arrayBuffer: function () { return Promise.resolve(__bytesToArrayBuffer(__bytes())); }
        });
      },
      clone: function () {
        // headers 复用同一引用：__extendHeaders 对已有 get 的对象短路，重复包装无副作用；
        // buffer 与字节缓存一并透传，clone 出的响应与本体口径一致。
        return __catvodResponse(Object.assign({}, r, { headers: headers }), buffer, __bytes);
      }
    };
  }
  function __catvodModule() {
    __CATVOD_USED = true;
    if (__CATVOD) return __CATVOD;
    var net = {
      // catvod 源普遍 `await net.req(...)`。旧实现返回裸对象，await 同步通过，但一旦
      // 脚本写 `.then()` / `Promise.all([net.req(...)])` 就会崩。这里在微任务里包一层，
      // 调用即拿到可 await 的 Promise，res 引用不变（同步取值路径不受影响）。
      req: function (url, opts) {
        return Promise.resolve().then(function () { return __catReq(url, opts); });
      },
      fetch: function (url, opts) {
        // buffer:1 → 字节数组、buffer:2 → base64 文本，均由 __catvodResponse 按二进制
        // 处理（text()/json() 会显式拒绝，字节走 arrayBuffer()/blob()）。
        var buffer = opts && opts.buffer != null ? Number(opts.buffer) : 0;
        return Promise.resolve().then(function () {
          var res = __catReq(url, opts);
          if (res && res.error) throw new Error(String(res.error));
          return __catvodResponse(res, buffer);
        });
      }
    };
    __CATVOD = { Spider: CatVodSpider, net: net, req: req, http: http };
    return __CATVOD;
  }
  // 裸说明符 `catvod` / `catvod.js` 是宿主虚拟模块（Node 语义下这是模块名，不是文件路径），
  // 命中即返回，不走宿主 __module 通道，避免多一次网络解析与抓取。
  // 带路径的文件型说明符（`./catvod.js`、`.../lib/catvod.js?v=1`）可能是源自己的同名
  // helper，先按真实文件加载，取不到源码再由 __looksCatVodFile 回退虚拟模块。
  function __cleanSpec(spec) {
    return String(spec == null ? '' : spec).split('?')[0].split('#')[0];
  }
  function __isCatVodSpec(spec) {
    var s = __cleanSpec(spec);
    return s === 'catvod' || s === 'catvod.js';
  }
  function __looksCatVodFile(spec) {
    return /(^|\/)catvod\.js$/i.test(__cleanSpec(spec).replace(/\\/g, '/'));
  }
  function __isCatVodInstance(o) {
    try { return o instanceof CatVodSpider; } catch (e) { return false; }
  }
  function __moduleWarn(spec, baseUrl, reason) {
    try {
      var text = '[module] 加载失败 spec=' + spec + ' base=' + String(baseUrl || '') +
        ' reason=' + __errText(reason);
      if (typeof console !== 'undefined' && console.warn) console.warn(text);
      // 同时收集到全局，供 __kniephosInitSpider 的返回体回传给宿主日志（去重、上限 20 条）。
      var list = G.__kniephosWarnings;
      if (!Array.isArray(list)) { list = []; G.__kniephosWarnings = list; }
      if (list.length < 20) {
        var dup = false;
        for (var i = 0; i < list.length; i++) { if (list[i] === text) { dup = true; break; } }
        if (!dup) list.push(text);
      } else if (list[list.length - 1] !== '…(已截断)') {
        list.push('…(已截断)');
      }
    } catch (e) {}
  }

  function __evalModule(code, key) {
    if (Object.prototype.hasOwnProperty.call(__MODULES, key)) return __MODULES[key];
    var module = { exports: {} };
    var fn;
    try {
      fn = new Function('module', 'exports', 'require', '__filename', code + '\n//# sourceURL=' + key);
    } catch (e) {
      __MODULES[key] = {};
      throw e;
    }
    fn(module, module.exports, function (spec) { return __requireFrom(spec, key); }, key);
    __MODULES[key] = module.exports;
    return module.exports;
  }
  function __requireFrom(spec, baseUrl) {
    spec = String(spec == null ? '' : spec);
    if (!spec) return {};
    if (__isCatVodSpec(spec)) return __catvodModule();
    if (spec.indexOf('net.js') >= 0) return { req: req, http: http };
    // 路径型 catvod.js 取不到源码时会回退虚拟模块。回退结果必须缓存，否则多个模块
    // 各自 require 同名 catvod.js 时会重复做相对路径解析 + 最长 20s 的同步抓取。
    // key 用 baseUrl 所在目录而非完整 base 文件，同目录的两个模块才能共享回退结果。
    var catKey = null;
    if (__looksCatVodFile(spec)) {
      var catBase = String(baseUrl || '');
      var cut = catBase.lastIndexOf('/');
      if (cut >= 0) catBase = catBase.substring(0, cut + 1);
      catKey = '@catvod:' + catBase + ':' + __cleanSpec(spec);
    }
    if (catKey && Object.prototype.hasOwnProperty.call(__MODULES, catKey)) {
      return __MODULES[catKey];
    }
    var r = __json(__callNative('__module', { spec: spec, baseUrl: String(baseUrl || '') }), null);
    if (!r || !r.ok) {
      if (catKey) {
        __moduleWarn(spec, baseUrl, '同名 catvod.js 未取到源码，回退虚拟模块');
        __MODULES[catKey] = __catvodModule();
        return __MODULES[catKey];
      }
      __moduleWarn(spec, baseUrl, '模块不存在或下载失败');
      return {};
    }
    var key = r.key || spec;
    if (Object.prototype.hasOwnProperty.call(__MODULES, key)) return __MODULES[key];
    if (__LOADING[key]) return {};
    __LOADING[key] = true;
    try {
      return __evalModule(r.source, key);
    } catch (e) {
      __MODULES[key] = {};
      __moduleWarn(spec, baseUrl, e);
      return {};
    } finally {
      delete __LOADING[key];
    }
  }
  function require(spec) { return __requireFrom(spec, __MAIN_URL); }
  G.require = require;
  G.$ = { require: require };

  // ---------------- cheerio / CryptoJS 懒加载 ----------------
  var __cheerioCache = null;
  function __cheerio() {
    if (__cheerioCache) return __cheerioCache;
    var m = __requireFrom('cheerio.min.js', __MAIN_URL);
    var ns = (m && m.default) || m || {};
    if (m && m.default) {
      for (var k in m) {
        if (k !== 'default' && ns[k] === undefined) {
          try { ns[k] = m[k]; } catch (e) {}
        }
      }
    }
    __cheerioCache = ns;
    return ns;
  }
  var __cryptoCache = null;
  function __crypto() {
    if (__cryptoCache) return __cryptoCache;
    var m = __requireFrom('crypto-js.js', __MAIN_URL);
    __cryptoCache = (m && (m.CryptoJS || m.default)) || m || {};
    return __cryptoCache;
  }
  try {
    Object.defineProperty(G, 'cheerio', { configurable: true, get: function () { return __cheerio(); } });
    Object.defineProperty(G, 'CryptoJS', { configurable: true, get: function () { return __crypto(); } });
  } catch (e) {
    G.cheerio = null;
    G.CryptoJS = null;
  }

  // ---------------- 海阔规则 DSL（cheerio 实现，1:1 对齐 HtmlParser.java） ----------------
  var NOADD_INDEX = /:eq|:lt|:gt|:first|:last|^body$|^#/;
  var URLJOIN_ATTR = /(url|src|href|-original|-src|-play|-url|style)$/i;
  var SPECIAL_URL = /^(ftp|magnet|thunder|ws):/i;

  function __parseInfo(nparse) {
    var info = { rule: nparse, index: 0, excludes: [], first: false, last: false, lt: null, gt: null };
    if (nparse.indexOf(':eq') >= 0) {
      info.rule = nparse.split(':')[0];
      var pos = nparse.split(':')[1] || '';
      if (info.rule.indexOf('--') >= 0) {
        var rules = info.rule.split('--');
        info.excludes = rules.slice(1);
        info.rule = rules[0];
      } else if (pos.indexOf('--') >= 0) {
        var rules2 = pos.split('--');
        info.excludes = rules2.slice(1);
        pos = rules2[0];
      }
      var m = /eq\(\s*(-?\d+)\s*\)/.exec(pos);
      info.index = m ? parseInt(m[1], 10) : 0;
    } else {
      if (nparse.indexOf('--') >= 0) {
        var rules3 = info.rule.split('--');
        info.excludes = rules3.slice(1);
        info.rule = rules3[0];
      }
      if (/:first(?![\w-])/.test(info.rule)) info.first = true;
      if (/:last(?![\w-])/.test(info.rule)) info.last = true;
      var lt = /:lt\((\d+)\)/.exec(info.rule);
      if (lt) info.lt = parseInt(lt[1], 10);
      var gt = /:gt\((\d+)\)/.exec(info.rule);
      if (gt) info.gt = parseInt(gt[1], 10);
      info.rule = info.rule.replace(/:(?:first|last)(?![\w-])/g, '').replace(/:lt\(\d+\)/g, '').replace(/:gt\(\d+\)/g, '');
    }
    return info;
  }
  function __hikerToJq(parse, first) {
    if (parse.indexOf('&&') >= 0) {
      var parses = parse.split('&&');
      var out = [];
      for (var i = 0; i < parses.length; i++) {
        var pss = parses[i].split(' ');
        var ps = pss[pss.length - 1];
        if (!NOADD_INDEX.test(ps)) {
          if (!first && i >= parses.length - 1) out.push(parses[i]);
          else out.push(parses[i] + ':eq(0)');
        } else {
          out.push(parses[i]);
        }
      }
      return out.join(' ');
    }
    var pss2 = parse.split(' ');
    var ps2 = pss2[pss2.length - 1];
    if (!NOADD_INDEX.test(ps2) && first) return parse + ':eq(0)';
    return parse;
  }
  function __selectOne(ch, $, nparse, prev) {
    var info = __parseInfo(nparse);
    var rule = info.rule.trim();
    var ret;
    if (!prev || prev.length === 0) ret = rule ? $(rule) : $([]);
    else ret = rule ? prev.find(rule) : $([]);
    if (nparse.indexOf(':eq') >= 0) {
      var size = ret.length;
      ret = ret.eq(info.index < 0 ? size + info.index : info.index);
    }
    if (info.first) ret = ret.eq(0);
    else if (info.last) ret = ret.eq(-1);
    if (info.lt !== null) ret = ret.slice(0, info.lt);
    if (info.gt !== null) ret = ret.slice(info.gt + 1);
    if (info.excludes.length > 0 && ret.length > 0) {
      var clone = ret.clone();
      for (var i = 0; i < info.excludes.length; i++) {
        if (info.excludes[i]) clone.find(info.excludes[i]).remove();
      }
      ret = clone;
    }
    return ret;
  }
  function __selectChain(ch, $, rule, first) {
    var jq = __hikerToJq(rule, first);
    var ret = null;
    var segs = jq.split(' ');
    for (var i = 0; i < segs.length; i++) {
      if (!segs[i]) continue;
      ret = __selectOne(ch, $, segs[i], ret);
      if (!ret || ret.length === 0) return null;
    }
    return ret;
  }
  function __parseDomForUrl(ch, html, rule, addUrl) {
    if (!html || !rule) return '';
    var $ = ch.load(html);
    if (rule === 'body&&Text' || rule === 'Text') return $('body').text();
    if (rule === 'body&&Html' || rule === 'Html') return $.html();
    var option = '';
    if (rule.indexOf('&&') >= 0) {
      var rs = rule.split('&&');
      option = rs[rs.length - 1];
      rule = rs.slice(0, -1).join('&&');
    }
    var ret = __selectChain(ch, $, rule, true);
    if (!ret || ret.length === 0) return '';
    var result = '';
    if (option) {
      if (option === 'Text') result = ret.text();
      else if (option === 'Html') result = ret.html() || '';
      else {
        result = ret.attr(option) || '';
        if (option.toLowerCase().indexOf('style') >= 0 && result.indexOf('url(') >= 0) {
          var m = /url\((.*?)\)/.exec(result);
          if (m) result = m[1];
          if (result) result = result.replace(/^['"](.*)['"]$/, '$1');
        }
        if (result && addUrl) {
          if (URLJOIN_ATTR.test(option) && !SPECIAL_URL.test(result)) {
            if (result.indexOf('http') >= 0) result = result.substring(result.indexOf('http'));
            else result = joinUrl(addUrl, result);
          }
        }
      }
    } else {
      result = ret.length > 0 ? $.html(ret[0]) : '';
    }
    return result;
  }
  function __parseDomForArray(ch, html, rule) {
    if (!html || !rule) return [];
    var $ = ch.load(html);
    var ret = __selectChain(ch, $, rule, false);
    if (!ret || ret.length === 0) return [];
    var arr = ret.toArray();
    var out = [];
    for (var i = 0; i < arr.length; i++) out.push($.html(arr[i]));
    return out;
  }
  function __parseDomForList(ch, html, p1, listText, listUrl, addUrl) {
    if (!html || !p1) return [];
    var $ = ch.load(html);
    var ret = __selectChain(ch, $, p1, false);
    if (!ret || ret.length === 0) return [];
    var arr = ret.toArray();
    var out = [];
    for (var i = 0; i < arr.length; i++) {
      var it = $.html(arr[i]);
      out.push(__parseDomForUrl(ch, it, listText, '').trim() + '$' + __parseDomForUrl(ch, it, listUrl, addUrl));
    }
    return out;
  }
  function pdfh(html, rule) { return __parseDomForUrl(__cheerio(), html, rule, ''); }
  function pd(html, rule, addUrl) { return __parseDomForUrl(__cheerio(), html, rule, addUrl || ''); }
  function pdfa(html, rule) { return __parseDomForArray(__cheerio(), html, rule); }
  function pdfla(html, p1, listText, listUrl, addUrl) {
    return __parseDomForList(__cheerio(), html, p1, listText, listUrl, addUrl || '');
  }
  G.pdfh = pdfh;
  G.pd = pd;
  G.pdfa = pdfa;
  G.pdfla = pdfla;
  G.joinUrl = joinUrl;

  // ---------------- 蜘蛛装载 / 调用 ----------------
  var __SPIDER = null;
  var __STYLE = 'unknown';
  var __METHODS = {
    home: ['homeContent', 'home'],
    homeVod: ['homeVideoContent', 'homeVod', 'homeVid'],
    category: ['categoryContent', 'category'],
    detail: ['detailContent', 'detail'],
    search: ['searchContent', 'search'],
    play: ['playerContent', 'play'],
    live: ['liveContent', 'live']
  };

  function __looksLikeSpider(o) {
    if (o == null || (typeof o !== 'object' && typeof o !== 'function')) return false;
    for (var a in __METHODS) {
      var names = __METHODS[a];
      for (var i = 0; i < names.length; i++) {
        try { if (typeof o[names[i]] === 'function') return true; } catch (e) {}
      }
    }
    return false;
  }
  function __hasModuleSyntax(src) {
    return /(^|[\n;])\s*(import|export)\b/.test(src);
  }
  // 记录装载期被吞掉的异常根因，供最终「未导出蜘蛛对象」的错误文本附加。
  function __notePickError(e) {
    try { G.__kniephosPickError = __errText(e); } catch (_) {}
  }
  function __pickSpider(exp) {
    var spider = null;
    var isCat = false;
    try {
      if (exp && typeof exp.__jsEvalReturn === 'function') {
        spider = exp.__jsEvalReturn();
        isCat = true;
      }
    } catch (e) { __notePickError(e); }
    // 新版 dual.js 在兼容分支把旧方法名对象写到 __JS_SPIDER__，优先采用。
    if (!spider && __looksLikeSpider(G.__JS_SPIDER__)) spider = G.__JS_SPIDER__;
    if (!spider && exp && exp.default != null) {
      var d = exp.default;
      if (typeof d === 'function') {
        // 带 prototype 的函数既可能是 class，也可能是普通工厂函数。对工厂函数来说
        // `new d()` 会先执行一遍函数体，若结果不是蜘蛛对象再调用 d() 就会执行第二次
        // （init 发请求、建 timer、写全局等副作用被叠加）。因此这里保证函数体最多执行
        // 一次：可 new 的只走 new（工厂返回对象时 new 会直接采用返回值），箭头函数 /
        // 方法简写等不可 new 的才直接调用。
        // 另：箭头函数 / 方法简写 / async 函数没有 prototype，走下面的直接调用分支；
        // generator（含 async generator）有 prototype 却不可 new，会进 ctorLike 分支
        // 被 catch 吞掉且不回退，因此不支持作为默认导出。
        var ctorLike = false;
        try { ctorLike = d.prototype != null && typeof d.prototype === 'object'; } catch (e) {}
        if (ctorLike) {
          try {
            var inst = new d();
            if (__looksLikeSpider(inst)) {
              spider = inst;
              // catvod 类源的 init 收 {stype, skey, ext}（与 hiker / cat.js 同构）
              if (__isCatVodInstance(inst)) isCat = true;
            }
          } catch (e) { __notePickError(e); }
        } else {
          try {
            var v = d();
            if (__looksLikeSpider(v)) spider = v;
          } catch (e) { __notePickError(e); }
        }
      } else if (__looksLikeSpider(d)) {
        spider = d;
      }
    }
    if (!__looksLikeSpider(spider) && __looksLikeSpider(exp)) spider = exp;
    if (!__looksLikeSpider(spider)) {
      if (G.spider && __looksLikeSpider(G.spider)) spider = G.spider;
      else if (G.rule && __looksLikeSpider(G.rule)) spider = G.rule;
    }
    return { spider: spider, isCat: isCat };
  }
  // catvod 类源的 init 入参：新写法读 `ext.ext` / `ext.stype` / `ext.skey`，而同一批
  // 源里仍有旧写法直接 `JSON.parse(ext)` / `String(ext)`。宿主传入的 extText 是
  // 二次编码后的 JSON 文本，parsed 是解码一次得到的原文。对象上挂非枚举的
  // toString / valueOf 返回解码后的原文，于是 JSON.parse 的非字符串入参会经 ToString
  // 走到原文，两种写法同时成立；非枚举保证 JSON.stringify 只看到三个字段。
  function __catvodInitArg(extText, parsed) {
    var raw = parsed == null ? extText : parsed;
    var text = typeof raw === 'string' ? raw : __stringifyArg(raw);
    var arg = { stype: 3, skey: '', ext: raw };
    try {
      Object.defineProperty(arg, 'toString', {
        enumerable: false, configurable: true, writable: true,
        value: function () { return text; }
      });
      Object.defineProperty(arg, 'valueOf', {
        enumerable: false, configurable: true, writable: true,
        value: function () { return text; }
      });
    } catch (e) {}
    return arg;
  }
  function __initSpider(source, apiUrl, ext, isModule) {
    __MAIN_URL = String(apiUrl || '');
    __SPIDER = null;
    __STYLE = 'unknown';
    // 同一个 QuickJS 运行时会被多个站点复用，清掉上一个源写下的全局蜘蛛。
    try { G.__JS_SPIDER__ = undefined; } catch (e) {}
    try { G.__kniephosPickError = undefined; } catch (e) {}
    // 每次装载重置告警与 init 错误快照，避免上一源的信息串进本次返回体。
    try { G.__kniephosWarnings = []; } catch (e) {}
    try { G.__kniephosInitError = undefined; } catch (e) {}
    var exp;
    if (isModule) {
      var key = __MAIN_URL || 'spider.js';
      exp = __evalModule(source, key);
    } else {
      try { (0, eval)(source); } catch (e) { throw e; }
      exp = G;
    }
    var picked = __pickSpider(exp);
    if (!__looksLikeSpider(picked.spider) && isModule) {
      var mod = __MODULES[__MAIN_URL || 'spider.js'];
      if (mod && __looksLikeSpider(mod)) picked.spider = mod;
    }
    if (!__looksLikeSpider(picked.spider)) {
      var pickErr = '';
      try { pickErr = G.__kniephosPickError ? '\n' + G.__kniephosPickError : ''; } catch (e) {}
      throw new Error('脚本未导出可识别的蜘蛛对象（__jsEvalReturn / default / 方法集）' + pickErr);
    }
    __SPIDER = picked.spider;
    var has = function (m) { return typeof __SPIDER[m] === 'function'; };
    if (has('homeContent') || has('categoryContent') || has('detailContent')) __STYLE = 'hiker';
    else if (has('home') || has('category') || has('detail')) __STYLE = 'drpy';
    if (typeof __SPIDER.init === 'function') {
      var arg = ext == null ? '' : ext;
      var parsedExt = null;
      if (typeof arg === 'string') parsedExt = __json(arg, null);
      // 用 catvod 形状的 init 入参：本引擎用过 catvod 虚拟模块（dual.js / cat.js），
      // 或被 __isCatVodInstance 识别（new Spider() 子类）。单靠 picked.isCat 会漏掉
      // 「模块级 import catvod 后导出普通对象、init 里内联 new Spider()」的 dual.js。
      var initArg = (__CATVOD_USED || picked.isCat)
        ? __catvodInitArg(arg, parsedExt)
        : (parsedExt == null ? arg : parsedExt);
      try { __SPIDER.init(initArg); } catch (e) {
        // init 内的失败不能静默：告警进日志，错误文本留到全局供诊断。
        __moduleWarn('init', __MAIN_URL, e);
        G.__kniephosInitError = __errText(e);
      }
    }
    return __STYLE;
  }
  function __stringifyResult(v) {
    if (v == null) return '';
    if (typeof v === 'string') return v;
    try { return JSON.stringify(v); } catch (e) { return String(v); }
  }
  // 运行期失败的统一出口：若 init 曾抛错，把根因前置到错误文本里（§14.5）。
  // 只在真失败时拼接，正常返回不受影响。
  function __failText(e) {
    var msg = __errText(e);
    try {
      if (G.__kniephosInitError != null && String(G.__kniephosInitError) !== '') {
        msg = 'init 阶段错误: ' + String(G.__kniephosInitError) + '\n' + msg;
      }
    } catch (_) {}
    return msg;
  }
  function __callSpider(action, args) {
    var names = __METHODS[action] || [action];
    var fn = null;
    for (var i = 0; i < names.length; i++) {
      if (typeof __SPIDER[names[i]] === 'function') { fn = __SPIDER[names[i]]; break; }
    }
    if (!fn) return Promise.resolve('');
    return new Promise(function (resolve) {
      try {
        var r = fn.apply(__SPIDER, args || []);
        if (r && typeof r.then === 'function') {
          r.then(function (v) { resolve(__stringifyResult(v)); },
                 function (e) { resolve(JSON.stringify({ __error: __failText(e) })); });
        } else {
          resolve(__stringifyResult(r));
        }
      } catch (e) {
        resolve(JSON.stringify({ __error: __failText(e) }));
      }
    });
  }
  function __invoke(action, argsJson) {
    if (!__SPIDER) return Promise.resolve(JSON.stringify({ __error: '蜘蛛未初始化' }));
    var args = __json(argsJson, []);
    if (!Array.isArray(args)) args = [args];
    return __callSpider(action, args);
  }
  function __warningsOf() {
    try { return Array.isArray(G.__kniephosWarnings) ? G.__kniephosWarnings.slice() : []; }
    catch (e) { return []; }
  }
  function __initErrorOf() {
    try { return G.__kniephosInitError == null ? null : String(G.__kniephosInitError); }
    catch (e) { return null; }
  }
  G.__kniephosInitSpider = function (source, apiUrl, extJson, isModule) {
    try {
      var style = __initSpider(
        String(source == null ? '' : source),
        String(apiUrl || ''),
        extJson,
        isModule === true
      );
      // 成功也回传 warnings / initError：装载期吞掉的模块异常、init 抛错的根因，
      // 都要能在宿主侧落日志，否则只表现为「方法缺失 / 空列表」的次要症状。
      return JSON.stringify({
        ok: true,
        style: style,
        warnings: __warningsOf(),
        initError: __initErrorOf()
      });
    } catch (e) {
      return JSON.stringify({
        ok: false,
        error: __errText(e),
        warnings: __warningsOf(),
        initError: __initErrorOf()
      });
    }
  };
  G.__kniephosInvoke = function (action, argsJson) {
    if (!__SPIDER) return Promise.resolve(JSON.stringify({ __error: '蜘蛛未初始化' }));
    var args = Array.isArray(argsJson) ? argsJson : __json(String(argsJson || '[]'), []);
    if (!Array.isArray(args)) args = [args];
    return __callSpider(String(action || ''), args);
  };
})();
''';
