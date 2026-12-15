import {
  SharedItem,
  SharedItemKind,
  SharedItemWire,
  normalizePublicHttpsUrl,
  parseSharedItem
} from './ContentRouter';

export const CONTINUITY_SCHEMA_VERSION: number = 1;
export const CONTINUITY_DEFAULT_TTL_MS: number = 10 * 60 * 1000;

export enum ContinuitySource {
  NONE = 'none',
  DIRECT = 'direct',
  RELAY = 'relay'
}

export enum ContinuityViewState {
  IDLE = 'idle',
  LOADING = 'loading',
  READY = 'ready',
  SUCCESS = 'success',
  EMPTY = 'empty',
  EXPIRED = 'expired',
  OFFLINE = 'offline',
  ERROR = 'error',
  FALLBACK = 'fallback',
  COPY_REQUIRED = 'copy_required'
}

export interface ContinuityRecordV1 {
  schemaVersion: number;
  id: string;
  appId: string;
  contentId: string;
  canonicalUrl: string;
  title: string;
  positionMs: number | null;
  sourceDeviceId: string;
  targetDeviceId: string;
  createdAt: number;
  expiresAt: number;
  nonce: string;
  signature: string;
  sharedItem: SharedItem | null;
}

export interface ContinuityItem {
  record: ContinuityRecordV1;
  cursor: number;
  source: ContinuitySource;
  epoch: number;
}

export interface ContinuityWireRecord {
  schemaVersion?: number;
  id?: string;
  appId?: string;
  contentId?: string;
  canonicalUrl?: string;
  title?: string;
  positionMs?: number | null;
  sourceDeviceId?: string;
  targetDeviceId?: string;
  createdAt?: number;
  expiresAt?: number;
  nonce?: string;
  signature?: string;
  cursor?: number | string;
  record?: ContinuityWireRecord;
  sharedItem?: SharedItemWire;
  /** Submission wrappers carry the raw item at the top level. */
  item?: SharedItemWire;
}

export interface ContinuityWireEvent extends ContinuityWireRecord {
  record?: ContinuityWireRecord;
}

export interface ContinuityInboxResponse {
  ok?: boolean;
  epoch?: number | string;
  events?: ContinuityWireEvent[];
  nextCursor?: number | string;
  error?: string;
}

export function continuityNumber(
  value: number | string | undefined,
  fallback: number
): number {
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  if (typeof value === 'string' && value.trim().length > 0) {
    const parsed: number = Number(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return fallback;
}

export function continuityText(value: string | undefined): string {
  return typeof value === 'string' ? value.trim() : '';
}

export function extractBilibiliVideoId(value: string): string {
  const match: RegExpMatchArray | null =
    value.match(/(BV[0-9A-Za-z]{10})(?:[/?#]|$)/);
  return match !== null && match.length > 1 ? match[1] : '';
}

/** 分享链接若自带 t=秒/start=秒，优先作为续播位置。 */
export function positionMsFromUrl(value: string): number | null {
  if (typeof value !== 'string' || value.length === 0) return null;
  const match: RegExpMatchArray | null =
    value.match(/[?&#](?:t|start)=(\d{1,7})(?:[&#]|$)/i);
  if (match === null || match.length < 2) return null;
  const seconds: number = Number(match[1]);
  if (!Number.isFinite(seconds) || seconds <= 0) return null;
  return Math.round(seconds * 1000);
}

export function isPublicHttpsUrl(value: string): boolean {
  const text: string = value.trim();
  if (!text.startsWith('https://')) return false;
  const rest: string = text.substring(8);
  const slash: number = rest.indexOf('/');
  const authority: string = slash >= 0 ? rest.substring(0, slash) : rest;
  if (authority.length === 0 || authority.indexOf(' ') >= 0) return false;
  // Only the authority may contain userinfo; '@' is legal in path/query.
  if (authority.indexOf('@') >= 0) return false;
  const hostPort: string = authority.toLowerCase();
  let host: string = hostPort;
  const colon: number = hostPort.lastIndexOf(':');
  if (colon >= 0) host = hostPort.substring(0, colon);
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

export function continuityCursorOf(
  event: ContinuityWireEvent,
  fallback: number
): number {
  return continuityNumber(event.cursor, fallback);
}

export function continuityRecordFromWire(
  event: ContinuityWireEvent,
  targetDeviceId: string
): ContinuityRecordV1 | null {
  const wire: ContinuityWireRecord =
    event.record !== undefined && event.record !== null ? event.record : event;
  const eventSharedItem: SharedItem | null =
    parseSharedItem(event.sharedItem ?? event.item, targetDeviceId);
  const wireSharedItem: SharedItem | null =
    parseSharedItem(wire.sharedItem, targetDeviceId);
  const sharedItem: SharedItem | null =
    wireSharedItem !== null ? wireSharedItem : eventSharedItem;
  if (continuityNumber(
    wire.schemaVersion,
    sharedItem !== null ? CONTINUITY_SCHEMA_VERSION : 0
  ) !== CONTINUITY_SCHEMA_VERSION) {
    return null;
  }

  let id: string = continuityText(wire.id);
  if (id.length === 0 && sharedItem !== null) id = sharedItem.id;
  let appId: string = continuityText(wire.appId).toLowerCase();
  if (appId.length === 0 && sharedItem !== null) {
    appId = sharedItem.sourceApp.toLowerCase().indexOf('bilibili') >= 0
      ? 'bilibili'
      : 'web';
  }
  if (id.length === 0 || id.length > 160) return null;
  if (sharedItem === null && appId !== 'bilibili' && appId !== 'web') return null;
  if (appId.length === 0) appId = 'web';

  let target: string = continuityText(wire.targetDeviceId);
  if (target.length === 0 && sharedItem !== null) target = sharedItem.targetDeviceId;
  if (target.length > 0 && targetDeviceId.length > 0 && target !== targetDeviceId) {
    return null;
  }

  const createdAt: number = continuityNumber(
    wire.createdAt,
    sharedItem !== null ? sharedItem.createdAt : 0
  );
  if (createdAt <= 0) return null;
  let expiresAt: number = continuityNumber(wire.expiresAt, 0);
  if (expiresAt <= 0) expiresAt = createdAt + CONTINUITY_DEFAULT_TTL_MS;

  let canonicalUrl: string = continuityText(wire.canonicalUrl);
  let contentId: string = continuityText(wire.contentId);
  if (sharedItem !== null && sharedItem.kind === SharedItemKind.URL) {
    const sharedUrl: string = normalizePublicHttpsUrl(sharedItem.value);
    if (sharedUrl.length > 0) canonicalUrl = sharedUrl;
  }
  let bvid: string = extractBilibiliVideoId(contentId);
  if (bvid.length === 0) bvid = extractBilibiliVideoId(canonicalUrl);
  if (bvid.length === 0 && sharedItem !== null) {
    bvid = extractBilibiliVideoId(sharedItem.value);
  }
  if (bvid.length > 0) contentId = bvid;
  if (!isPublicHttpsUrl(canonicalUrl) && bvid.length > 0) {
    canonicalUrl = `https://www.bilibili.com/video/${bvid}`;
  }
  if (!isPublicHttpsUrl(canonicalUrl)) {
    if (sharedItem === null) return null;
    canonicalUrl = '';
  }

  let title: string = continuityText(wire.title);
  if (title.length === 0 && sharedItem !== null) title = sharedItem.title;
  if (title.length === 0) {
    if (sharedItem !== null && sharedItem.kind === SharedItemKind.FILE) {
      title = '文件';
    } else {
      title = appId === 'bilibili' ? 'B 站视频' : '网页内容';
    }
  }
  if (title.length > 200) title = title.substring(0, 200);

  let positionMs: number | null =
    wire.positionMs === undefined ? null : wire.positionMs;
  if (positionMs === null || positionMs <= 0) {
    const urlPosition: number | null = positionMsFromUrl(canonicalUrl);
    if (urlPosition !== null) {
      positionMs = urlPosition;
    } else if (sharedItem !== null) {
      positionMs = positionMsFromUrl(sharedItem.value);
    }
  }

  return {
    schemaVersion: CONTINUITY_SCHEMA_VERSION,
    id,
    appId,
    contentId,
    canonicalUrl,
    title,
    positionMs,
    sourceDeviceId: continuityText(wire.sourceDeviceId).length > 0
      ? continuityText(wire.sourceDeviceId)
      : (sharedItem !== null ? sharedItem.sourceDeviceId : ''),
    targetDeviceId: target,
    createdAt,
    expiresAt,
    nonce: continuityText(wire.nonce),
    signature: continuityText(wire.signature),
    sharedItem
  };
}

export function isContinuityExpired(
  record: ContinuityRecordV1,
  now: number
): boolean {
  return record.expiresAt > 0 && record.expiresAt <= now;
}

export function relativeContinuityTime(createdAt: number, now: number): string {
  const elapsed: number = Math.max(0, now - createdAt);
  const minutes: number = Math.floor(elapsed / 60000);
  if (minutes < 1) return '刚刚';
  if (minutes < 60) return `${minutes} 分钟前`;
  const hours: number = Math.floor(minutes / 60);
  if (hours < 24) return `${hours} 小时前`;
  const date: Date = new Date(createdAt);
  return `${date.getMonth() + 1} 月 ${date.getDate()} 日 ` +
    `${twoDigits(date.getHours())}:${twoDigits(date.getMinutes())}`;
}

function twoDigits(value: number): string {
  return value < 10 ? `0${value}` : `${value}`;
}
