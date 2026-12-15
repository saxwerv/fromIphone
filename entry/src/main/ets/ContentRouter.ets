import { LinkAppKind } from './LinkCatalog';
import { LinkTarget, resolveLinkTarget } from './LinkResolver';

export const HUAWEI_BILIBILI_BUNDLE: string = 'yylx.danmaku.bili';
export const HUAWEI_BILIBILI_ABILITY: string = 'EntryAbility';

export enum SharedItemKind {
  URL = 'url',
  TEXT = 'text',
  FILE = 'file'
}

export enum RouteKind {
  CONTINUE = 'continue',
  OPEN_APP = 'openApp',
  MAP = 'map',
  DIAL = 'dial',
  SMS = 'sms',
  TRACK = 'track',
  SAVE_FILE = 'saveFile',
  COPY_OTP = 'copyOtp',
  BROWSER = 'browser',
  UNSUPPORTED = 'unsupported'
}

export enum RouteContentKind {
  BILIBILI = 'bilibili',
  TAOBAO = 'taobao',
  TMALL = 'tmall',
  JD = 'jd',
  ADDRESS = 'address',
  PHONE = 'phone',
  TRACKING = 'tracking',
  DOCUMENT = 'document',
  IMAGE = 'image',
  VIDEO = 'video',
  FILE = 'file',
  OTP = 'otp',
  LINK = 'link',
  TEXT = 'text',
  UNKNOWN = 'unknown'
}

export enum RouteTargetApp {
  BILIBILI = 'bilibili',
  TAOBAO = 'taobao',
  TMALL = 'tmall',
  JD = 'jd',
  PINDUODUO = 'pinduoduo',
  MEITUAN = 'meituan',
  HONGGUO = 'hongguo',
  DOUYIN = 'douyin',
  XIAOHONGSHU = 'xiaohongshu',
  DIANPING = 'dianping',
  CTRIP = 'ctrip',
  FLIGGY = 'fliggy',
  AMAP = 'amap',
  NETEASE_MUSIC = 'neteaseMusic',
  QQ_MUSIC = 'qqMusic',
  QQ = 'qq',
  WECHAT = 'wechat',
  YOUKU = 'youku',
  ALIPAY = 'alipay',
  QUARK = 'quark',
  WPS = 'wps',
  OTHER_APP = 'otherApp',
  PETAL_MAPS = 'petalMaps',
  DIALER = 'dialer',
  SMS = 'sms',
  BROWSER = 'browser',
  FILES = 'files',
  CLIPBOARD = 'clipboard'
}

export interface SharedItem {
  id: string;
  kind: SharedItemKind;
  value: string;
  title: string;
  mime: string;
  size: number;
  sourceApp: string;
  createdAt: number;
  sourceDeviceId: string;
  targetDeviceId: string;
}

export interface SharedItemWire {
  id?: string;
  kind?: string;
  value?: string;
  title?: string;
  mime?: string;
  size?: number | string;
  sourceApp?: string;
  createdAt?: number | string;
  sourceDeviceId?: string;
  targetDeviceId?: string;
}

export interface RouteLegacyRecord {
  appId: string;
  contentId: string;
  canonicalUrl: string;
  title: string;
}

export interface RouteDecision {
  route: RouteKind;
  targetApp: RouteTargetApp;
  uri: string;
  bundleName?: string;
  abilityName?: string;
  nativeUri?: string;
  nativeApp?: boolean;
  label: string;
  needsConfirm: boolean;
  fallbackUrl: string;
  contentKind: RouteContentKind;
}

export function parseSharedItem(
  wire: SharedItemWire | undefined | null,
  targetDeviceId: string
): SharedItem | null {
  if (wire === undefined || wire === null) return null;
  const id: string = trimText(wire.id);
  const kindText: string = trimText(wire.kind).toLowerCase();
  if (id.length === 0 || id.length > 160) return null;
  if (kindText !== SharedItemKind.URL && kindText !== SharedItemKind.TEXT &&
    kindText !== SharedItemKind.FILE) {
    return null;
  }
  const target: string = trimText(wire.targetDeviceId);
  if (target.length > 0 && targetDeviceId.length > 0 && target !== targetDeviceId) {
    return null;
  }
  const value: string = trimText(wire.value);
  if (kindText !== SharedItemKind.FILE && value.length === 0) return null;
  const size: number = numberValue(wire.size, 0);
  return {
    id,
    kind: kindText as SharedItemKind,
    value,
    title: trimText(wire.title),
    mime: trimText(wire.mime).toLowerCase(),
    size: size > 0 ? size : 0,
    sourceApp: trimText(wire.sourceApp),
    createdAt: numberValue(wire.createdAt, 0),
    sourceDeviceId: trimText(wire.sourceDeviceId),
    targetDeviceId: target
  };
}

export function routeContent(
  sharedItem: SharedItem | null,
  record: RouteLegacyRecord | null
): RouteDecision {
  if (sharedItem !== null) {
    if (sharedItem.kind === SharedItemKind.FILE) {
      return routeFile(sharedItem);
    }
    if (sharedItem.kind === SharedItemKind.URL) {
      return routeUrl(sharedItem.value, sharedItem.title);
    }
    return routeText(sharedItem.value, sharedItem.title);
  }
  if (record === null) return unsupportedDecision('没有可路由的内容');

  const appId: string = record.appId.trim().toLowerCase();
  const canonical: string = normalizePublicHttpsUrl(record.canonicalUrl);
  if (appId === 'bilibili') {
    const bvid: string = extractBilibiliVideoId(record.contentId).length > 0
      ? extractBilibiliVideoId(record.contentId)
      : extractBilibiliVideoId(record.canonicalUrl);
    const fallback: string = canonical.length > 0 ? canonical
      : (bvid.length > 0 ? `https://www.bilibili.com/video/${bvid}` : '');
    if (bvid.length > 0 || fallback.length > 0) {
      return {
        route: RouteKind.CONTINUE,
        targetApp: RouteTargetApp.BILIBILI,
        uri: bvid.length > 0
          ? bilibiliNativeUri(bvid, record.canonicalUrl)
          : fallback,
        bundleName: HUAWEI_BILIBILI_BUNDLE,
        abilityName: HUAWEI_BILIBILI_ABILITY,
        nativeUri: 'bilibili://',
        nativeApp: true,
        label: '继续观看',
        needsConfirm: false,
        fallbackUrl: fallback,
        contentKind: RouteContentKind.BILIBILI
      };
    }
  }
  if (canonical.length > 0) return routeUrl(canonical, record.title);
  return unsupportedDecision('记录没有可打开的公开链接');
}

export function routeUrl(value: string, title: string): RouteDecision {
  const url: string = unwrapBilibiliRedirect(value);
  if (url.length === 0) {
    return unsupportedDecision('本地或非 HTTPS 链接已拦截');
  }
  const host: string = hostOf(url);
  const bvid: string = extractBilibiliVideoId(url);
  if (bvid.length > 0 || isDomain(host, 'bilibili.com') ||
    isDomain(host, 'b23.tv')) {
    return {
      route: RouteKind.CONTINUE,
      targetApp: RouteTargetApp.BILIBILI,
      uri: bvid.length > 0 ? bilibiliNativeUri(bvid, url) : url,
      bundleName: HUAWEI_BILIBILI_BUNDLE,
      abilityName: HUAWEI_BILIBILI_ABILITY,
      nativeUri: 'bilibili://',
      nativeApp: true,
      label: bvid.length > 0 ? '继续观看' : '打开 B 站',
      needsConfirm: false,
      fallbackUrl: url,
      contentKind: RouteContentKind.BILIBILI
    };
  }
  const target: LinkTarget | null = resolveLinkTarget(url);
  if (target !== null) {
    return {
      route: RouteKind.OPEN_APP,
      targetApp: targetAppOf(target.kind),
      uri: target.uri,
      bundleName: target.bundleName !== null ? target.bundleName : undefined,
      abilityName: target.abilityName !== null ? target.abilityName : undefined,
      nativeUri: target.nativeUri !== null ? target.nativeUri : undefined,
      nativeApp: target.bundleName !== null || target.nativeUri !== null,
      label: target.label,
      needsConfirm: false,
      fallbackUrl: target.fallbackUrl,
      contentKind: contentKindOf(target.kind)
    };
  }
  return {
    route: RouteKind.BROWSER,
    targetApp: RouteTargetApp.BROWSER,
    uri: url,
    label: title.length > 0 ? '在浏览器打开' : '打开链接',
    needsConfirm: false,
    fallbackUrl: url,
    contentKind: RouteContentKind.LINK
  };
}

function targetAppOf(kind: LinkAppKind): RouteTargetApp {
  switch (kind) {
    case LinkAppKind.BILIBILI: return RouteTargetApp.BILIBILI;
    case LinkAppKind.HONGGUO: return RouteTargetApp.HONGGUO;
    case LinkAppKind.DOUYIN: return RouteTargetApp.DOUYIN;
    case LinkAppKind.XIAOHONGSHU: return RouteTargetApp.XIAOHONGSHU;
    case LinkAppKind.JD: return RouteTargetApp.JD;
    case LinkAppKind.DIANPING: return RouteTargetApp.DIANPING;
    case LinkAppKind.TAOBAO: return RouteTargetApp.TAOBAO;
    case LinkAppKind.TMALL: return RouteTargetApp.TMALL;
    case LinkAppKind.PINDUODUO: return RouteTargetApp.PINDUODUO;
    case LinkAppKind.MEITUAN: return RouteTargetApp.MEITUAN;
    case LinkAppKind.CTRIP: return RouteTargetApp.CTRIP;
    case LinkAppKind.FLIGGY: return RouteTargetApp.FLIGGY;
    case LinkAppKind.AMAP: return RouteTargetApp.AMAP;
    case LinkAppKind.NETEASE_MUSIC: return RouteTargetApp.NETEASE_MUSIC;
    case LinkAppKind.QQ_MUSIC: return RouteTargetApp.QQ_MUSIC;
    case LinkAppKind.QQ: return RouteTargetApp.QQ;
    case LinkAppKind.WECHAT: return RouteTargetApp.WECHAT;
    case LinkAppKind.YOUKU: return RouteTargetApp.YOUKU;
    case LinkAppKind.ALIPAY: return RouteTargetApp.ALIPAY;
    case LinkAppKind.QUARK: return RouteTargetApp.QUARK;
    case LinkAppKind.WPS: return RouteTargetApp.WPS;
    default: return RouteTargetApp.OTHER_APP;
  }
}

function contentKindOf(kind: LinkAppKind): RouteContentKind {
  switch (kind) {
    case LinkAppKind.TAOBAO: return RouteContentKind.TAOBAO;
    case LinkAppKind.TMALL: return RouteContentKind.TMALL;
    case LinkAppKind.JD: return RouteContentKind.JD;
    default: return RouteContentKind.LINK;
  }
}

export function routeText(value: string, title: string): RouteDecision {
  const text: string = value.trim();
  const otp: string = extractOtpCode(text);
  if (otp.length > 0) {
    return {
      route: RouteKind.COPY_OTP,
      targetApp: RouteTargetApp.CLIPBOARD,
      uri: '',
      label: '复制验证码',
      needsConfirm: false,
      fallbackUrl: '',
      contentKind: RouteContentKind.OTP
    };
  }

  const url: string = extractFirstUrl(text);
  if (url.length > 0) return routeUrl(url, title);

  const knownUrl: string = extractKnownDomainUrl(text);
  if (knownUrl.length > 0) return routeUrl(knownUrl, title);

  const bareUrl: string = extractBareDomainUrl(text);
  if (bareUrl.length > 0) return routeUrl(bareUrl, title);

  const bvid: string = extractBilibiliVideoId(text);
  if (bvid.length > 0) {
    return {
      route: RouteKind.CONTINUE,
      targetApp: RouteTargetApp.BILIBILI,
      uri: bilibiliNativeUri(bvid, text),
      bundleName: HUAWEI_BILIBILI_BUNDLE,
      abilityName: HUAWEI_BILIBILI_ABILITY,
      nativeUri: 'bilibili://',
      nativeApp: true,
      label: '继续观看',
      needsConfirm: false,
      fallbackUrl: `https://www.bilibili.com/video/${bvid}`,
      contentKind: RouteContentKind.BILIBILI
    };
  }

  if (isTaobaoPassword(text)) {
    return {
      route: RouteKind.OPEN_APP,
      targetApp: RouteTargetApp.TAOBAO,
      uri: 'taobao://',
      bundleName: 'com.taobao.taobao4hmos',
      abilityName: 'Taobao_mainAbility',
      nativeUri: 'taobao://',
      nativeApp: true,
      label: '打开淘宝',
      needsConfirm: false,
      fallbackUrl: '',
      contentKind: RouteContentKind.TAOBAO
    };
  }

  const tracking: string = extractTrackingNumber(text);
  if (tracking.length > 0) {
    const trackingUrl: string =
      `https://www.kuaidi100.com/?nu=${encodeURIComponent(tracking)}`;
    return {
      route: RouteKind.TRACK,
      targetApp: RouteTargetApp.BROWSER,
      uri: trackingUrl,
      label: '查询快递',
      needsConfirm: false,
      fallbackUrl: trackingUrl,
      contentKind: RouteContentKind.TRACKING
    };
  }

  const phone: string = normalizePhoneNumber(text);
  if (phone.length > 0) {
    return {
      route: RouteKind.DIAL,
      targetApp: RouteTargetApp.DIALER,
      uri: phone,
      label: '拨打电话',
      needsConfirm: true,
      fallbackUrl: '',
      contentKind: RouteContentKind.PHONE
    };
  }

  if (looksLikeAddress(text)) {
    return {
      route: RouteKind.MAP,
      targetApp: RouteTargetApp.PETAL_MAPS,
      uri: text,
      label: '在地图中搜索',
      needsConfirm: true,
      fallbackUrl: '',
      contentKind: RouteContentKind.ADDRESS
    };
  }

  return {
    route: RouteKind.UNSUPPORTED,
    targetApp: RouteTargetApp.CLIPBOARD,
    uri: '',
    label: '复制文本',
    needsConfirm: false,
    fallbackUrl: '',
    contentKind: RouteContentKind.TEXT
  };
}

export function extractOtpCode(value: string): string {
  const text: string = value.trim();
  if (!/(验证码|校验码|动态码|确认码|安全码|one[-\s]?time|otp|verification\s*code)/i
    .test(text) && !/(^|\s)code(\s|:|：)/i.test(text)) {
    return '';
  }
  const match: RegExpMatchArray | null =
    text.match(/(?:^|[^0-9])([0-9]{4,8})(?![0-9])/);
  return match !== null && match.length > 1 ? match[1] : '';
}

function bilibiliNativeUri(bvid: string, source: string): string {
  const base: string = `bilibili://video/${bvid}`;
  const question: number = source.indexOf('?');
  if (question < 0) return base;
  const raw: string = source.substring(question + 1).split('#')[0];
  const keep: string[] = raw.split('&').filter((part: string): boolean => {
    const key: string = part.split('=')[0];
    return key === 'p' || key === 't' || key === 'start';
  });
  return keep.length > 0 ? `${base}?${keep.join('&')}` : base;
}

export function extractBilibiliVideoId(value: string): string {
  const match: RegExpMatchArray | null =
    value.match(/(?:^|[^0-9A-Za-z])(BV[0-9A-Za-z]{10})(?![0-9A-Za-z])/i);
  if (match !== null && match.length > 1) return match[1];
  const legacy: RegExpMatchArray | null =
    value.match(/(?:^|[^0-9A-Za-z])(av[0-9]{6,20})(?![0-9A-Za-z])/i);
  return legacy !== null && legacy.length > 1 ? legacy[1].toLowerCase() : '';
}

function unwrapBilibiliRedirect(value: string): string {
  let current: string = normalizePublicHttpsUrl(value);
  if (current.length === 0) return '';
  for (let depth: number = 0; depth < 2; depth++) {
    const host: string = hostOf(current);
    if (!isDomain(host, 'bilibili.com') ||
      current.toLowerCase().indexOf('/download_app') < 0) {
      break;
    }
    const match: RegExpMatchArray | null =
      current.match(/[?&]preUrl=([^&#]+)/i);
    if (match === null || match.length < 2) break;
    let nested: string = match[1];
    try {
      nested = decodeURIComponent(nested);
    } catch {
      // Keep the public URL as-is if the wrapper escaped it incorrectly.
    }
    const next: string = normalizePublicHttpsUrl(nested);
    if (next.length === 0 || next === current) break;
    current = next;
  }
  return current;
}

export function normalizePublicHttpsUrl(value: string): string {
  let text: string = value.trim();
  if (text.length === 0) return '';
  if (text.startsWith('http://')) text = `https://${text.substring(7)}`;
  if (!text.startsWith('https://')) return '';
  const rest: string = text.substring(8);
  const slash: number = rest.indexOf('/');
  const authority: string = slash >= 0 ? rest.substring(0, slash) : rest;
  if (authority.length === 0 || authority.indexOf(' ') >= 0) return '';
  // Reject only URL userinfo (https://user@host). An '@' in the path or
  // query (for example ?email=user@example.com) is valid and must survive.
  if (authority.indexOf('@') >= 0) return '';
  let host: string = authority.toLowerCase();
  const colon: number = host.lastIndexOf(':');
  if (colon >= 0) host = host.substring(0, colon);
  if (!isPublicHost(host)) return '';
  return text;
}

function routeFile(item: SharedItem): RouteDecision {
  const contentKind: RouteContentKind = classifyMime(item.mime, item.title);
  let label: string = '下载并分享';
  if (contentKind === RouteContentKind.DOCUMENT) label = '下载并预览';
  if (contentKind === RouteContentKind.IMAGE ||
    contentKind === RouteContentKind.VIDEO) {
    label = '下载并保存';
  }
  return {
    route: RouteKind.SAVE_FILE,
    targetApp: RouteTargetApp.FILES,
    uri: item.value,
    label,
    needsConfirm: true,
    fallbackUrl: '',
    contentKind
  };
}

function classifyMime(mime: string, title: string): RouteContentKind {
  const lowerMime: string = mime.toLowerCase();
  const lowerTitle: string = title.toLowerCase();
  if (lowerMime.startsWith('image/') ||
    /\.(png|jpe?g|gif|webp|heic|heif|bmp)$/i.test(lowerTitle)) {
    return RouteContentKind.IMAGE;
  }
  if (lowerMime.startsWith('video/') ||
    /\.(mp4|mov|m4v|webm|mkv|avi)$/i.test(lowerTitle)) {
    return RouteContentKind.VIDEO;
  }
  if (lowerMime === 'application/pdf' ||
    /(pdf|msword|officedocument|spreadsheet|presentation|csv|ofd|rtf)/i
      .test(lowerMime) ||
    /\.(pdf|docx?|xlsx?|pptx?|csv|ofd|rtf|txt)$/i.test(lowerTitle)) {
    return RouteContentKind.DOCUMENT;
  }
  return RouteContentKind.FILE;
}

function extractFirstUrl(value: string): string {
  const match: RegExpMatchArray | null =
    value.match(/https?:\/\/[^\s"'<>]+/i);
  if (match === null || match.length === 0) return '';
  return match[0].replace(/[.,，。；;：:!！?？)\]}]+$/, '');
}

function extractKnownDomainUrl(value: string): string {
  const match: RegExpMatchArray | null = value.match(
    /(?:https?:\/\/)?(?:[a-z0-9-]+\.)*(?:bilibili\.com|b23\.tv|douyin\.com|xiaohongshu\.com|xhslink\.com|taobao\.com|tmall\.com|tb\.cn|jd\.com|jd\.cn|3\.cn|pinduoduo\.com|yangkeduo\.com|4pn\.cn|meituan\.com|dianping\.com|ctrip\.com|trip\.com|fliggy\.com|bcvbw\.com|alitrip\.com|amap\.com|music\.163\.com|y\.qq\.com|music\.qq\.com|qm\.qq\.com|mp\.weixin\.qq\.com|weixin\.qq\.com|youku\.com|changdunovel\.com|alipay\.com|alipay\.cn|quark\.cn|sm\.cn|wps\.cn|kdocs\.cn)(?:\/[^\s]*)?/i
  );
  if (match === null || match.length === 0) return '';
  let url: string = match[0];
  if (!url.startsWith('http://') && !url.startsWith('https://')) {
    url = `https://${url}`;
  }
  return normalizePublicHttpsUrl(url);
}

function extractBareDomainUrl(value: string): string {
  const match: RegExpMatchArray | null = value.match(
    /(?:^|\s)((?:[a-z0-9-]+\.)+(?:com|cn|net|org|io|co|tv|me|app|dev|info|biz|xyz|top)(?:\/[^\s]*)?)/i
  );
  if (match === null || match.length < 2) return '';
  return normalizePublicHttpsUrl(`https://${match[1]}`);
}

function normalizePhoneNumber(value: string): string {
  const text: string = value.trim();
  const hasContext: boolean =
    /(电话|手机|拨打|联系方式|tel|phone)/i.test(text);
  const compact: string = text.replace(/[\s\-()（）.]/g, '');
  if (/^1[0-9]{10}$/.test(compact)) return compact;
  if (/^0[0-9]{9,11}$/.test(compact)) return compact;
  if (/^(400|800)[0-9]{7}$/.test(compact)) return compact;
  if (/^\+[0-9]{7,15}$/.test(compact)) return compact.substring(1);
  if (hasContext) {
    const digits: string = text.replace(/[^0-9]/g, '');
    if (digits.length >= 7 && digits.length <= 15) return digits;
  }
  return '';
}

function looksLikeAddress(value: string): boolean {
  const text: string = value.trim();
  if (text.length < 8 || /\n/.test(text)) return false;
  const hasContext: boolean =
    /(地址|住址|地点|位置|导航到|去往|送到)/i.test(text);
  const matches: RegExpMatchArray | null =
    text.match(/(省|市|区|县|旗|镇|乡|街道|路|街|大道|巷|弄|号|栋|单元|室|村|小区|大厦|广场)/g);
  return (matches !== null && matches.length >= 2) ||
    (hasContext && text.length >= 10);
}

function extractTrackingNumber(value: string): string {
  const text: string = value.trim().toUpperCase();
  const compact: string = text.replace(/\s+/g, '');
  if (/^(SF|JD|YT|ZTO|STO|YTO|EMS|DPK|DBL)[A-Z0-9]{8,20}$/.test(compact)) {
    return compact;
  }
  const hasContext: boolean = /(快递|物流|运单|单号|tracking)/i.test(value);
  if (hasContext) {
    const match: RegExpMatchArray | null = compact.match(/[A-Z0-9]{8,24}/);
    if (match !== null && match.length > 0 && /[0-9]/.test(match[0])) {
      return match[0];
    }
  }
  return '';
}

function isTaobaoPassword(value: string): boolean {
  const hasPassword: boolean =
    /[￥$][A-Za-z0-9]{7,}[￥$]/.test(value);
  const hasContext: boolean =
    /(淘宝|天猫|taobao|tmall|淘口令)/i.test(value);
  return hasPassword && hasContext;
}

function unsupportedDecision(label: string): RouteDecision {
  return {
    route: RouteKind.UNSUPPORTED,
    targetApp: RouteTargetApp.CLIPBOARD,
    uri: '',
    label,
    needsConfirm: false,
    fallbackUrl: '',
    contentKind: RouteContentKind.UNKNOWN
  };
}

function hostOf(value: string): string {
  const rest: string = value.substring(8);
  const slash: number = rest.indexOf('/');
  const authority: string = slash >= 0 ? rest.substring(0, slash) : rest;
  const colon: number = authority.lastIndexOf(':');
  return (colon >= 0 ? authority.substring(0, colon) : authority).toLowerCase();
}

function isDomain(host: string, domain: string): boolean {
  return host === domain || host.endsWith(`.${domain}`);
}

function isPublicHost(host: string): boolean {
  if (host.length === 0 || host === 'localhost' || host.endsWith('.local')) {
    return false;
  }
  if (host === '127.0.0.1' || host === '0.0.0.0' || host === '::1') return false;
  if (/^10\./.test(host) || /^192\.168\./.test(host) ||
    /^172\.(1[6-9]|2[0-9]|3[0-1])\./.test(host)) {
    return false;
  }
  return host.indexOf('.') > 0;
}

function trimText(value: string | undefined): string {
  return typeof value === 'string' ? value.trim() : '';
}

function numberValue(value: number | string | undefined, fallback: number): number {
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  if (typeof value === 'string' && value.trim().length > 0) {
    const parsed: number = Number(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return fallback;
}
