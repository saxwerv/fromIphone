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

const catalog = transpile(
  path.join(root, 'entry/src/main/ets/LinkCatalog.ets'),
  {}
);
const linkResolver = transpile(
  path.join(root, 'entry/src/main/ets/LinkResolver.ets'),
  { './LinkCatalog': catalog }
);
const router = transpile(
  path.join(root, 'entry/src/main/ets/ContentRouter.ets'),
  {
    './LinkCatalog': catalog,
    './LinkResolver': linkResolver
  }
);
const recordModule = transpile(
  path.join(root, 'entry/src/main/ets/ContinuityRecord.ets'),
  { './ContentRouter': router }
);

let passed = 0;
function check(name, fn) {
  fn();
  passed += 1;
  console.log(`PASS ${name}`);
}

function shared(kind, value, title = '', mime = '', size = 0) {
  return {
    id: `item-${kind}-${title}`,
    kind,
    value,
    title,
    mime,
    size,
    sourceApp: 'test',
    createdAt: 1764892800000,
    sourceDeviceId: 'iphone',
    targetDeviceId: 'huawei-demo'
  };
}

function routeItem(kind, value, title = '', mime = '', size = 0) {
  return router.routeContent(shared(kind, value, title, mime, size), null);
}

check('Bilibili b23 URL routes to App with browser fallback', () => {
  const result = routeItem('url', 'https://b23.tv/abc123');
  assert.equal(result.route, router.RouteKind.CONTINUE);
  assert.equal(result.targetApp, router.RouteTargetApp.BILIBILI);
  assert.equal(result.fallbackUrl, 'https://b23.tv/abc123');
});

check('BVID text derives Bilibili scheme', () => {
  const result = routeItem('text', '看一下 BV1xx411c7mD');
  assert.equal(result.route, router.RouteKind.CONTINUE);
  assert.equal(result.uri, 'bilibili://video/BV1xx411c7mD');
});

check('Legacy av Bilibili URL derives Bilibili scheme', () => {
  const result = routeItem(
    'url',
    'https://m.bilibili.com/video/av11772630648014?trackid=demo'
  );
  assert.equal(result.route, router.RouteKind.CONTINUE);
  assert.equal(result.contentKind, router.RouteContentKind.BILIBILI);
  assert.equal(result.uri, 'bilibili://video/av11772630648014');
});

check('Bilibili download_app wrapper unwraps preUrl before routing', () => {
  const result = routeItem(
    'url',
    'https://d.bilibili.com/download_app.html?preUrl=' +
      'https%3A%2F%2Fm.bilibili.com%2Fvideo%2Fav11772630648014%3Ftrackid%3Ddemo'
  );
  assert.equal(result.contentKind, router.RouteContentKind.BILIBILI);
  assert.equal(result.uri, 'bilibili://video/av11772630648014');
  assert.equal(
    result.fallbackUrl,
    'https://m.bilibili.com/video/av11772630648014?trackid=demo'
  );
});

check('Bilibili domain routes as Bilibili', () => {
  const result = routeItem('url', 'https://www.bilibili.com/video/BV1xx411c7mD');
  assert.equal(result.contentKind, router.RouteContentKind.BILIBILI);
  assert.equal(result.uri, 'bilibili://video/BV1xx411c7mD');
});

check('Bare Bilibili domain text routes as Bilibili', () => {
  const result = routeItem(
    'text',
    'www.bilibili.com/video/BV1xx411c7mD'
  );
  assert.equal(result.route, router.RouteKind.CONTINUE);
  assert.equal(result.uri, 'bilibili://video/BV1xx411c7mD');
});

check('Taobao URL routes to runtime-gated App action', () => {
  const result = routeItem('url', 'https://item.taobao.com/item.htm?id=1');
  assert.equal(result.route, router.RouteKind.OPEN_APP);
  assert.equal(result.targetApp, router.RouteTargetApp.TAOBAO);
  assert.equal(result.uri, 'https://item.taobao.com/item.htm?id=1');
  assert.equal(result.nativeUri, 'taobao://');
  assert.equal(result.contentKind, router.RouteContentKind.TAOBAO);
});

check('Tmall URL preserves Tmall content kind', () => {
  const result = routeItem('url', 'https://detail.tmall.com/item.htm?id=1');
  assert.equal(result.targetApp, router.RouteTargetApp.TMALL);
  assert.equal(result.contentKind, router.RouteContentKind.TMALL);
});

check('Taobao short-link domain routes to Taobao', () => {
  const result = routeItem('url', 'https://m.tb.cn/h.abc123');
  assert.equal(result.targetApp, router.RouteTargetApp.TAOBAO);
  assert.equal(result.contentKind, router.RouteContentKind.TAOBAO);
});

check('Bare Taobao domain text routes to Taobao', () => {
  const result = routeItem('text', 'item.taobao.com/item.htm?id=1');
  assert.equal(result.targetApp, router.RouteTargetApp.TAOBAO);
  assert.equal(result.uri, 'https://item.taobao.com/item.htm?id=1');
  assert.equal(result.nativeUri, 'taobao://');
});

check('Taobao password routes to App or copy fallback', () => {
  const result = routeItem('text', '淘宝口令 ￥AbCd1234￥');
  assert.equal(result.route, router.RouteKind.OPEN_APP);
  assert.equal(result.targetApp, router.RouteTargetApp.TAOBAO);
  assert.equal(result.fallbackUrl, '');
});

check('JD URL routes to HTTPS App Linking candidate', () => {
  const result = routeItem('url', 'https://item.jd.com/10001.html');
  assert.equal(result.route, router.RouteKind.OPEN_APP);
  assert.equal(result.targetApp, router.RouteTargetApp.JD);
  assert.equal(result.uri, 'https://item.jd.com/10001.html');
});

check('Address routes to confirmed map search', () => {
  const result = routeItem('text', '杭州市西湖区文三路90号');
  assert.equal(result.route, router.RouteKind.MAP);
  assert.equal(result.contentKind, router.RouteContentKind.ADDRESS);
  assert.equal(result.needsConfirm, true);
});

check('Contextual address without administrative markers still routes to map', () => {
  const result = routeItem('text', '导航到：望京 SOHO');
  assert.equal(result.route, router.RouteKind.MAP);
});

check('Phone routes to confirmed dialer action', () => {
  const result = routeItem('text', '13800138000');
  assert.equal(result.route, router.RouteKind.DIAL);
  assert.equal(result.contentKind, router.RouteContentKind.PHONE);
  assert.equal(result.needsConfirm, true);
  assert.equal(result.uri, '13800138000');
});

check('Service phone routes to dialer', () => {
  const result = routeItem('text', '400-800-8888');
  assert.equal(result.route, router.RouteKind.DIAL);
  assert.equal(result.uri, '4008008888');
});

check('Tracking number routes to query URL', () => {
  const result = routeItem('text', 'SF1234567890123');
  assert.equal(result.route, router.RouteKind.TRACK);
  assert.equal(result.contentKind, router.RouteContentKind.TRACKING);
  assert.equal(result.needsConfirm, false);
  assert.match(result.uri, /nu=SF1234567890123/);
});

check('PDF routes to confirmed direct-file action', () => {
  const result = routeItem('file', 'file-1', '合同.pdf', 'application/pdf', 1024);
  assert.equal(result.route, router.RouteKind.SAVE_FILE);
  assert.equal(result.contentKind, router.RouteContentKind.DOCUMENT);
  assert.equal(result.needsConfirm, true);
});

check('Office document classification', () => {
  const result = routeItem(
    'file',
    'file-2',
    '预算.xlsx',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    2048
  );
  assert.equal(result.contentKind, router.RouteContentKind.DOCUMENT);
});

check('Image and video classifications', () => {
  assert.equal(
    routeItem('file', 'image', 'photo.jpg', 'image/jpeg').contentKind,
    router.RouteContentKind.IMAGE
  );
  assert.equal(
    routeItem('file', 'video', 'clip.mp4', 'video/mp4').contentKind,
    router.RouteContentKind.VIDEO
  );
});

check('Generic file classification', () => {
  const result = routeItem(
    'file',
    'archive',
    'data.zip',
    'application/zip'
  );
  assert.equal(result.contentKind, router.RouteContentKind.FILE);
});

check('OTP boundary 4 digits with context passes', () => {
  assert.equal(router.extractOtpCode('验证码 1234'), '1234');
  assert.equal(
    routeItem('text', '验证码：1234').route,
    router.RouteKind.COPY_OTP
  );
});

check('OTP boundary 8 digits with context passes', () => {
  assert.equal(router.extractOtpCode('OTP code 12345678'), '12345678');
});

check('OTP boundary 3 and 9 digits fail', () => {
  assert.equal(router.extractOtpCode('验证码 123'), '');
  assert.equal(router.extractOtpCode('验证码 123456789'), '');
});

check('OTP context keyword is required', () => {
  assert.equal(router.extractOtpCode('123456'), '');
  assert.equal(routeItem('text', '123456').route, router.RouteKind.UNSUPPORTED);
});

check('Unknown public link routes to browser', () => {
  const result = routeItem('url', 'https://example.com/article');
  assert.equal(result.route, router.RouteKind.BROWSER);
  assert.equal(result.contentKind, router.RouteContentKind.LINK);
});

check('Amap POI URL derives verified native POI URI', () => {
  const result = routeItem(
    'url',
    'https://m.amap.com/poi/detail?poiid=B00155DNI5&src=app_share'
  );
  assert.equal(result.route, router.RouteKind.OPEN_APP);
  assert.equal(result.targetApp, router.RouteTargetApp.AMAP);
  assert.equal(
    result.nativeUri,
    'amapuri://poi/detail?poiid=B00155DNI5'
  );
});

check('Netease song URL derives verified native song URI', () => {
  const result = routeItem(
    'url',
    'https://y.music.163.com/m/song?id=3372148290&app_version=9.6.43'
  );
  assert.equal(result.route, router.RouteKind.OPEN_APP);
  assert.equal(result.targetApp, router.RouteTargetApp.NETEASE_MUSIC);
  assert.equal(
    result.nativeUri,
    'orpheus://song?id=3372148290'
  );
});

check('Hongguo novel H5 derives verified native video URI', () => {
  const result = routeItem(
    'url',
    'https://novelquickapp.com/hongguo/ug/pages/video-animation-share' +
      '?vid=7715787176981564478&video_id=7715787143934643262'
  );
  assert.equal(result.route, router.RouteKind.OPEN_APP);
  assert.equal(result.targetApp, router.RouteTargetApp.HONGGUO);
  assert.equal(
    result.nativeUri,
    'dragon8662://video?vid=7715787176981564478'
  );
});

check('Meituan evoke wrapper unwraps embedded imeituan scheme', () => {
  const result = routeItem(
    'url',
    'https://w.dianping.com/cube/evoke/meituan.html?url=' +
      encodeURIComponent(
        'imeituan://www.meituan.com/food/deal?did=1326849666&poiid=1520476984'
      )
  );
  assert.equal(result.route, router.RouteKind.OPEN_APP);
  assert.equal(result.targetApp, router.RouteTargetApp.MEITUAN);
  assert.equal(
    result.uri,
    'imeituan://www.meituan.com/food/deal?did=1326849666&poiid=1520476984'
  );
});

check('Dianping login wrapper unwraps redir feed URL', () => {
  const result = routeItem(
    'url',
    'https://maccount.dianping.com/mlogin/smslogin?redir=' +
      encodeURIComponent(
        'http://m.dianping.com/feeddetail/3590618626?sceneType=0'
      )
  );
  assert.equal(result.route, router.RouteKind.OPEN_APP);
  assert.equal(result.targetApp, router.RouteTargetApp.DIANPING);
  assert.equal(
    result.uri,
    'http://m.dianping.com/feeddetail/3590618626?sceneType=0'
  );
  assert.equal(
    result.nativeUri,
    'dianping://feeddetail?feedId=3590618626'
  );
});

check('Unknown bare domain text routes to browser', () => {
  const result = routeItem('text', 'example.com/article');
  assert.equal(result.route, router.RouteKind.BROWSER);
});

check('Private and localhost URLs are rejected from opening', () => {
  assert.equal(
    routeItem('url', 'https://192.168.1.8/private').route,
    router.RouteKind.UNSUPPORTED
  );
  assert.equal(
    routeItem('url', 'https://localhost:8443/private').route,
    router.RouteKind.UNSUPPORTED
  );
});

check('Unknown text routes to copy-only fallback', () => {
  const result = routeItem('text', '一段普通文本');
  assert.equal(result.route, router.RouteKind.UNSUPPORTED);
  assert.equal(result.contentKind, router.RouteContentKind.TEXT);
  assert.equal(result.targetApp, router.RouteTargetApp.CLIPBOARD);
});

check('Legacy Bilibili record remains compatible', () => {
  const result = router.routeContent(null, {
    appId: 'bilibili',
    contentId: 'BV1xx411c7mD',
    canonicalUrl: 'https://www.bilibili.com/video/BV1xx411c7mD',
    title: 'legacy'
  });
  assert.equal(result.route, router.RouteKind.CONTINUE);
  assert.equal(result.uri, 'bilibili://video/BV1xx411c7mD');
});

check('Legacy web record routes to browser', () => {
  const result = router.routeContent(null, {
    appId: 'web',
    contentId: '',
    canonicalUrl: 'https://example.com/legacy',
    title: 'legacy web'
  });
  assert.equal(result.route, router.RouteKind.BROWSER);
});

check('File shared item accepts metadata-only value', () => {
  const item = router.parseSharedItem({
    id: 'file-meta',
    kind: 'file',
    value: '',
    title: 'report.pdf',
    mime: 'application/pdf',
    size: 4096,
    createdAt: 1764892800000,
    targetDeviceId: 'huawei-demo'
  }, 'huawei-demo');
  assert.notEqual(item, null);
  assert.equal(item.value, '');
});

check('Record parser accepts empty canonical URL when sharedItem exists', () => {
  const record = recordModule.continuityRecordFromWire({
    schemaVersion: 1,
    id: 'event-file',
    appId: 'web',
    canonicalUrl: '',
    title: 'shared file',
    sourceDeviceId: 'iphone',
    targetDeviceId: 'huawei-demo',
    createdAt: 1764892800000,
    expiresAt: 1764893400000,
    sharedItem: {
      id: 'file-meta',
      kind: 'file',
      value: 'file-meta',
      title: 'report.pdf',
      mime: 'application/pdf',
      size: 4096,
      createdAt: 1764892800000,
      targetDeviceId: 'huawei-demo'
    }
  }, 'huawei-demo');
  assert.notEqual(record, null);
  assert.equal(record.canonicalUrl, '');
  assert.equal(record.sharedItem.kind, router.SharedItemKind.FILE);
});

check('Record parser accepts a sharedItem-only event', () => {
  const record = recordModule.continuityRecordFromWire({
    sharedItem: {
      id: 'event-text',
      kind: 'text',
      value: '验证码 123456',
      title: '验证码',
      mime: 'text/plain',
      size: 16,
      sourceApp: 'messages',
      createdAt: 1764892800000,
      sourceDeviceId: 'iphone',
      targetDeviceId: 'huawei-demo'
    }
  }, 'huawei-demo');
  assert.notEqual(record, null);
  assert.equal(record.canonicalUrl, '');
  assert.equal(record.sharedItem.kind, router.SharedItemKind.TEXT);
});

check('Legacy record without sharedItem still requires public URL', () => {
  const record = recordModule.continuityRecordFromWire({
    schemaVersion: 1,
    id: 'event-empty',
    appId: 'web',
    canonicalUrl: '',
    title: 'empty',
    createdAt: 1764892800000
  }, 'huawei-demo');
  assert.equal(record, null);
});

console.log(`\n${passed} checks passed.`);
