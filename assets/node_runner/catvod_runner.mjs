import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';
import { spawn } from 'node:child_process';

/// CatVodOpen 猫源桥：以子进程方式启动 bundle 自带的 HTTP 服务，再用 fetch 转发。
///
/// **为什么要起子进程，而不是在本进程里 import bundle：**
/// bundle 末尾是 `DTr() && Ott()` —— 只有 DTr() 为真才自启动 Fastify 服务，
/// 而 DTr() 的第三个条件是 `/index\.js$/.test(process.argv[1])`。
/// process.argv[1] 是**当前运行的脚本**，无法通过 import 改变；早先的 runner
/// 跑的是 catvod_runner.mjs，这个条件永远不成立，服务从未启动。
/// 旧代码另找出路，手动调了一个它以为的入口 `Rtt` —— 那其实是 bundle 内部的
/// deep-merge 工具（structuredClone 复制默认对象再合并），传进去的函数不能
/// 结构化克隆，直接 DataCloneError 崩掉。这就是「导入转圈后失败」的根因。
///
/// 现在的做法：把 bundle 落成 `<dataDir>/index/index.js` 并以**主脚本**启动它，
/// argv[1] 命中后 bundle 自己 listen；本进程只做 stdin/stdout 协议 ↔ HTTP 转发。

const scriptPath = path.resolve(process.argv[2] || '');
const dataDir = path.resolve(process.argv[3] || process.cwd());
const port = Number(process.env.PORT || 9988);

if (!scriptPath || !fs.existsSync(scriptPath)) {
  process.stderr.write('CatVod script not found\n');
  process.exit(2);
}
fs.mkdirSync(dataDir, { recursive: true });

// bundle 是 esbuild 产物：内部用 require()，入口又有 top-level await。
// 以 .js 作为主脚本跑会走 CJS 解析并报错，所以包一层 ESM 头部再落盘。
const moduleDir = path.join(dataDir, 'index');
fs.mkdirSync(moduleDir, { recursive: true });
const entry = path.join(moduleDir, 'index.js');
{
  const source = fs.readFileSync(scriptPath, 'utf8');
  const wrapped =
    'import { createRequire as __kniephosCreateRequire } from "node:module";\n' +
    'const require = __kniephosCreateRequire(import.meta.url);\n' +
    'const __filename = ' + JSON.stringify(entry) + ';\n' +
    'const __dirname = ' + JSON.stringify(moduleDir) + ';\n' +
    'globalThis.module = globalThis.module || { exports: {} };\n' +
    'globalThis.exports = globalThis.module.exports;\n' +
    source;
  fs.writeFileSync(entry, wrapped, 'utf8');
}

// 子进程继承 PORT / NODE_PATH：bundle 用 NODE_PATH 作为数据目录根。
//
// ★ 必须清掉 CATVOD_DISABLE_AUTOSTART。
// Dart 侧为「旧契约」（由宿主手动调入口）传了这个变量，但现在的实现完全
// 依赖 bundle 自启动：变量留着，bundle 加载完就 exit(0)，服务永不 listen，
// Dart 侧只能等到超时 —— 用户看到的就是「转圈之后没有任何结果」。
const childEnv = { ...process.env, PORT: String(port), NODE_PATH: dataDir };
delete childEnv.CATVOD_DISABLE_AUTOSTART;
const child = spawn(process.execPath, [entry], {
  cwd: moduleDir,
  env: childEnv,
  stdio: ['ignore', 'pipe', 'pipe'],
});
// bundle 日志量很大，全部转到 stderr，避免污染 stdin/stdout 协议。
child.stdout.on('data', (d) => process.stderr.write(d));
child.stderr.on('data', (d) => process.stderr.write(d));
let childExited = false;
child.on('exit', (code) => {
  childExited = true;
  process.stderr.write('CatVod bundle exited with code ' + code + '\n');
});

async function waitForServer(timeoutMs = 90000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline && !childExited) {
    try {
      const res = await fetch('http://127.0.0.1:' + port + '/config');
      if (res.ok || res.status === 404) return true;
    } catch (_) {
      // 还没起来
    }
    await new Promise((r) => setTimeout(r, 250));
  }
  return false;
}

function send(message) {
  process.stdout.write(JSON.stringify(message) + '\n');
}

function shutdown(code = 0) {
  try {
    child.kill();
  } catch (_) {}
  process.exit(code);
}

const ready = await waitForServer();
if (!ready) {
  process.stderr.write('CatVod server did not start in time\n');
  shutdown(4);
}
send({ ready: true });

const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.on('line', async (line) => {
  let request;
  try {
    request = JSON.parse(line);
  } catch (_) {
    send({ id: null, ok: false, error: 'invalid JSON request' });
    return;
  }
  try {
    const op = String(request.op || '');
    if (op === 'close') {
      send({ id: request.id, ok: true });
      setTimeout(() => shutdown(0), 0);
      return;
    }
    let url;
    let init;
    if (op === 'config') {
      url = 'http://127.0.0.1:' + port + '/config';
      init = { method: 'GET' };
    } else if (op === 'invoke') {
      const target = String(request.path || '');
      if (!target.startsWith('/spider/')) {
        throw new Error('invalid spider path');
      }
      url = 'http://127.0.0.1:' + port + target;
      init = {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify(
          request.body && typeof request.body === 'object' ? request.body : {},
        ),
      };
    } else {
      throw new Error('unknown operation: ' + op);
    }
    const res = await fetch(url, init);
    const body = await res.text();
    send({ id: request.id, ok: res.ok, status: res.status, body });
  } catch (error) {
    send({
      id: request && request.id,
      ok: false,
      error: error && error.message ? error.message : String(error),
    });
  }
});
rl.on('close', () => shutdown(0));