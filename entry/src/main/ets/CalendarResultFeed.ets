export interface CalendarResult {
  type: string;
  requestId: number;
  status: string;
  detail: string;
  receivedAt: number;
}

interface RawCalendarResult {
  type?: string;
  requestId?: number;
  status?: string;
  detail?: string;
}

/**
 * BLE 0x20 控制帧里的 calendar.result 收件箱。
 *
 * iPhone 写入 EventKit 后先回 0x31 ACK，再发一条
 * {"type":"calendar.result","requestId":N,"status":"success|failed","detail":"..."}。
 * 这里只保存最近结果和监听器，页面按 requestId 匹配自己的请求。
 */
export class CalendarResultFeed {
  private static instance: CalendarResultFeed = new CalendarResultFeed();

  static shared(): CalendarResultFeed {
    return CalendarResultFeed.instance;
  }

  lastResult: CalendarResult | null = null;
  private readonly recent: Map<number, CalendarResult> =
    new Map<number, CalendarResult>();
  private recentOrder: number[] = [];
  private listeners: Array<(result: CalendarResult) => void> = [];

  addListener(listener: (result: CalendarResult) => void): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  removeListener(listener: (result: CalendarResult) => void): void {
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  /**
   * BLE 接入层入口。返回 false 表示不是 calendar.result 或字段非法。
   */
  ingestControlFrame(rawJson: string): boolean {
    if (rawJson.length === 0) return false;
    let raw: RawCalendarResult;
    try {
      raw = JSON.parse(rawJson) as RawCalendarResult;
    } catch {
      return false;
    }
    if (raw.type !== 'calendar.result') return false;
    const rawRequestId: number =
      raw.requestId !== undefined ? raw.requestId : 0;
    if (!Number.isFinite(rawRequestId) || rawRequestId <= 0) return false;
    const requestId: number = Math.floor(rawRequestId);
    const status: string = raw.status !== undefined ? raw.status : '';
    if (status !== 'success' && status !== 'failed') return false;
    let detail: string = raw.detail !== undefined ? raw.detail : '';
    detail = detail.trim();
    if (detail.length > 300) {
      detail = detail.substring(0, 300);
    }
    const result: CalendarResult = {
      type: 'calendar.result',
      requestId: requestId,
      status: status,
      detail: detail,
      receivedAt: Date.now()
    };
    this.lastResult = result;
    if (!this.recent.has(requestId)) {
      this.recentOrder.push(requestId);
    }
    this.recent.set(requestId, result);
    while (this.recentOrder.length > 32) {
      const oldest: number | undefined = this.recentOrder.shift();
      if (oldest !== undefined) {
        this.recent.delete(oldest);
      }
    }

    const listeners: Array<(result: CalendarResult) => void> =
      this.listeners.slice();
    for (let i = 0; i < listeners.length; i += 1) {
      try {
        listeners[i](result);
      } catch {
        // 单个页面监听器异常不能影响其它监听器。
      }
    }
    return true;
  }

  resultFor(requestId: number): CalendarResult | null {
    const found: CalendarResult | undefined = this.recent.get(requestId);
    return found !== undefined ? found : null;
  }
}
