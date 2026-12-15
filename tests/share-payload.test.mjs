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

const source = fs.readFileSync(
  path.join(root, 'entry/src/main/ets/continuity/SharePayload.ets'),
  'utf8'
);
const js = ts.transpileModule(source, {
  compilerOptions: {
    module: ts.ModuleKind.CommonJS,
    target: ts.ScriptTarget.ES2020
  }
}).outputText;
const module = { exports: {} };
new Function('exports', 'module', js)(module.exports, module);
const payload = module.exports;

let passed = 0;
function check(name, fn) {
  fn();
  passed += 1;
  console.log(`PASS ${name}`);
}

check('Douyin share text extracts the first URL', () => {
  assert.equal(
    payload.firstHttpUrl(
      '3.84 复制打开抖音，看看【作品】 https://v.douyin.com/9hlvplJpirw/ 09/01'
    ),
    'https://v.douyin.com/9hlvplJpirw/'
  );
});

check('Douyin URL drops share query', () => {
  assert.equal(
    payload.compactShareUrl(
      'https://v.douyin.com/9hlvplJpirw/?share_token=abc&utm_source=copy'
    ),
    'https://v.douyin.com/9hlvplJpirw/'
  );
});

check('Youku URL keeps content path and drops tracking query', () => {
  assert.equal(
    payload.compactShareUrl(
      'https://v.youku.com/v_show/id_XNjUxNTA2NTY1Mg==.html' +
        '?x=&sharefrom=harmonynext&playMode=&scene=long'
    ),
    'https://v.youku.com/v_show/id_XNjUxNTA2NTY1Mg==.html'
  );
});

check('Hongguo H5 URL becomes a native video URI', () => {
  assert.equal(
    payload.compactShareUrl(
      'https://novelquickapp.com/hongguo/ug/pages/video-animation-share' +
        '?encrypt_did=abc&video_id=7715787143934643262' +
        '&vid=7715787176981564478&share_type=4'
    ),
    'dragon8662://video?vid=7715787176981564478'
  );
});

check('Generic URL keeps content id and drops utm/share params', () => {
  assert.equal(
    payload.compactShareUrl(
      'https://example.com/item?id=42&utm_source=wechat&share_from=app'
    ),
    'https://example.com/item?id=42'
  );
});

console.log(`\n${passed} checks passed.`);
