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

function transpile(sourcePath) {
  const source = fs.readFileSync(sourcePath, 'utf8');
  const js = ts.transpileModule(source, {
    compilerOptions: {
      module: ts.ModuleKind.CommonJS,
      target: ts.ScriptTarget.ES2020
    }
  }).outputText;
  const module = { exports: {} };
  new Function('exports', 'module', 'require', js)(
    module.exports,
    module,
    () => {
      throw new Error('Unexpected module import');
    }
  );
  return module.exports;
}

const policy = transpile(
  path.join(root, 'entry/src/main/ets/BleLinkPolicy.ets')
);

let passed = 0;
function check(name, fn) {
  fn();
  passed += 1;
  console.log(`PASS ${name}`);
}

function guard(overrides = {}) {
  return {
    starting: false,
    connecting: false,
    scanning: false,
    repairing: false,
    gattPresent: false,
    connected: false,
    ...overrides
  };
}

check('initial scan starts only when the link is completely idle', () => {
  assert.equal(policy.canStartInitialScan(guard()), true);
});

check('initial scan is blocked while connecting', () => {
  assert.equal(policy.canStartInitialScan(guard({ connecting: true })), false);
});

check('initial scan is blocked while scanning', () => {
  assert.equal(policy.canStartInitialScan(guard({ scanning: true })), false);
});

check('initial scan is blocked while repairing', () => {
  assert.equal(policy.canStartInitialScan(guard({ repairing: true })), false);
});

check('initial scan is blocked when a GATT client still exists', () => {
  assert.equal(policy.canStartInitialScan(guard({ gattPresent: true })), false);
});

check('heartbeat sequence starts at one and never duplicates zero', () => {
  assert.equal(policy.nextHeartbeatSequence(0), 1);
  assert.equal(policy.nextHeartbeatSequence(1), 2);
  assert.equal(policy.nextHeartbeatSequence(0xffffffff), 1);
});

check('fresh heartbeat ACK is accepted', () => {
  assert.equal(policy.isPlausibleHeartbeatAck(8, 8), true);
  assert.equal(policy.isPlausibleHeartbeatAck(7, 8), true);
});

check('stale or future heartbeat ACK is ignored', () => {
  assert.equal(policy.isPlausibleHeartbeatAck(437, 8), false);
  assert.equal(policy.isPlausibleHeartbeatAck(5, 8), false);
  assert.equal(policy.isPlausibleHeartbeatAck(8, 25), false);
  assert.equal(policy.isPlausibleHeartbeatAck(9, 8), false);
  assert.equal(policy.isPlausibleHeartbeatAck(0, 8), false);
});

check('first heartbeat ACK timeout uses the first send time', () => {
  assert.equal(policy.firstAckTimedOut(7999, 1, 8000), false);
  assert.equal(policy.firstAckTimedOut(8001, 1, 8000), true);
  assert.equal(policy.firstAckTimedOut(9999, 0, 8000), false);
});

check('steady ACK timeout needs consecutive misses', () => {
  assert.equal(policy.steadyAckTimedOut(7000, 1000, 6000, 0, 2), false);
  assert.equal(policy.steadyAckTimedOut(7000, 1000, 6000, 1, 2), true);
  assert.equal(policy.steadyAckTimedOut(6999, 1000, 6000, 1, 2), false);
  assert.equal(policy.steadyAckTimedOut(7000, 0, 6000, 1, 2), false);
});

console.log(`${passed} checks passed`);
