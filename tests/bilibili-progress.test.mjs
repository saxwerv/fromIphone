import fs from 'node:fs';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const require = createRequire(import.meta.url);
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const compilerPath = process.env.DEVECO_TYPESCRIPT ||
  'D:/DevEco Studio/tools/hvigor/hvigor/node_modules/typescript/lib/typescript.js';
const ts = require(compilerPath);

function transpile(sourcePath, moduleMap) {
  const source = fs.readFileSync(sourcePath, 'utf8');
  const js = ts.transpileModule(source, {
    compilerOptions: {
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2020
    }
  }).outputText;
  const module = { exports: {} };
  const localRequire = (id) => {
    if (moduleMap[id]) return moduleMap[id];
    throw new Error(`Unexpected module import: ${id}`);
  };
  new Function('exports', 'module', 'require', js)(
    module.exports,
    module,
    localRequire
  );
  return module.exports;
}

const BVID = 'BV1xx411c7mD';

function historyJson(list, code = 0) {
  return JSON.stringify({
    code,
    message: '0',
    data: {
      cursor: { is_end: true },
      list
    }
  });
}

const storeData = {};
const fakeStore = {
  get: async (key, fallback) =>
    Object.prototype.hasOwnProperty.call(storeData, key)
      ? storeData[key]
      : fallback,
  put: async (key, value) => {
    storeData[key] = value;
  },
  delete: async (key) => {
    delete storeData[key];
  },
  flush: async () => {}
};

let historyResponseBody = historyJson([
  { history: { bvid: BVID }, progress: 125 }
]);
let capturedRequest = null;
const preferencesStub = {
  getPreferences: async () => fakeStore
};
const httpStub = {
  RequestMethod: { GET: 'GET' },
  createHttp: () => ({
    request: (url, options) => {
      capturedRequest = { url, options };
      return Promise.resolve({
        responseCode: 200,
        result: historyResponseBody
      });
    },
    destroy: () => {}
  })
};

// The service lazily asks the ArkUI runtime for its ability context when
// init() was not called; provide a harmless stub for Node.
globalThis.getContext = () => ({});

const bilibili = transpile(
  path.join(root, 'entry/src/main/ets/BilibiliProgressService.ets'),
  {
    '@kit.AbilityKit': { common: {} },
    '@kit.ArkData': { preferences: preferencesStub },
    '@kit.NetworkKit': { http: httpStub }
  }
);

let passed = 0;
function check(name, fn) {
  fn();
  passed += 1;
  console.log(`PASS ${name}`);
}

async function checkAsync(name, fn) {
  await fn();
  passed += 1;
  console.log(`PASS ${name}`);
}

check('parse matches bvid and converts seconds to ms', () => {
  const json = historyJson([
    {
      title: '视频标题',
      duration: 600,
      history: { bvid: BVID, oid: 123, page: 1 },
      progress: 125
    }
  ]);
  assert.equal(bilibili.parseBilibiliHistory(json, BVID), 125000);
});

check('parse tolerates missing title and duration', () => {
  const json = historyJson([
    { history: { bvid: BVID }, progress: 9 }
  ]);
  assert.equal(bilibili.parseBilibiliHistory(json, BVID), 9000);
});

check('parse accepts progress nested under history', () => {
  const json = historyJson([
    { history: { bvid: BVID, progress: 42 } }
  ]);
  assert.equal(bilibili.parseBilibiliHistory(json, BVID), 42000);
});

check('parse accepts numeric string progress', () => {
  const json = historyJson([
    { history: { bvid: BVID }, progress: '12.5' }
  ]);
  assert.equal(bilibili.parseBilibiliHistory(json, BVID), 12500);
});

check('parse returns null for non-zero api code', () => {
  const json = historyJson([
    { history: { bvid: BVID }, progress: 30 }
  ], -101);
  assert.equal(bilibili.parseBilibiliHistory(json, BVID), null);
});

check('parse returns null for invalid JSON', () => {
  assert.equal(bilibili.parseBilibiliHistory('not-json', BVID), null);
});

check('parse returns null when bvid has no match', () => {
  const json = historyJson([
    { history: { bvid: 'BV1zz411c7mD' }, progress: 30 }
  ]);
  assert.equal(bilibili.parseBilibiliHistory(json, BVID), null);
});

check('parse returns null for non-numeric progress', () => {
  const json = historyJson([
    { history: { bvid: BVID }, progress: 'wat' }
  ]);
  assert.equal(bilibili.parseBilibiliHistory(json, BVID), null);
});

check('https Bilibili video gets t seconds', () => {
  assert.equal(
    bilibili.applyResumePosition(
      'https://www.bilibili.com/video/' + BVID,
      90500
    ),
    'https://www.bilibili.com/video/' + BVID + '?t=90'
  );
});

check('https Bilibili video with existing query uses ampersand', () => {
  assert.equal(
    bilibili.applyResumePosition(
      'https://www.bilibili.com/video/' + BVID + '?p=2&spm_id_from=333',
      95000
    ),
    'https://www.bilibili.com/video/' + BVID +
      '?p=2&spm_id_from=333&t=95'
  );
});

check('bilibili scheme gets t seconds', () => {
  assert.equal(
    bilibili.applyResumePosition(
      'bilibili://video/' + BVID,
      120999
    ),
    'bilibili://video/' + BVID + '?t=120'
  );
});

check('bilibili scheme with existing query uses ampersand', () => {
  assert.equal(
    bilibili.applyResumePosition(
      'bilibili://video/' + BVID + '?p=3',
      61000
    ),
    'bilibili://video/' + BVID + '?p=3&t=61'
  );
});

check('existing t is replaced instead of duplicated', () => {
  assert.equal(
    bilibili.applyResumePosition(
      'https://www.bilibili.com/video/' + BVID + '?t=10&p=2',
      88000
    ),
    'https://www.bilibili.com/video/' + BVID + '?t=88&p=2'
  );
});

check('fragment is preserved after the query', () => {
  assert.equal(
    bilibili.applyResumePosition(
      'https://www.bilibili.com/video/' + BVID + '#reply',
      30000
    ),
    'https://www.bilibili.com/video/' + BVID + '?t=30#reply'
  );
});

check('non-Bilibili URL is untouched', () => {
  const url = 'https://example.com/video/' + BVID + '?p=2';
  assert.equal(bilibili.applyResumePosition(url, 60000), url);
});

check('non-video Bilibili URL is untouched', () => {
  const url = 'https://www.bilibili.com/bangumi/play/ep123456';
  assert.equal(bilibili.applyResumePosition(url, 60000), url);
});

check('zero position leaves URL untouched', () => {
  const url = 'https://www.bilibili.com/video/' + BVID;
  assert.equal(bilibili.applyResumePosition(url, 0), url);
});

check('negative position leaves URL untouched', () => {
  const url = 'https://www.bilibili.com/video/' + BVID;
  assert.equal(bilibili.applyResumePosition(url, -5000), url);
});

await checkAsync('service saves SESSDATA, queries official history, clears login', async () => {
  const service = bilibili.BilibiliProgressService.shared;

  const saved = await service.saveCookieFromWeb(
    'buvid3=boot; SESSDATA=abc%2Cdef%2C123; bili_jct=csrf'
  );
  assert.equal(saved, true);
  assert.equal(storeData.bilibiliCookie, 'abc%2Cdef%2C123');
  assert.equal(await service.hasLogin(), true);

  const positionMs = await service.resolvePositionMs(BVID);
  assert.equal(positionMs, 125000, `lastError=${service.lastError}`);
  assert.equal(
    capturedRequest.url,
    'https://api.bilibili.com/x/web-interface/history/cursor?ps=50&type=archive'
  );
  assert.equal(
    capturedRequest.options.header.Cookie,
    'SESSDATA=abc%2Cdef%2C123'
  );

  await service.clearLogin();
  assert.equal(await service.hasLogin(), false);
  assert.equal(await service.resolvePositionMs(BVID), null);
  assert.match(service.lastError, /未登录/);
});

await checkAsync('service rejects a web cookie without SESSDATA', async () => {
  const service = bilibili.BilibiliProgressService.shared;
  const saved = await service.saveCookieFromWeb('buvid3=boot; bili_jct=csrf');
  assert.equal(saved, false);
  assert.match(service.lastError, /SESSDATA/);
});

console.log(`\n${passed} checks passed.`);
