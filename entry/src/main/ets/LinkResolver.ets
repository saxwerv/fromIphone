import { findLinkAppRule, LinkAppKind, LinkAppRule } from './LinkCatalog';

export interface LinkTarget {
  kind: LinkAppKind;
  bundleName: string | null;
  abilityName: string | null;
  uri: string;
  nativeUri: string | null;
  label: string;
  fallbackUrl: string;
}

function hostOf(url: string): string {
  const schemeEnd: number = url.indexOf('://');
  if (schemeEnd < 0) return '';
  let rest: string = url.substring(schemeEnd + 3);
  const slash: number = rest.indexOf('/');
  if (slash >= 0) rest = rest.substring(0, slash);
  const colon: number = rest.indexOf(':');
  if (colon >= 0) rest = rest.substring(0, colon);
  return rest.toLowerCase();
}

function pathOf(url: string): string {
  const schemeEnd: number = url.indexOf('://');
  if (schemeEnd < 0) return '';
  const rest: string = url.substring(schemeEnd + 3);
  const slash: number = rest.indexOf('/');
  if (slash < 0) return '/';
  const query: number = rest.indexOf('?', slash);
  const hash: number = rest.indexOf('#', slash);
  let end: number = rest.length;
  if (query >= 0 && query < end) end = query;
  if (hash >= 0 && hash < end) end = hash;
  return rest.substring(slash, end);
}

function queryOf(url: string): string {
  const query: number = url.indexOf('?');
  if (query < 0) return '';
  const hash: number = url.indexOf('#', query);
  return url.substring(
    query + 1,
    hash >= 0 ? hash : url.length
  );
}

function queryValue(url: string, key: string): string {
  const parts: string[] = queryOf(url).split('&');
  for (const part of parts) {
    if (part.length === 0) continue;
    const equals: number = part.indexOf('=');
    const rawKey: string = equals >= 0
      ? part.substring(0, equals)
      : part;
    if (safeDecode(rawKey.replace(/\+/g, ' ')) !== key) continue;
    return safeDecode(
      (equals >= 0 ? part.substring(equals + 1) : '')
        .replace(/\+/g, ' ')
    );
  }
  return '';
}

function safeDecode(value: string): string {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

function contentNativeUri(
  rule: LinkAppRule,
  url: string
): string | null {
  const host: string = hostOf(url);
  const path: string = pathOf(url);
  if (rule.kind === LinkAppKind.AMAP &&
    path.startsWith('/poi/detail')) {
    const poiid: string = queryValue(url, 'poiid');
    if (poiid.length > 0) {
      return `amapuri://poi/detail?poiid=${encodeURIComponent(poiid)}`;
    }
  }
  if (rule.kind === LinkAppKind.NETEASE_MUSIC &&
    (path.startsWith('/m/song') || path.startsWith('/song'))) {
    const id: string = queryValue(url, 'id');
    if (id.length > 0) {
      return `orpheus://song?id=${encodeURIComponent(id)}`;
    }
  }
  if (rule.kind === LinkAppKind.HONGGUO &&
    path.indexOf('video-animation-share') >= 0) {
    const vid: string = queryValue(url, 'vid') ||
      queryValue(url, 'video_id');
    if (vid.length > 0) {
      return `dragon8662://video?vid=${encodeURIComponent(vid)}`;
    }
  }
  return null;
}

/**
 * 美团分享会先落到点评的 evoke 壳页，真正目标在 `url` 参数里。
 * 解出 imeituan:// 后直接按美团深链启动，避免外层 host 被误判成点评/浏览器。
 */
function wrappedMeituanTarget(url: string): LinkTarget | null {
  if (hostOf(url) !== 'w.dianping.com' ||
    pathOf(url) !== '/cube/evoke/meituan.html') {
    return null;
  }
  const embedded: string = safeDecode(queryValue(url, 'url'));
  if (embedded.startsWith('imeituan://')) {
    return {
      kind: LinkAppKind.MEITUAN,
      bundleName: 'com.sankuai.hmeituan',
      abilityName: 'EntryAbility',
      uri: embedded,
      nativeUri: embedded,
      label: '打开美团',
      fallbackUrl: url
    };
  }
  if (embedded.startsWith('http://') || embedded.startsWith('https://')) {
    return {
      kind: LinkAppKind.MEITUAN,
      bundleName: 'com.sankuai.hmeituan',
      abilityName: 'EntryAbility',
      uri: embedded,
      nativeUri: null,
      label: '打开美团',
      fallbackUrl: embedded
    };
  }
  return null;
}

/**
 * 点评分享有时先给登录中转页，真正内容在 redir 参数里。
 * 解包后至少回到 feeddetail 内容页，而不是停在登录页。
 */
function wrappedDianpingTarget(url: string): LinkTarget | null {
  if (hostOf(url) !== 'maccount.dianping.com' ||
    pathOf(url) !== '/mlogin/smslogin') {
    return null;
  }
  const redir: string = safeDecode(queryValue(url, 'redir'));
  if (redir.length === 0) return null;
  const match = redir.match(/\/feeddetail\/(\d+)/);
  const nativeUri: string | null = match !== null && match.length > 1
    ? `dianping://feeddetail?feedId=${match[1]}`
    : null;
  return {
    kind: LinkAppKind.DIANPING,
    bundleName: 'com.sankuai.dianping',
    abilityName: 'EntryAbility',
    uri: redir,
    nativeUri,
    label: '打开大众点评',
    fallbackUrl: redir
  };
}

/**
 * Resolve a public URL to a HarmonyOS app target. The original HTTPS URL is
 * always kept as both `uri` and `fallbackUrl` so App Linking can preserve the
 * host, path, query and redirect. The optional native scheme is only a
 * last-resort app-home fallback after App Linking fails.
 */
export function resolveLinkTarget(url: string): LinkTarget | null {
  const host: string = hostOf(url);
  if (host.length === 0) return null;

  const meituan: LinkTarget | null = wrappedMeituanTarget(url);
  if (meituan !== null) return meituan;
  const dianping: LinkTarget | null = wrappedDianpingTarget(url);
  if (dianping !== null) return dianping;

  const rule: LinkAppRule | null = findLinkAppRule(host, pathOf(url));
  if (rule === null) return null;
  const nativeUri: string | null = contentNativeUri(rule, url);
  return {
    kind: rule.kind,
    bundleName: rule.bundleName,
    abilityName: rule.abilityName,
    uri: url,
    nativeUri: nativeUri !== null ? nativeUri : rule.scheme,
    label: rule.label,
    fallbackUrl: url
  };
}
