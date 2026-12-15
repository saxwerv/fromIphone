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

const pairing = transpile(
  path.join(root, 'entry/src/main/ets/pairing/QrPairing.ets'),
  {}
);

let fakeNets = [
  {
    interfaceName: 'wlan0',
    linkAddresses: [
      { address: { address: '192.168.1.20', family: 1 } }
    ]
  },
  {
    interfaceName: 'tun0',
    linkAddresses: [
      { address: { address: '10.8.0.2', family: 1 } }
    ]
  }
];
const connectionStub = {
  getAllNets: async () => fakeNets.map((_, index) => index),
  getConnectionProperties: async (net) => fakeNets[net]
};
const hilogStub = { warn: () => {}, info: () => {}, error: () => {} };
const wifiStub = { isHotspotActive: () => false };
const lan = transpile(
  path.join(root, 'entry/src/main/ets/continuity/LanAddress.ets'),
  {
    '@kit.NetworkKit': { connection: connectionStub },
    '@kit.PerformanceAnalysisKit': { hilog: hilogStub },
    '@kit.ConnectivityKit': { wifiManager: wifiStub }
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

check('v3 continuity QR parses with 18081', () => {
  const info = pairing.parseFeaturePair(
    'xhbr://connect?v=3&feature=continuity&port=18081&ip=192.168.1.9&t=tok&id=iphone',
    'continuity'
  );
  assert.equal(info.ok, true);
  assert.equal(info.ip, '192.168.1.9');
  assert.equal(info.port, '18081');
  assert.equal(info.feature, 'continuity');
});

check('continuity rejects a clipboard QR', () => {
  const info = pairing.parseFeaturePair(
    'xhbr://connect?v=3&feature=clipboard&port=18082&ip=192.168.1.9&t=tok',
    'continuity'
  );
  assert.equal(info.ok, false);
});

check('continuity rejects a mismatched port', () => {
  const info = pairing.parseFeaturePair(
    'xhbr://connect?v=3&feature=continuity&port=18082&ip=192.168.1.9&t=tok',
    'continuity'
  );
  assert.equal(info.ok, false);
});

check('files QR parses with 18083', () => {
  const info = pairing.parseFeaturePair(
    'xhbr://connect?v=3&feature=files&port=18083&ip=10.0.0.4&t=tok',
    'files'
  );
  assert.equal(info.ok, true);
  assert.equal(info.port, '18083');
});

check('legacy v2 fs code maps to continuity 18081', () => {
  const info = pairing.parseFeaturePair(
    'xhbr://connect?ip=192.168.1.9&fs=18081&gallery=18080&t=tok',
    'continuity'
  );
  assert.equal(info.ok, true);
  assert.equal(info.feature, 'continuity');
  assert.equal(info.port, '18081');
});

check('legacy gallery-only code maps to gallery 18080', () => {
  const info = pairing.parseFeaturePair(
    'xhbr://connect?ip=192.168.1.9&gallery=18080&t=tok',
    'gallery'
  );
  assert.equal(info.ok, true);
  assert.equal(info.port, '18080');
});

check('http QR with token works for manual fallback', () => {
  const info = pairing.parsePair(
    'http://192.168.1.9:18083/v1/ping?t=abc'
  );
  assert.equal(info.ok, true);
  assert.equal(info.ip, '192.168.1.9');
  assert.equal(info.port, '18083');
  assert.equal(info.token, 'abc');
});

check('missing token is rejected', () => {
  const info = pairing.parsePair(
    'xhbr://connect?v=3&feature=continuity&port=18081&ip=192.168.1.9'
  );
  assert.equal(info.ok, false);
});

check('CGNAT 100.64/10 is treated as virtual', () => {
  assert.equal(lan.isCgnatOrVirtual('100.70.49.144'), true);
  assert.equal(lan.isCgnatOrVirtual('100.127.1.1'), true);
  assert.equal(lan.isCgnatOrVirtual('100.128.1.1'), false);
});

await checkAsync('LAN lookup prefers wlan0 and flags VPN', async () => {
  fakeNets = [
    {
      interfaceName: 'tun0',
      linkAddresses: [
        { address: { address: '10.8.0.2', family: 1 } }
      ]
    },
    {
      interfaceName: 'wlan0',
      linkAddresses: [
        { address: { address: '192.168.1.20', family: 1 } }
      ]
    }
  ];
  const info = await lan.getLanAddress();
  assert.equal(info.ip, '192.168.1.20');
  assert.equal(info.interfaceName, 'wlan0');
  assert.equal(info.isWifi, true);
  assert.equal(info.vpnActive, true);
});

console.log(`\n${passed} checks passed.`);
