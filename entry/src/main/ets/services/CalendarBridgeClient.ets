import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';

/**
 * 华为手机 → iPhone「星河桥」日程同步客户端。
 *
 * 链路：华为端通过局域网 HTTP 把一条日程 POST 到 iPhone 的 18084 端口，
 * iPhone 那侧用 EventKit 写进本机日历（见 XingheBridge/CalendarBridgeServer.swift）。
 *
 * 接口约定（与 iPhone 端一致）：
 *   POST http://<iPhone-IP>:18084/v1/calendar/event
 *   Content-Type: application/json
 *   body: { title, start, end, notes?, location?, calendarName?, uid?, reminderMinutes?, recurrence? }
 *   成功返回 { ok: true, message, eventIdentifier }
 *
 *   reminderMinutes: 提前多少分钟提醒（数字，0 或省略表示不提醒）→ iOS event.alarms
 *   recurrence: 重复规则英文枚举 daily/weekly/biweekly/monthly/yearly（省略表示不重复）→ iOS EKRecurrenceRule
 *
 *   GET http://<iPhone-IP>:18084/v1/calendar/ping   健康检查
 *   GET http://<iPhone-IP>:18084/v1/calendar/auth   查询日历权限状态
 */

/** 发给 iPhone 的日程 payload（显式接口，ArkTS 要求对象字面量必须有声明类型）。 */
export interface CalendarEventPayload {
  title: string;
  /** ISO8601 时间戳，例如 2026-12-15T18:00:00+08:00 */
  start: string;
  end: string;
  notes?: string;
  location?: string;
  calendarName?: string;
  uid?: string;
  /** 提前多少分钟提醒；0 或不传表示不提醒。对应 iOS event.alarms。 */
  reminderMinutes?: number;
  /** 重复规则英文枚举：daily / weekly / biweekly / monthly / yearly；不传表示不重复。 */
  recurrence?: string;
}

/** 从 iPhone 拉回来的一条日程。 */
export interface NearFieldEvent {
  uid: string;
  title: string;
  start: string;
  end: string;
  location: string;
  notes: string;
  calendar: string;
  /** 提前多少分钟提醒；0 表示无提醒。 */
  reminderMinutes: number;
  /** 重复规则英文枚举；空字符串表示不重复。 */
  recurrence: string;
}

export interface NearFieldReadResult {
  ok: boolean;
  code: number;
  message: string;
  events: NearFieldEvent[];
}

export interface CalendarSendResult {
  ok: boolean;
  code: number;
  message: string;
  eventIdentifier?: string;
}

/** 一条待发送日程（构造 payload 用）。 */
export class PendingCalendarEvent {
  title: string = '';
  start: string = '';
  end: string = '';
  notes: string = '';
  location: string = '';
  calendarName: string = '';
  uid: string = '';
  reminderMinutes: number = 0;
  recurrence: string = '';
}

interface HttpHeader {
  'Content-Type': string;
}

const PORT = 18084;
const EVENT_PATH = '/v1/calendar/event';
const UPDATE_PATH = '/v1/calendar/event/update';
const DELETE_PATH = '/v1/calendar/event/delete';
const PING_PATH = '/v1/calendar/ping';
const EVENTS_PATH = '/v1/calendar/events';
// 与 iOS 侧的 token 一致；iPhone 18084 会校验 ?t=token，不带就 401 unauthorized。
const CALENDAR_TOKEN = 'xhbr2026';

/** 删除请求体：只需要 uid。 */
interface DeleteRequest {
  uid: string;
}

export class CalendarBridgeClient {
  /**
   * 把一条日程发给 iPhone。ip 可以是 "192.168.1.20" 或完整的 "http://192.168.1.20:18084"。
   */
  async sendEvent(ip: string, event: CalendarEventPayload): Promise<CalendarSendResult> {
    const url = this.buildUrl(ip, EVENT_PATH);
    const request = http.createHttp();
    try {
      const response = await request.request(url, {
        method: http.RequestMethod.POST,
        header: { 'Content-Type': 'application/json' } as HttpHeader,
        extraData: JSON.stringify(event),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000,
        readTimeout: 8000,
      });
      const bodyText: string = typeof response.result === 'string'
        ? response.result
        : JSON.stringify(response.result);
      return this.parseResult(response.responseCode, bodyText);
    } catch (e) {
      const err = e as BusinessError;
      const code: number = err && err.code !== undefined ? err.code : -1;
      const msg: string = err && err.message ? err.message : String(e);
      return {
        ok: false,
        code: code,
        message: '请求失败：' + msg,
      };
    } finally {
      request.destroy();
    }
  }

  /**
   * 按 uid 修改一条日程。event 需带 uid（读取列表回传的 eventIdentifier）。
   */
  async updateEvent(ip: string, event: CalendarEventPayload): Promise<CalendarSendResult> {
    const url = this.buildUrl(ip, UPDATE_PATH);
    const request = http.createHttp();
    try {
      const response = await request.request(url, {
        method: http.RequestMethod.POST,
        header: { 'Content-Type': 'application/json' } as HttpHeader,
        extraData: JSON.stringify(event),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000,
        readTimeout: 8000,
      });
      const bodyText: string = typeof response.result === 'string'
        ? response.result
        : JSON.stringify(response.result);
      return this.parseResult(response.responseCode, bodyText);
    } catch (e) {
      const err = e as BusinessError;
      const code: number = err && err.code !== undefined ? err.code : -1;
      const msg: string = err && err.message ? err.message : String(e);
      return { ok: false, code: code, message: '请求失败：' + msg };
    } finally {
      request.destroy();
    }
  }

  /**
   * 按 uid 删除一条日程。
   */
  async deleteEvent(ip: string, uid: string): Promise<CalendarSendResult> {
    const url = this.buildUrl(ip, DELETE_PATH);
    const request = http.createHttp();
    try {
      const body: DeleteRequest = { uid: uid };
      const response = await request.request(url, {
        method: http.RequestMethod.POST,
        header: { 'Content-Type': 'application/json' } as HttpHeader,
        extraData: JSON.stringify(body),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 8000,
        readTimeout: 8000,
      });
      const bodyText: string = typeof response.result === 'string'
        ? response.result
        : JSON.stringify(response.result);
      return this.parseResult(response.responseCode, bodyText);
    } catch (e) {
      const err = e as BusinessError;
      const code: number = err && err.code !== undefined ? err.code : -1;
      const msg: string = err && err.message ? err.message : String(e);
      return { ok: false, code: code, message: '请求失败：' + msg };
    } finally {
      request.destroy();
    }
  }

  /**
   * 健康检查：确认 iPhone 18084 服务可达。
   */
  async ping(ip: string): Promise<boolean> {
    const url = this.buildUrl(ip, PING_PATH);
    const request = http.createHttp();
    try {
      const response = await request.request(url, {
        method: http.RequestMethod.GET,
        connectTimeout: 5000,
        readTimeout: 5000,
        expectDataType: http.HttpDataType.STRING,
      });
      return response.responseCode === 200;
    } catch (e) {
      return false;
    } finally {
      request.destroy();
    }
  }

  /**
   * 拉取 iPhone 本机日历在时间范围内的日程。
   * fromISO / toISO 用 ISO8601（如 2026-12-15T00:00:00+08:00）。
   */
  async fetchEvents(ip: string, fromISO: string, toISO: string): Promise<NearFieldReadResult> {
    const q = '?from=' + encodeURIComponent(fromISO) + '&to=' + encodeURIComponent(toISO);
    // path 自带 query，buildUrl 会用 & 追加 t=token。
    const url = this.buildUrl(ip, EVENTS_PATH + q);
    const request = http.createHttp();
    try {
      const response = await request.request(url, {
        method: http.RequestMethod.GET,
        connectTimeout: 8000,
        readTimeout: 8000,
        expectDataType: http.HttpDataType.STRING,
      });
      const bodyText: string = typeof response.result === 'string'
        ? response.result
        : JSON.stringify(response.result);
      return this.parseReadResult(response.responseCode, bodyText);
    } catch (e) {
      const err = e as BusinessError;
      const code: number = err && err.code !== undefined ? err.code : -1;
      const msg: string = err && err.message ? err.message : String(e);
      return { ok: false, code: code, message: '请求失败：' + msg, events: [] };
    } finally {
      request.destroy();
    }
  }

  private parseReadResult(code: number, bodyText: string): NearFieldReadResult {
    try {
      const obj = JSON.parse(bodyText) as Record<string, Object>;
      const ok = obj['ok'] === true;
      const message = typeof obj['message'] === 'string' ? obj['message'] as string : bodyText;
      const events: NearFieldEvent[] = [];
      const raw = obj['events'];
      if (Array.isArray(raw)) {
        const arr = raw as NearFieldEvent[];
        for (const ev of arr) {
          events.push(ev);
        }
      }
      return { ok: ok, code: code, message: message, events: events };
    } catch (e) {
      return { ok: code >= 200 && code < 300, code: code, message: bodyText, events: [] };
    }
  }

  /** 把用户输入的 IP / 完整 URL 归一化成可直接请求的 URL。 */
  private buildUrl(ipOrUrl: string, path: string): string {
    let base = ipOrUrl.trim();
    if (!base.startsWith('http://') && !base.startsWith('https://')) {
      base = 'http://' + base;
    }
    // 若已包含端口则不再补
    const withoutScheme = base.replace(/^https?:\/\//, '');
    const hasPort = withoutScheme.indexOf(':') >= 0;
    if (!hasPort) {
      base = base.replace(/\/$/, '') + ':' + PORT;
    }
    // iPhone 18084 会校验 ?t=token，不带就 401 unauthorized；统一拼上。
    const sep = path.indexOf('?') >= 0 ? '&' : '?';
    return base.replace(/\/$/, '') + path + sep + 't=' + CALENDAR_TOKEN;
  }

  private parseResult(code: number, bodyText: string): CalendarSendResult {
    try {
      const obj = JSON.parse(bodyText) as CalendarSendResult;
      const ok = obj.ok === true;
      const message = typeof obj.message === 'string' ? obj.message : bodyText;
      const ident = typeof obj.eventIdentifier === 'string' ? obj.eventIdentifier : undefined;
      return { ok: ok, code: code, message: message, eventIdentifier: ident };
    } catch (e) {
      return { ok: code >= 200 && code < 300, code: code, message: bodyText };
    }
  }

  /**
   * 把 Date 格式化成 ISO8601 本地时间字符串（带 +08:00 偏移），华为端可直接用。
   */
  static toISOStringLocal(date: Date): string {
    const pad = (n: number): string => (n < 10 ? '0' : '') + n;
    const offsetMinutes = -date.getTimezoneOffset();
    const sign = offsetMinutes >= 0 ? '+' : '-';
    const abs = Math.abs(offsetMinutes);
    const offsetHours = Math.floor(abs / 60);
    const offsetMins = abs % 60;
    const offset = sign + pad(offsetHours) + ':' + pad(offsetMins);
    return date.getFullYear() + '-' + pad(date.getMonth() + 1) + '-' + pad(date.getDate()) +
      'T' + pad(date.getHours()) + ':' + pad(date.getMinutes()) + ':' + pad(date.getSeconds()) + offset;
  }
}
