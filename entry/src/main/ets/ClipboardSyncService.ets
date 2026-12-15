import { pasteboard } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BleLinkService } from './BleLinkService';

const DOMAIN: number = 0x0007;
const TAG: string = 'XHBR-CLIPBOARD';
const PREF_NAME: string = 'clipboard_sync';
const KEY_BASE: string = 'clipboardRelayBase';
const KEY_TOKEN: string = 'clipboardRelayToken';
const KEY_DEVICE: string = 'clipboardDeviceId';
const KEY_ENABLED: string = 'clipboardEnabled';
const KEY_CURSOR: string = 'clipboardCursor';
const KEY_EPOCH: string = 'clipboardEpoch';
const KEY_USE_DIRECT: string = 'clipboardUseDirect';
const KEY_DIRECT_HOST: string = 'clipboardDirectHost';
const KEY_DIRECT_PORT: string = 'clipboardDirectPort';
const KEY_CLIPBOARD_PORT: string = 'clipboardPort';
const KEY_DIRECT_TOKEN: string = 'clipboardDirectToken';
const DIRECT_RECONCILE_MS: number = 2000;
const RELAY_RECONCILE_MS: number = 15000;

export interface ClipboardConfig {
  baseURL: string;
  token: string;
  deviceId: string;
  enabled: boolean;
  useDirect: boolean;
  directHost: string;
  directPort: number;
  /** 剪贴板专用端口；<=0 时回退 directPort，兼容旧配置。 */
  clipboardPort: number;
  directToken: string;
}

export interface ClipboardHistoryItem {
  eventId: string;
  kind: string;
  text: string;
  preview: string;
  cursor: number;
  receivedAt: number;
}

interface ClipboardInboxEvent {
  eventId: string;
  sourceDeviceId: string;
  targetDeviceId: string;
  kind: string;
  text: string;
  cursor: number;
  createdAt: number;
  expiresAt: number;
}

interface ClipboardInboxResponse {
  ok: boolean;
  epoch: number;
  events: ClipboardInboxEvent[];
  nextCursor: number;
  error?: string;
}

interface ClipboardDirectEvent {
  eventId: string;
  kind: string;
  text: string;
  cursor: string | number;
  createdAt: number;
  expiresAt: number;
}

interface ClipboardDirectResponse {
  ok: boolean;
  epoch: number;
  events?: ClipboardDirectEvent[];
  event?: ClipboardDirectEvent;
  nextCursor: string | number;
  error?: string;
}

function normalizeBaseURL(value: string): string {
  let result: string = value.trim();
  while (result.endsWith('/')) result = result.substring(0, result.length - 1);
  return result;
}

export class ClipboardSyncService {
  private static instance: ClipboardSyncService = new ClipboardSyncService();

  static get shared(): ClipboardSyncService {
    return ClipboardSyncService.instance;
  }

  status: string = '未启动';
  heartbeatCount: number = 0;
  lastEventAt: number = 0;
  lastEventKind: string = '';
  lastEventPreview: string = '';
  appliedCount: number = 0;
  lastBatchSize: number = 0;
  history: ClipboardHistoryItem[] = [];
  lastError: string = '';
  cursor: number = 0;
  epoch: number = 0;

  private context: common.UIAbilityContext | null = null;
  private config: ClipboardConfig = {
    baseURL: '',
    token: '',
    deviceId: 'huawei-demo',
    enabled: false,
    useDirect: true,
    directHost: '',
    directPort: 18081,
    clipboardPort: 0,
    directToken: 'xhbr2026'
  };
  private reconcileTimer: number = -1;
  private lastSyncRequestAt: number = 0;
  private pendingSyncRequest: boolean = false;
  private fetching: boolean = false;
  private directPollCount: number = 0;
  private active: boolean = false;
  private stateListener: ((connected: boolean, status: string) => void) | null = null;

  get connected(): boolean {
    return BleLinkService.shared.isConnected();
  }

  private constructor() {
  }

  async bootstrap(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    this.config = await this.loadConfig(context);
    this.cursor = await this.loadNumber(context, KEY_CURSOR, 0);
    this.epoch = await this.loadNumber(context, KEY_EPOCH, 0);
    this.status = '未开启';
  }

  async loadConfig(context: common.UIAbilityContext): Promise<ClipboardConfig> {
    try {
      const store = await preferences.getPreferences(context, PREF_NAME);
      return {
        baseURL: await store.get(KEY_BASE, '') as string,
        token: await store.get(KEY_TOKEN, '') as string,
        deviceId: await store.get(KEY_DEVICE, 'huawei-demo') as string,
        enabled: await store.get(KEY_ENABLED, false) as boolean,
        useDirect: await store.get(KEY_USE_DIRECT, true) as boolean,
        directHost: await store.get(KEY_DIRECT_HOST, '') as string,
        directPort: await store.get(KEY_DIRECT_PORT, 18081) as number,
        clipboardPort: await store.get(KEY_CLIPBOARD_PORT, 0) as number,
        directToken: await store.get(KEY_DIRECT_TOKEN, 'xhbr2026') as string
      };
    } catch (error) {
      this.lastError = (error as Error).message;
      return this.config;
    }
  }

  async saveConfig(context: common.UIAbilityContext, config: ClipboardConfig): Promise<void> {
    const store = await preferences.getPreferences(context, PREF_NAME);
    await store.put(KEY_BASE, normalizeBaseURL(config.baseURL));
    await store.put(KEY_TOKEN, config.token.trim());
    await store.put(KEY_DEVICE, config.deviceId.trim());
    await store.put(KEY_ENABLED, config.enabled);
    await store.put(KEY_USE_DIRECT, config.useDirect);
    await store.put(KEY_DIRECT_HOST, config.directHost.trim());
    await store.put(KEY_DIRECT_PORT, config.directPort);
    await store.put(KEY_CLIPBOARD_PORT, config.clipboardPort);
    await store.put(KEY_DIRECT_TOKEN, config.directToken.trim());
    await store.flush();
    this.config = config;
  }

  async start(context: common.UIAbilityContext, config: ClipboardConfig): Promise<void> {
    this.context = context;
    this.config = {
      baseURL: normalizeBaseURL(config.baseURL),
      token: config.token.trim(),
      deviceId: config.deviceId.trim() || 'huawei-demo',
      enabled: true,
      useDirect: config.useDirect,
      directHost: config.directHost.trim(),
      directPort: config.directPort,
      clipboardPort: config.clipboardPort > 0 ? config.clipboardPort : 0,
      directToken: config.directToken.trim() || 'xhbr2026'
    };
    await this.saveConfig(context, this.config);
    this.active = true;
    this.lastError = '';
    BleLinkService.shared.setFrameListener((bytes: Uint8Array) => {
      this.handleFrame(bytes);
    });
    if (this.stateListener === null) {
      this.stateListener = (connected: boolean, status: string): void => {
        if (!this.active) return;
        if (connected) {
          this.status = '已连接，等待 iPhone 复制';
          if (this.pendingSyncRequest) {
            this.pendingSyncRequest = false;
            setTimeout(async () => {
              const sequence = await this.writeStage0Trigger('clipboard-sync', true);
              if (sequence === 0) this.pendingSyncRequest = true;
            }, 600);
          }
        } else {
          this.status = status;
        }
      };
    }
    BleLinkService.shared.addStateListener(this.stateListener);
    this.startReconcile();
    this.status = this.connected
      ? '已连接，等待 iPhone 复制'
      : '请先在设备页手动连接蓝牙';
    // Drain events queued while the feature was closed.
    await this.fetchNow();
  }

  async stop(context: common.UIAbilityContext): Promise<void> {
    this.active = false;
    this.config.enabled = false;
    await this.saveConfig(context, this.config);
    this.stopReconcile();
    BleLinkService.shared.setFrameListener(null);
    if (this.stateListener !== null) {
      BleLinkService.shared.removeStateListener(this.stateListener);
      this.stateListener = null;
    }
    this.status = '已停止';
  }

  /**
   * v3 keeps ClipboardDirectServer as the primary receiver. This lightweight
   * path consumes the legacy 0x10 epoch/cursor fallback frame and fetches the
   * text through the existing direct endpoint without starting the old poller.
   */
  async startBleFallback(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    this.config = await this.loadConfig(context);
    this.active = true;
    this.lastError = '';
    BleLinkService.shared.setFrameListener((bytes: Uint8Array): void => {
      this.handleFrame(bytes);
    });
    this.status = '已连接，等待 iPhone 剪贴板兜底帧';
    hilog.info(DOMAIN, TAG, 'ble clipboard fallback listener active');
  }

  stopBleFallback(): void {
    this.active = false;
    BleLinkService.shared.setFrameListener(null);
    this.status = '已停止';
    hilog.info(DOMAIN, TAG, 'ble clipboard fallback listener stopped');
  }

  async fetchNow(): Promise<void> {
    if (this.config.useDirect) {
      await this.fetchDirect();
    } else {
      await this.fetchInbox();
    }
  }

  /**
   * 请 iPhone 读一次当前剪贴板。
   *
   * iPhone 后台不能可靠地直接读 UIPasteboard；这里写一帧高位 0x01，
   * build 54 会弹现有本地通知，新版星河桥会识别成剪贴板同步通知。
   * 真正读取者是用户配置的 Shortcuts 通知自动化；本方法只负责敲门。
   */
  async requestClipboardSync(): Promise<boolean> {
    const now = Date.now();
    if (now - this.lastSyncRequestAt < 1500) return false;
    this.lastSyncRequestAt = now;
    if (!this.connected) {
      this.pendingSyncRequest = true;
      this.status = '等待蓝牙连接后请求 iPhone 同步';
      hilog.info(DOMAIN, TAG, 'clipboard sync request deferred: BLE not connected');
      return false;
    }
    const sequence = await this.writeStage0Trigger('clipboard-sync', true);
    this.pendingSyncRequest = sequence === 0;
    return sequence > 0;
  }

  /**
   * Stage 0 borrows the already-connected GATT link but stops all periodic
   * writes and HTTP reconciliation. The link then stays idle while the iPhone
   * is locked, so a later 0x01 write exercises the real background wake path.
   */
  pauseForStage0(): void {
    this.stopReconcile();
    BleLinkService.shared.pauseHeartbeat();
    this.status = '阶段 0：BLE 链路已空闲';
    hilog.info(DOMAIN, TAG, 'stage0 link paused at_ms=%{public}d', Date.now());
  }

  resumeAfterStage0(): void {
    BleLinkService.shared.resumeHeartbeat();
    if (this.active) {
      this.startReconcile();
    }
    this.status = '已连接，阶段 0 测试结束';
    hilog.info(DOMAIN, TAG, 'stage0 link resumed at_ms=%{public}d', Date.now());
  }

  async writeStage0Trigger(label: string, clipboardSync: boolean = false): Promise<number> {
    const sequence = await BleLinkService.shared.writeFrame(1, undefined, clipboardSync);
    if (sequence === 0) {
      this.lastError = BleLinkService.shared.status;
    }
    return sequence;
  }

  private startReconcile(): void {
    this.stopReconcile();
    this.reconcileTimer = setInterval(() => {
      // BLE 通知在部分 HarmonyOS 版本上可能丢失，直连模式用短轮询兜底。
      this.fetchNow().catch((error: Error) => {
        hilog.warn(DOMAIN, TAG, 'reconcile failed: %{public}s', error.message);
      });
    }, this.config.useDirect ? DIRECT_RECONCILE_MS : RELAY_RECONCILE_MS);
  }

  private handleFrame(bytes: Uint8Array): void {
    hilog.info(
      DOMAIN,
      TAG,
      'notify bytes=%{public}d first=%{public}d flags=%{public}d',
      bytes.length,
      bytes.length > 0 ? bytes[0] : -1,
      bytes.length > 1 ? bytes[1] : -1
    );
    if (bytes.length < 14 || bytes[0] !== 0x10) return;
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const frameEpoch = view.getUint32(2, true);
    const low = view.getUint32(6, true);
    const high = view.getUint32(10, true);
    const frameCursor = high * 0x100000000 + low;
    if (frameEpoch !== this.epoch) {
      this.epoch = frameEpoch;
      this.cursor = 0;
      this.saveCursor();
    }
    hilog.info(
      DOMAIN,
      TAG,
      'clipboard notify epoch=%{public}d cursor=%{public}d',
      frameEpoch,
      frameCursor
    );
    const directFlag = (bytes[1] & 0x02) !== 0;
    if (directFlag || this.config.useDirect) {
      this.fetchDirect();
    } else {
      this.fetchInbox();
    }
  }

  private async fetchDirect(retryOnEpochMismatch: boolean = true): Promise<void> {
    if (this.fetching || !this.config.useDirect ||
      this.config.directHost.length === 0 || this.config.directToken.length === 0) {
      return;
    }
    this.fetching = true;
    this.directPollCount += 1;
    if (this.directPollCount === 1 || this.directPollCount % 15 === 0) {
      hilog.info(
        DOMAIN,
        TAG,
        'direct poll alive count=%{public}d cursor=%{public}d',
        this.directPollCount,
        this.cursor
      );
    }
    try {
      const port: number = this.config.clipboardPort > 0
        ? this.config.clipboardPort
        : this.config.directPort;
      const url = `http://${this.config.directHost}:${port}` +
        `/v1/clipboard?t=${encodeURIComponent(this.config.directToken)}` +
        `&after=${this.cursor}`;
      const text = await this.request(http.RequestMethod.GET, url);
      const response = JSON.parse(text) as ClipboardDirectResponse;
      if (!response.ok) {
        throw new Error(response.error ?? 'iPhone 直连拒绝请求');
      }
      if (response.epoch !== this.epoch) {
        this.epoch = response.epoch;
        this.cursor = 0;
        await this.saveCursor();
        if (retryOnEpochMismatch) {
          this.fetching = false;
          await this.fetchDirect(false);
          return;
        }
      }
      const events: ClipboardDirectEvent[] = [];
      if (response.events !== undefined && response.events !== null) {
        events.push(...response.events);
      } else if (response.event !== undefined && response.event !== null) {
        events.push(response.event);
      }
      let applied = 0;
      let lastKind = '';
      for (const event of events) {
        const eventCursor = Number(event.cursor);
        if (eventCursor <= this.cursor) continue;
        if (event.expiresAt > 0 && event.expiresAt < Date.now()) {
          this.cursor = eventCursor;
          await this.saveCursor();
          continue;
        }
        const data = pasteboard.createData(
          pasteboard.MIMETYPE_TEXT_PLAIN,
          event.text
        );
        await pasteboard.getSystemPasteboard().setData(data);
        this.cursor = eventCursor;
        this.lastEventAt = Date.now();
        this.lastEventKind = event.kind;
        this.lastEventPreview = this.previewOf(event.text);
        this.appliedCount += 1;
        applied += 1;
        lastKind = event.kind;
        this.recordHistory(event, Date.now());
        await this.saveCursor();
        hilog.info(
          DOMAIN,
          TAG,
          'clipboard direct applied event=%{public}s kind=%{public}s chars=%{public}d cursor=%{public}d',
          event.eventId,
          event.kind,
          event.text.length,
          eventCursor
        );
      }
      this.lastBatchSize = applied;
      if (applied > 0) {
        this.status = lastKind === 'otp'
          ? '验证码已写入剪贴板（局域网直连）'
          : '文本已写入剪贴板（局域网直连）';
      } else if (this.connected) {
        this.status = '已连接，等待 iPhone 复制';
      }
      this.lastError = '';
    } catch (error) {
      this.lastError = (error as Error).message;
      this.status = '直连拉取失败：' + this.lastError;
      hilog.error(DOMAIN, TAG, 'direct fetch failed: %{public}s', this.lastError);
    } finally {
      this.fetching = false;
    }
  }

  private async fetchInbox(retryOnEpochMismatch: boolean = true): Promise<void> {
    if (this.fetching || this.config.baseURL.length === 0 ||
      this.config.token.length === 0 || this.config.deviceId.length === 0) {
      return;
    }
    this.fetching = true;
    try {
      const url = `${this.config.baseURL}/clipboard/inbox?deviceId=` +
        `${encodeURIComponent(this.config.deviceId)}&after=${this.cursor}`;
      const text = await this.request(http.RequestMethod.GET, url);
      const response = JSON.parse(text) as ClipboardInboxResponse;
      if (!response.ok) {
        throw new Error(response.error ?? 'relay 拒绝了 inbox 请求');
      }
      if (response.epoch !== this.epoch) {
        this.epoch = response.epoch;
        this.cursor = 0;
        await this.saveCursor();
        if (retryOnEpochMismatch) {
          this.fetching = false;
          await this.fetchInbox(false);
          return;
        }
      }
      for (const event of response.events) {
        if (event.cursor <= this.cursor) continue;
        if (event.expiresAt > 0 && event.expiresAt < Date.now()) {
          this.cursor = event.cursor;
          await this.saveCursor();
          continue;
        }
        const data = pasteboard.createData(
          pasteboard.MIMETYPE_TEXT_PLAIN,
          event.text
        );
        await pasteboard.getSystemPasteboard().setData(data);
        this.cursor = event.cursor;
        this.lastEventAt = Date.now();
        this.lastEventKind = event.kind;
        this.lastEventPreview = this.previewOf(event.text);
        this.appliedCount += 1;
        this.recordHistory(event, Date.now());
        await this.saveCursor();
        this.status = event.kind === 'otp'
          ? '验证码已写入剪贴板'
          : '文本已写入剪贴板';
        hilog.info(
          DOMAIN,
          TAG,
          'clipboard applied event=%{public}s kind=%{public}s cursor=%{public}d',
          event.eventId,
          event.kind,
          event.cursor
        );
      }
      await this.ack();
      this.lastError = '';
    } catch (error) {
      this.lastError = (error as Error).message;
      this.status = '拉取失败：' + this.lastError;
      hilog.error(DOMAIN, TAG, 'inbox failed: %{public}s', this.lastError);
    } finally {
      this.fetching = false;
    }
  }

  private async ack(): Promise<void> {
    if (this.cursor <= 0) return;
    try {
      const body = JSON.stringify({
        deviceId: this.config.deviceId,
        epoch: this.epoch,
        cursor: this.cursor
      });
      await this.request(
        http.RequestMethod.POST,
        `${this.config.baseURL}/clipboard/ack`,
        body
      );
    } catch (error) {
      // The event remains in the relay until TTL; cursor makes retries idempotent.
      hilog.warn(DOMAIN, TAG, 'ack failed: %{public}s', (error as Error).message);
    }
  }

  private request(
    method: http.RequestMethod,
    url: string,
    body?: string
  ): Promise<string> {
    return new Promise((resolve, reject) => {
      const req = http.createHttp();
      const options: http.HttpRequestOptions = {
        method,
        header: {
          'Authorization': `Bearer ${this.config.token}`,
          'Accept': 'application/json',
          'Content-Type': 'application/json'
        },
        readTimeout: 15000,
        connectTimeout: 10000
      };
      if (body !== undefined) options.extraData = body;
      req.request(url, options)
        .then((response) => {
          const text = typeof response.result === 'string' ? response.result : '';
          if (response.responseCode >= 200 && response.responseCode < 300) {
            resolve(text);
          } else {
            reject(new Error(`HTTP ${response.responseCode}: ${text.substring(0, 200)}`));
          }
        })
        .catch((error: Error) => reject(error))
        .finally(() => req.destroy());
    });
  }

  private async saveCursor(): Promise<void> {
    if (this.context === null) return;
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      await store.put(KEY_CURSOR, this.cursor);
      await store.put(KEY_EPOCH, this.epoch);
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'save cursor failed: %{public}s', (error as Error).message);
    }
  }

  private previewOf(text: string): string {
    return text.length > 200 ? text.substring(0, 200) + '…' : text;
  }

  private recordHistory(event: ClipboardDirectEvent | ClipboardInboxEvent, receivedAt: number): void {
    this.history.unshift({
      eventId: event.eventId,
      kind: event.kind,
      text: event.text,
      preview: this.previewOf(event.text),
      cursor: Number(event.cursor),
      receivedAt
    });
    if (this.history.length > 20) {
      this.history = this.history.slice(0, 20);
    }
  }

  async copyHistory(item: ClipboardHistoryItem): Promise<void> {
    const data = pasteboard.createData(
      pasteboard.MIMETYPE_TEXT_PLAIN,
      item.text
    );
    await pasteboard.getSystemPasteboard().setData(data);
    this.lastEventKind = item.kind;
    this.lastEventPreview = item.preview;
    this.status = '已从历史记录重新写入剪贴板';
    hilog.info(DOMAIN, TAG, 'clipboard history restored cursor=%{public}d', item.cursor);
  }

  private async loadNumber(
    context: common.UIAbilityContext,
    key: string,
    fallback: number
  ): Promise<number> {
    try {
      const store = await preferences.getPreferences(context, PREF_NAME);
      return await store.get(key, fallback) as number;
    } catch {
      return fallback;
    }
  }

  private stopReconcile(): void {
    if (this.reconcileTimer !== -1) {
      clearInterval(this.reconcileTimer);
      this.reconcileTimer = -1;
    }
  }

}
