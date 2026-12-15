import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  BleCalendarCommand,
  BleLinkService,
  CalendarCommandAck
} from './BleLinkService';
import {
  CalendarParseResult,
  calendarTargetLabel
} from './CalendarCommandParser';
import { CalendarResult, CalendarResultFeed } from './CalendarResultFeed';

const DOMAIN: number = 0x000B;
const TAG: string = 'XHBR-CALENDAR';

/**
 * 日程发送状态机。
 *
 * 只在用户点发送时占用 BLE 链路，没有长驻模块；未连接时不伪报成功，
 * 4 秒内没有 0x31 显示“未收到 iPhone 确认”，并用同一 requestId 重发。
 */
export class CalendarCommandService {
  private static instance: CalendarCommandService = new CalendarCommandService();

  static get shared(): CalendarCommandService {
    return CalendarCommandService.instance;
  }

  status: string = '未发送';
  lastError: string = '';
  lastRequestId: number = 0;
  lastAck: boolean = false;
  lastResult: CalendarResult | null = null;
  sending: boolean = false;

  private lastCommand: BleCalendarCommand | null = null;
  private lastTarget: number = 0;
  private resultListener: (result: CalendarResult) => void =
    (result: CalendarResult): void => {
      this.applyResult(result);
    };

  private constructor() {
    CalendarResultFeed.shared().addListener(this.resultListener);
  }

  canResend(): boolean {
    return !this.sending && this.lastCommand !== null && this.lastRequestId > 0;
  }

  async send(parse: CalendarParseResult): Promise<boolean> {
    return this.transmit(this.toCommand(parse), parse.target, 0);
  }

  /** 重发上次请求，复用 requestId，避免 iPhone 重复建条目。 */
  async resend(): Promise<boolean> {
    const command: BleCalendarCommand | null = this.lastCommand;
    if (command === null || this.lastRequestId <= 0) return false;
    return this.transmit(command, this.lastTarget, this.lastRequestId);
  }

  private toCommand(parse: CalendarParseResult): BleCalendarCommand {
    return {
      target: parse.target,
      startEpochSeconds: parse.startEpochSeconds,
      durationMinutes: parse.durationMinutes,
      alarmMinutesBefore: parse.alarmMinutesBefore,
      title: parse.title
    };
  }

  private async transmit(
    command: BleCalendarCommand,
    target: number,
    requestId: number
  ): Promise<boolean> {
    if (this.sending) return false;
    const ble: BleLinkService = BleLinkService.shared;
    if (!ble.isConnected()) {
      this.status = '未连接 iPhone 星河桥，请先连接后再发送';
      this.lastError = this.status;
      hilog.warn(DOMAIN, TAG, 'calendar send skipped: BLE not connected');
      return false;
    }

    this.sending = true;
    this.lastError = '';
    if (requestId <= 0) {
      // 新请求分配 ID 前先清空，避免上一条迟到的 calendar.result 覆盖状态。
      this.lastRequestId = 0;
      this.lastAck = false;
      this.lastResult = null;
    }
    this.status = requestId > 0 ? '正在重新发送…' : '正在发送日程…';
    try {
      const ack: CalendarCommandAck =
        await ble.writeCalendarCommandWithAck(command, requestId);
      this.lastRequestId = ack.requestId;
      this.lastCommand = command;
      this.lastTarget = target;

      // calendar.result 可能在写回调返回前就到；补查一次收件箱。
      const earlyResult: CalendarResult | null =
        CalendarResultFeed.shared().resultFor(ack.requestId);
      const hasResult: boolean = earlyResult !== null ||
        (this.lastResult !== null &&
          this.lastResult.requestId === ack.requestId);
      if (earlyResult !== null) {
        this.applyResult(earlyResult);
      }

      if (!ack.written) {
        this.status = '发送失败：BLE 写入未完成';
        this.lastError = this.status;
        hilog.warn(DOMAIN, TAG,
          'calendar write failed request=%{public}d', ack.requestId);
        return false;
      }
      if (ack.acknowledged) {
        this.lastAck = true;
        if (!hasResult) {
          this.status = `已写入 iPhone ${calendarTargetLabel(target)}`;
        }
        hilog.info(DOMAIN, TAG,
          'calendar ack received request=%{public}d', ack.requestId);
        return true;
      }
      if (!hasResult) {
        this.status = '未收到 iPhone 确认（4 秒），可点“重新发送”';
      }
      return false;
    } catch (error) {
      this.status = '发送失败：' + (error as Error).message;
      this.lastError = this.status;
      hilog.error(DOMAIN, TAG,
        'calendar send failed: %{public}s', (error as Error).message);
      return false;
    } finally {
      this.sending = false;
    }
  }

  private applyResult(result: CalendarResult): void {
    if (this.lastRequestId <= 0 || result.requestId !== this.lastRequestId) {
      return;
    }
    this.lastResult = result;
    if (result.status === 'success') {
      this.lastAck = true;
      this.lastError = '';
      this.status = result.detail.length > 0
        ? result.detail
        : 'iPhone 已写入日程';
    } else {
      this.status = result.detail.length > 0
        ? 'iPhone 写入失败：' + result.detail
        : 'iPhone 写入失败';
      this.lastError = result.detail.length > 0
        ? result.detail
        : 'iPhone 未能写入日程';
    }
    hilog.info(DOMAIN, TAG,
      'calendar result request=%{public}d status=%{public}s',
      result.requestId, result.status);
  }
}
