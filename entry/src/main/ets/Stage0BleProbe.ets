import { hilog } from '@kit.PerformanceAnalysisKit';
import { BleLinkService } from './BleLinkService';

const DOMAIN: number = 0x0009;
const TAG: string = 'STAGE0';

/**
 * Stage 0 diagnostic probe.
 *
 * The global BleLinkService is the only GATT owner. This probe borrows that
 * link, pauses the 2-second heartbeat, and writes a 5-byte 0x01 trigger only
 * when requested. It never scans or creates a second GattClientDevice.
 */
export class Stage0BleProbe {
  private static instance: Stage0BleProbe = new Stage0BleProbe();

  static get shared(): Stage0BleProbe {
    return Stage0BleProbe.instance;
  }

  status: string = '未连接';
  connected: boolean = false;
  lastTriggerLabel: string = '';
  lastSequence: number = 0;
  lastWriteAt: number = 0;
  matrixActive: boolean = false;
  matrixStatus: string = '';

  private matrixTimers: number[] = [];
  private heartbeatPaused: boolean = false;

  private constructor() {
  }

  async connect(): Promise<boolean> {
    if (!BleLinkService.shared.isConnected()) {
      this.connected = false;
      this.report('请先在设备与连接中连接 iPhone');
      return false;
    }
    if (!this.heartbeatPaused) {
      BleLinkService.shared.pauseHeartbeat();
      this.heartbeatPaused = true;
    }
    this.connected = true;
    this.report('已复用蓝牙保活链路，心跳已暂停');
    hilog.info(DOMAIN, TAG, 'using_global_ble_link at_ms=%{public}d', Date.now());
    return true;
  }

  async triggerOnce(label: string): Promise<boolean> {
    const ok: boolean = await this.ensureConnected();
    if (!ok) {
      this.report('触发失败：BLE 未连接');
      return false;
    }
    const startedAt: number = Date.now();
    const sequence: number = await BleLinkService.shared.writeFrame(1);
    if (sequence <= 0) {
      this.report('写入失败：' + BleLinkService.shared.status);
      return false;
    }
    this.lastTriggerLabel = label;
    this.lastSequence = sequence;
    this.lastWriteAt = Date.now();
    this.report('已写触发 #' + sequence + ' · ' + label);
    hilog.info(
      DOMAIN,
      TAG,
      'trigger_write_done label=%{public}s seq=%{public}d elapsed_ms=%{public}d',
      label,
      sequence,
      this.lastWriteAt - startedAt
    );
    return true;
  }

  startMatrix(kind: string): boolean {
    if (this.matrixActive) return false;
    this.matrixActive = true;
    this.matrixTimers = [];
    const offsets: number[] = kind === 'lowPower'
      ? [30 * 60 * 1000, 30 * 60 * 1000 + 4000, 30 * 60 * 1000 + 8000]
      : [
        10 * 60 * 1000, 10 * 60 * 1000 + 4000, 10 * 60 * 1000 + 8000,
        30 * 60 * 1000, 30 * 60 * 1000 + 4000, 30 * 60 * 1000 + 8000,
        60 * 60 * 1000, 60 * 60 * 1000 + 4000, 60 * 60 * 1000 + 8000
      ];
    this.matrixStatus = kind === 'lowPower'
      ? '低电量矩阵运行中：30 分钟 × 3'
      : '常温矩阵运行中：10/30/60 分钟 × 3';
    hilog.info(
      DOMAIN,
      TAG,
      'matrix_start kind=%{public}s at_ms=%{public}d count=%{public}d',
      kind,
      Date.now(),
      offsets.length
    );

    for (let i = 0; i < offsets.length; i++) {
      const offset: number = offsets[i];
      const label: string = kind + '_' + Math.floor(offset / 60000) + 'm_' + (i + 1);
      const timer: number = setTimeout(() => {
        hilog.info(
          DOMAIN,
          TAG,
          'matrix_fire kind=%{public}s label=%{public}s due_at_ms=%{public}d',
          kind,
          label,
          Date.now()
        );
        this.triggerOnce(label).catch((error: Error) => {
          hilog.error(
            DOMAIN,
            TAG,
            'matrix_trigger_failed label=%{public}s error=%{public}s',
            label,
            error.message
          );
        });
        if (i === offsets.length - 1) {
          this.matrixActive = false;
          this.matrixStatus = kind === 'lowPower' ? '低电量矩阵已发完' : '常温矩阵已发完';
          this.resumeHeartbeat();
          hilog.info(DOMAIN, TAG, 'matrix_complete kind=%{public}s at_ms=%{public}d',
            kind, Date.now());
        }
      }, offset);
      this.matrixTimers.push(timer);
    }
    return true;
  }

  stopMatrix(): void {
    for (const timer of this.matrixTimers) {
      clearTimeout(timer);
    }
    this.matrixTimers = [];
    this.matrixActive = false;
    this.matrixStatus = '矩阵已停止';
    this.resumeHeartbeat();
    hilog.info(DOMAIN, TAG, 'matrix_stopped at_ms=%{public}d', Date.now());
  }

  async stop(): Promise<void> {
    this.stopMatrix();
    this.connected = false;
    this.report('已停止阶段 0 测试');
  }

  private async ensureConnected(): Promise<boolean> {
    if (this.connected && BleLinkService.shared.isConnected()) return true;
    return this.connect();
  }

  private resumeHeartbeat(): void {
    if (!this.heartbeatPaused) return;
    BleLinkService.shared.resumeHeartbeat();
    this.heartbeatPaused = false;
  }

  private report(value: string): void {
    this.status = value;
    hilog.info(DOMAIN, TAG, 'state status=%{public}s connected=%{public}d',
      value, this.connected ? 1 : 0);
  }
}
