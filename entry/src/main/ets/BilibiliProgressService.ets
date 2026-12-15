import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';

const PREF_NAME: string = 'blelive_bilibili';
const KEY_COOKIE: string = 'bilibiliCookie';
const HISTORY_URL: string =
  'https://api.bilibili.com/x/web-interface/history/cursor?ps=50&type=archive';

interface BilibiliHistoryEntry {
  bvid?: string;
  progress?: number | string;
}

interface BilibiliHistoryItem {
  progress?: number | string;
  history?: BilibiliHistoryEntry;
}

interface BilibiliHistoryData {
  list?: BilibiliHistoryItem[];
}

interface BilibiliHistoryResponse {
  code?: number | string;
  data?: BilibiliHistoryData;
}

function bilibiliNumber(
  value: number | string | undefined | null
): number | null {
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  if (typeof value === 'string' && value.trim().length > 0) {
    const parsed: number = Number(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return null;
}

function historyApiCode(json: string): number | null {
  try {
    const root: BilibiliHistoryResponse =
      JSON.parse(json) as BilibiliHistoryResponse;
    if (root === null || typeof root !== 'object') return null;
    return bilibiliNumber(root.code);
  } catch (error) {
    return null;
  }
}

/**
 * 解析 B 站官方 history/cursor 响应，返回该 BV 的观看进度（毫秒）。
 * 任何异常结构都返回 null，由调用方降级为从头播放。
 */
export function parseBilibiliHistory(
  json: string,
  bvid: string
): number | null {
  if (typeof json !== 'string' || json.length === 0) return null;
  if (typeof bvid !== 'string' || bvid.trim().length === 0) return null;

  let root: BilibiliHistoryResponse;
  try {
    root = JSON.parse(json) as BilibiliHistoryResponse;
  } catch (error) {
    return null;
  }
  if (root === null || typeof root !== 'object') return null;
  if (bilibiliNumber(root.code) !== 0) return null;

  const data: BilibiliHistoryData | undefined = root.data;
  if (data === undefined || data === null) return null;
  const list: BilibiliHistoryItem[] | undefined = data.list;
  if (list === undefined || !Array.isArray(list)) return null;

  const wanted: string = bvid.trim();
  for (let i = 0; i < list.length; i++) {
    const item: BilibiliHistoryItem = list[i];
    if (item === null || item === undefined) continue;
    const history: BilibiliHistoryEntry | undefined = item.history;
    if (history === undefined || history === null) continue;
    if (history.bvid !== wanted) continue;

    const itemProgress: number | null = bilibiliNumber(item.progress);
    const historyProgress: number | null = bilibiliNumber(history.progress);
    const seconds: number | null =
      itemProgress !== null ? itemProgress : historyProgress;
    if (seconds === null || seconds < 0) return null;
    return Math.round(seconds * 1000);
  }
  return null;
}

function isBilibiliVideoPath(path: string): boolean {
  let candidate: string = '';
  const webPrefix: string = 'https://www.bilibili.com/video/';
  const schemePrefix: string = 'bilibili://video/';
  if (path.startsWith(webPrefix)) {
    candidate = path.substring(webPrefix.length);
  } else if (path.startsWith(schemePrefix)) {
    candidate = path.substring(schemePrefix.length);
  } else {
    return false;
  }
  const slash: number = candidate.indexOf('/');
  if (slash >= 0) candidate = candidate.substring(0, slash);
  return /^BV[0-9A-Za-z]+$/.test(candidate);
}

function mergeTimeQuery(query: string, seconds: number): string {
  const parts: string[] = query.length > 0 ? query.split('&') : [];
  const kept: string[] = [];
  let replaced: boolean = false;
  for (let i = 0; i < parts.length; i++) {
    const part: string = parts[i];
    if (part.length === 0) continue;
    if (part === 't' || part.startsWith('t=')) {
      if (!replaced) {
        kept.push('t=' + seconds);
        replaced = true;
      }
      continue;
    }
    kept.push(part);
  }
  if (!replaced) kept.push('t=' + seconds);
  return kept.join('&');
}

/**
 * 给 B 站视频链接追加 t=秒。只处理官方 https 视频页与 bilibili scheme，
 * 其他 URL 或非正进度原样返回。
 */
export function applyResumePosition(uri: string, positionMs: number): string {
  if (typeof uri !== 'string' || uri.length === 0) return uri;
  if (typeof positionMs !== 'number' || !Number.isFinite(positionMs)) return uri;
  if (positionMs <= 0) return uri;

  const seconds: number = Math.floor(positionMs / 1000);
  if (seconds <= 0) return uri;

  const hashIndex: number = uri.indexOf('#');
  const fragment: string =
    hashIndex >= 0 ? uri.substring(hashIndex) : '';
  const withoutFragment: string =
    hashIndex >= 0 ? uri.substring(0, hashIndex) : uri;
  const queryIndex: number = withoutFragment.indexOf('?');
  const path: string =
    queryIndex >= 0 ? withoutFragment.substring(0, queryIndex) : withoutFragment;
  if (!isBilibiliVideoPath(path)) return uri;

  const query: string =
    queryIndex >= 0 ? withoutFragment.substring(queryIndex + 1) : '';
  return path + '?' + mergeTimeQuery(query, seconds) + fragment;
}

function extractSessData(cookieHeader: string): string {
  if (typeof cookieHeader !== 'string' || cookieHeader.length === 0) return '';
  const parts: string[] = cookieHeader.split(';');
  for (let i = 0; i < parts.length; i++) {
    const pair: string = parts[i].trim();
    const equals: number = pair.indexOf('=');
    if (equals <= 0) continue;
    if (pair.substring(0, equals).trim() !== 'SESSDATA') continue;
    let value: string = pair.substring(equals + 1).trim();
    if (value.startsWith('"') && value.endsWith('"') && value.length >= 2) {
      value = value.substring(1, value.length - 1);
    }
    return value;
  }
  return '';
}

function normalizeStoredCookie(raw: string): string {
  if (typeof raw !== 'string') return '';
  const trimmed: string = raw.trim();
  if (trimmed.length === 0) return '';
  if (trimmed.indexOf('SESSDATA=') >= 0) return extractSessData(trimmed);
  if (trimmed.startsWith('"') && trimmed.endsWith('"') &&
    trimmed.length >= 2) {
    return trimmed.substring(1, trimmed.length - 1);
  }
  return trimmed;
}

export class BilibiliProgressService {
  private static instance: BilibiliProgressService =
    new BilibiliProgressService();

  static get shared(): BilibiliProgressService {
    return BilibiliProgressService.instance;
  }

  /** 最近一次失败原因，供页面做“从头播放”降级提示。 */
  lastError: string = '';

  private context: common.Context | null = null;

  /**
   * 绑定 Ability 上下文。页面可在使用前调用；未调用时服务会尝试
   * 通过 getContext() 懒取当前界面上下文。
   */
  init(context: common.Context): void {
    this.context = context;
  }

  async hasLogin(): Promise<boolean> {
    const cookie: string = await this.loadCookie();
    return cookie.length > 0;
  }

  async clearLogin(): Promise<void> {
    this.lastError = '';
    const context: common.Context | null = this.ensureContext();
    if (context === null) return;
    try {
      const store: preferences.Preferences =
        await preferences.getPreferences(context, PREF_NAME);
      await store.delete(KEY_COOKIE);
      await store.flush();
    } catch (error) {
      this.lastError = '清除 B 站登录态失败：' + (error as Error).message;
    }
  }

  /**
   * 从 WebView 的 Cookie 头里提取 SESSDATA 并保存到 preferences。
   * 只保存登录票据，不保存账号密码。
   */
  async saveCookieFromWeb(cookieHeader: string): Promise<boolean> {
    const sessdata: string = extractSessData(cookieHeader);
    if (sessdata.length === 0) {
      this.lastError = '网页里没有找到 SESSDATA，请先完成登录';
      return false;
    }
    const context: common.Context | null = this.ensureContext();
    if (context === null) {
      this.lastError = '应用上下文不可用';
      return false;
    }
    try {
      const store: preferences.Preferences =
        await preferences.getPreferences(context, PREF_NAME);
      await store.put(KEY_COOKIE, sessdata);
      await store.flush();
      this.lastError = '';
      return true;
    } catch (error) {
      this.lastError = '保存 B 站登录态失败：' + (error as Error).message;
      return false;
    }
  }

  /**
   * 读取用户自己的 B 站官方观看历史，返回该 BV 的 progress（毫秒）。
   * 未登录、接口失败或无匹配时返回 null，调用方从头播放。
   */
  async resolvePositionMs(bvid: string): Promise<number | null> {
    if (typeof bvid !== 'string' || bvid.trim().length === 0) return null;

    const cookie: string = await this.loadCookie();
    if (cookie.length === 0) {
      if (this.lastError.length === 0) {
        this.lastError = '未登录 B 站账号，按从头播放处理';
      }
      return null;
    }

    let body: string = '';
    try {
      body = await this.requestHistory(cookie);
    } catch (error) {
      this.lastError = '查询 B 站历史失败，按从头播放处理：' +
        (error as Error).message;
      return null;
    }

    const positionMs: number | null =
      parseBilibiliHistory(body, bvid.trim());
    if (positionMs !== null) {
      this.lastError = '';
      return positionMs;
    }

    const code: number | null = historyApiCode(body);
    if (code === -101) {
      this.lastError = 'B 站登录已失效，请重新登录后按从头播放处理';
    } else if (code !== null && code !== 0) {
      this.lastError = 'B 站历史接口返回错误（' + code + '），按从头播放处理';
    } else {
      this.lastError = '没有在这台账号的 B 站历史中找到该视频，按从头播放处理';
    }
    return null;
  }

  private ensureContext(): common.Context | null {
    if (this.context !== null) return this.context;
    try {
      this.context = getContext() as common.Context;
    } catch (error) {
      this.context = null;
    }
    return this.context;
  }

  private async loadCookie(): Promise<string> {
    const context: common.Context | null = this.ensureContext();
    if (context === null) return '';
    try {
      const store: preferences.Preferences =
        await preferences.getPreferences(context, PREF_NAME);
      const raw: string = await store.get(KEY_COOKIE, '') as string;
      return normalizeStoredCookie(raw);
    } catch (error) {
      this.lastError = '读取 B 站登录态失败：' + (error as Error).message;
      return '';
    }
  }

  private requestHistory(cookie: string): Promise<string> {
    return new Promise((resolve, reject) => {
      const req: http.HttpRequest = http.createHttp();
      const header: Record<string, string> = {
        'Accept': 'application/json',
        'Cookie': 'SESSDATA=' + cookie,
        'Referer': 'https://www.bilibili.com/',
        'User-Agent': 'Mozilla/5.0 (Linux; HarmonyOS) BLELive/1.0'
      };
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header,
        readTimeout: 8000,
        connectTimeout: 5000
      };
      req.request(HISTORY_URL, options)
        .then((response: http.HttpResponse) => {
          const text: string =
            typeof response.result === 'string' ? response.result : '';
          if (response.responseCode >= 200 && response.responseCode < 300) {
            resolve(text);
          } else {
            reject(new Error('HTTP ' + response.responseCode));
          }
        })
        .catch((error: Error) => reject(error))
        .finally(() => req.destroy());
    });
  }
}
