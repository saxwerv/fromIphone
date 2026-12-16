import { ble, constant } from '@kit.ConnectivityKit';
import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { connection } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { chooseLocalIP } from './continuity/LanAddress';
import {
  BleLinkGuardState,
  canStartInitialScan,
  firstAckTimedOut,
  isPlausibleHeartbeatAck,
  nextHeartbeatSequence,
  steadyAckTimedOut
} from './BleLinkPolicy';
import { BridgeChangeFeed } from './fs/BridgeChangeFeed';
import { CalendarResultFeed } from './CalendarResultFeed';

const DOMAIN: number = 0x0009;
const TAG: string = 'XHBR-BLE-LINK';
const SERVICE_UUID: string = '7F1B3400-C7DA-40FF-83DC-8D72E32F8870';
const CHARACTERISTIC_UUID: string = '7F1B3401-C7DA-40FF-83DC-8D72E32F8870';
const HEARTBEAT_MS: number = 1500;
const HEARTBEAT_ACK_TIMEOUT_MS: number = 6000;
const FIRST_HEARTBEAT_ACK_TIMEOUT_MS: number = 8000;
const HEARTBEAT_MISS_LIMIT: number = 2;
const CONNECT_TIMEOUT_MS: number = 6000;
const SERVICE_DISCOVERY_ATTEMPTS: number = 3;
const SERVICE_DISCOVERY_RETRY_MS: number = 250;
const RECONNECT_DELAY_MS: number = 3000;
const CALENDAR_ACK_TIMEOUT_MS: number = 4000;
const PREF_NAME: string = 'clipboard_sync';
const KEY_DIRECT_HOST: string = 'clipboardDirectHost';
const KEY_DIRECT_PORT: string = 'clipboardDirectPort';
const KEY_DIRECT_TOKEN: string = 'clipboardDirectToken';
const KEY_CONTENT_OUTBOX: string = 'contentOutbox';
const KEY_DEVICE: string = 'clipboardDeviceId';
const KEY_PAIRED_IPHONE_ID: string = 'blePairedIphoneId';
const KEY_PAIRED_IPHONE_NAME: string = 'blePairedIphoneName';
const KEY_PAIRED_IPHONE_PAIR_CODE: string = 'blePairedIphonePairCode';

export type BleStateListener = (connected: boolean, status: string) => void;
export type BleFrameListener = (bytes: Uint8Array) => void;

export interface BleContinuityEvent {
  type: string;
  port: number;
  added: number;
  removed: number;
  token: string;
  root: string;
  op: string;
  path: string;
  size: number;
  mtime: number;
  preview: string;
}

export type BleContinuityEventListener =
  (event: BleContinuityEvent) => void;

export interface BleContentPush {
  eventId: string;
  kind: string;
  value: string;
  title: string;
  createdAt: number;
  deliveryId?: number;
}

/**
 * 0x40 日程命令帧（协议 v1，与 BLELive 严格一致）：
 *   0 frameType=0x40 | 1 version=0x01 | 2 target | 3 flags
 *   4 requestId(u32 LE) | 8 startEpochSeconds(u32 LE)
 *   12 durationMinutes(u16 LE) | 14 alarmMinutesBefore(u16 LE)
 *   16 titleUtf8(1..120 bytes)
 * startEpochSeconds 是设备本地时区解析后的绝对 Unix 秒。
 */
export interface BleCalendarCommand {
  target: number;
  startEpochSeconds: number;
  durationMinutes: number;
  alarmMinutesBefore: number;
  title: string;
}

export interface CalendarCommandAck {
  requestId: number;
  written: boolean;
  acknowledged: boolean;
}

interface ContentPushPayload {
  type: string;
  eventId: string;
  kind: string;
  value: string;
  title: string;
  createdAt?: number;
  deliveryId?: number;
}

export interface IphoneEndpointConfig {
  ip: string;
  continuityPort: number;
  clipboardPort: number;
  galleryPort: number;
  filesPort: number;
  token: string;
  deviceId: string;
  deviceName?: string;
  pairCode?: string;
}

export interface BlePairResult {
  ok: boolean;
  reason: string;
  iphoneDeviceId: string;
  iphoneDeviceName: string;
  pairCode: string;
  pairedName: string;
}

export type IphoneEndpointListener = (config: IphoneEndpointConfig) => void;

/**
 * The single owner of the XingheBridge GATT link.
 *
 * The link is the base for every feature: it stays connected and writes the
 * 2-byte heartbeat even when no feature page is open. Feature modules never
 * create their own GattClientDevice; they ask this service to write frames or
 * register a frame listener.
 */
export class BleLinkService {
  private static instance: BleLinkService = new BleLinkService();

  static get shared(): BleLinkService {
    return BleLinkService.instance;
  }

  status: string = '未启动';
  connected: boolean = false;
  heartbeatCount: number = 0;
  pairedIphoneDeviceId: string = '';
  pairedIphoneName: string = '';
  pairedIphonePairCode: string = '';
  localDeviceId: string = 'huawei-demo';
  localDeviceName: string = '华为手机';
  private lastHeartbeatAckAt: number = 0;
  private awaitingFirstHeartbeatAck: boolean = false;
  private firstHeartbeatSentAt: number = 0;
  private missedHeartbeatAcks: number = 0;
  private repairingLink: boolean = false;

  private context: common.Context | null = null;
  private scanner: ble.BleScanner | null = null;
  private gatt: ble.GattClientDevice | null = null;
  private characteristic: ble.BLECharacteristic | null = null;
  private discoveryStartedForGatt: ble.GattClientDevice | null = null;
  private heartbeatTimer: number = -1;
  private reconnectTimer: number = -1;
  private connectTimer: number = -1;
  private heartbeatSeq: number = 0;
  private triggerSeq: number = 0;
  private starting: boolean = false;
  private connecting: boolean = false;
  private scanning: boolean = false;
  private stopped: boolean = true;
  private heartbeatPaused: boolean = false;
  private writeInFlight: boolean = false;
  private backgroundStarted: boolean = false;
  private stateListeners: BleStateListener[] = [];
  private frameListener: BleFrameListener | null = null;
  private continuityEventListeners: BleContinuityEventListener[] = [];
  private endpointListener: IphoneEndpointListener | null = null;
  private continuityReadyListener: (() => void) | null = null;
  private pendingContentPushes: BleContentPush[] = [];
  private flushingContentPushes: boolean = false;
  private pendingContentAcks: Map<number, (delivered: boolean) => void> =
    new Map<number, (delivered: boolean) => void>();
  private nextContentDeliveryId: number = 1;
  private pairResultWaiter: ((result: BlePairResult | null) => void) | null = null;
  private lastEndpointReadBlocked: boolean = false;
  private networkListenerInstalled: boolean = false;
  private netConnection: connection.NetConnection | null = null;
  private networkRefreshTimer: number = -1;
  private networkRefreshBusy: boolean = false;
  lastEndpoint: IphoneEndpointConfig | null = null;

  private constructor() {
  }

  addStateListener(listener: BleStateListener): void {
    if (!this.stateListeners.includes(listener)) {
      this.stateListeners.push(listener);
    }
    listener(this.connected, this.status);
  }

  removeStateListener(listener: BleStateListener): void {
    this.stateListeners = this.stateListeners.filter((item: BleStateListener) => item !== listener);
  }

  setFrameListener(listener: BleFrameListener | null): void {
    this.frameListener = listener;
  }

  addContinuityEventListener(listener: BleContinuityEventListener): void {
    if (this.continuityEventListeners.indexOf(listener) < 0) {
      this.continuityEventListeners.push(listener);
    }
  }

  removeContinuityEventListener(listener: BleContinuityEventListener): void {
    this.continuityEventListeners =
      this.continuityEventListeners.filter(
        (item: BleContinuityEventListener): boolean => item !== listener
      );
  }

  setEndpointListener(listener: IphoneEndpointListener | null): void {
    this.endpointListener = listener;
    if (listener !== null && this.lastEndpoint !== null) {
      listener(this.lastEndpoint);
    }
  }

  setContinuityReadyListener(listener: (() => void) | null): void {
    this.continuityReadyListener = listener;
  }

  isConnected(): boolean {
    return this.connected && this.characteristic !== null;
  }

  /**
   * Start the base link. It returns once scanning has started; use
   * isConnected() or addStateListener() to know when the iPhone is ready.
   */
  async start(context: common.Context): Promise<boolean> {
    this.context = context;
    await this.loadPairing(context);
    await this.restorePendingContentPushes(context);
    this.stopped = false;
    this.installNetworkChangeListener();
    if (this.isConnected()) {
      this.notifyState();
      return true;
    }
    const guardState: BleLinkGuardState = {
      starting: this.starting,
      connecting: this.connecting,
      scanning: this.scanning,
      repairing: this.repairingLink,
      gattPresent: this.gatt !== null,
      connected: this.connected
    };
    if (!canStartInitialScan(guardState)) {
      return true;
    }
    this.starting = true;
    try {
      await this.startBackgroundTask(context);
    } catch (error) {
      // The foreground link can still work without a background task.
      hilog.warn(DOMAIN, TAG, 'background task failed: %{public}s',
        (error as Error).message);
    }
    try {
      await this.startScan();
      return true;
    } catch (error) {
      this.status = '蓝牙启动失败：' + (error as Error).message;
      this.notifyState();
      hilog.error(DOMAIN, TAG, 'start failed: %{public}s', this.status);
      return false;
    } finally {
      this.starting = false;
    }
  }

  async stop(): Promise<void> {
    this.stopped = true;
    if (this.networkRefreshTimer !== -1) {
      clearTimeout(this.networkRefreshTimer);
      this.networkRefreshTimer = -1;
    }
    this.stopHeartbeat();
    if (this.reconnectTimer !== -1) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
    await this.stopScanOnly();
    this.closeClient();
    this.connected = false;
    this.heartbeatPaused = false;
    this.status = '蓝牙保活已停止';
    await this.stopBackgroundTask();
    this.notifyState();
  }

  private async loadPairing(context: common.Context): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, PREF_NAME);
      const local = await store.get(KEY_DEVICE, 'huawei-demo') as string;
      this.localDeviceId = local.trim().length > 0 ? local.trim() : 'huawei-demo';
      const model = `${deviceInfo.marketName || deviceInfo.productModel || 'HUAWEI'}`;
      this.localDeviceName = model.trim().length > 0 ? model.trim() : 'HUAWEI';
      this.pairedIphoneDeviceId =
        (await store.get(KEY_PAIRED_IPHONE_ID, '') as string).trim();
      this.pairedIphoneName =
        (await store.get(KEY_PAIRED_IPHONE_NAME, '') as string).trim();
      this.pairedIphonePairCode =
        (await store.get(KEY_PAIRED_IPHONE_PAIR_CODE, '') as string)
          .trim().toUpperCase();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'load pairing failed: %{public}s',
        (error as Error).message);
    }
  }

  private async savePairing(): Promise<void> {
    if (this.context === null) return;
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      await store.put(KEY_PAIRED_IPHONE_ID, this.pairedIphoneDeviceId);
      await store.put(KEY_PAIRED_IPHONE_NAME, this.pairedIphoneName);
      await store.put(KEY_PAIRED_IPHONE_PAIR_CODE, this.pairedIphonePairCode);
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'save pairing failed: %{public}s',
        (error as Error).message);
    }
  }

  async clearPairing(): Promise<void> {
    this.pairedIphoneDeviceId = '';
    this.pairedIphoneName = '';
    this.pairedIphonePairCode = '';
    await this.savePairing();
    this.status = '已解除配对';
    this.notifyState();
  }

  /**
   * Write a 5-byte command frame. kind=1 is invite/clipboard-sync,
   * kind=2 is heartbeat. For a clipboard sync request, pass
   * clipboardSync=true so the sequence has the high bit set.
   */
  async writeFrame(
    kind: number,
    sequence?: number,
    clipboardSync: boolean = false,
    requireReady: boolean = true
  ): Promise<number> {
    const gatt = this.gatt;
    const characteristic = this.characteristic;
    if (gatt === null || characteristic === null) return 0;
    if (requireReady && !this.connected) return 0;
    let seq: number = sequence !== undefined ? sequence : 0;
    if (seq === 0) {
      if (clipboardSync) {
        seq = (Math.floor(Math.random() * 0x7fffffff) + 0x80000000) >>> 0;
      } else {
        this.triggerSeq = (this.triggerSeq + 1) >>> 0;
        if (this.triggerSeq === 0) this.triggerSeq = 1;
        seq = this.triggerSeq;
      }
    }
    const frame = new ArrayBuffer(5);
    const view = new DataView(frame);
    view.setUint8(0, kind);
    view.setUint32(1, seq, true);
    const value: ble.BLECharacteristic = {
      serviceUuid: characteristic.serviceUuid,
      characteristicUuid: characteristic.characteristicUuid,
      characteristicValue: frame,
      descriptors: characteristic.descriptors,
      properties: characteristic.properties
    };
    const startedAt = Date.now();
    hilog.info(DOMAIN, TAG, 'frame_write_start kind=%{public}d seq=%{public}d',
      kind, seq);
    const waitStartedAt: number = Date.now();
    while (this.writeInFlight && Date.now() - waitStartedAt < 2000) {
      await new Promise<void>((resolve: () => void) => {
        setTimeout(resolve, 50);
      });
    }
    this.writeInFlight = true;
    try {
      for (let attempt = 0; attempt < 3; attempt += 1) {
        try {
          await gatt.writeCharacteristicValue(value, ble.GattWriteType.WRITE);
          hilog.info(DOMAIN, TAG,
            'frame_write_done kind=%{public}d seq=%{public}d elapsed_ms=%{public}d attempt=%{public}d',
            kind, seq, Date.now() - startedAt, attempt + 1);
          return seq;
        } catch (error) {
          const message = (error as Error).message;
          const retryable: boolean =
            message.toLowerCase().includes('busy') ||
            message.toLowerCase().includes('previous callback') ||
            message.toLowerCase().includes('operation failed');
          if (retryable && attempt < 2) {
            await new Promise<void>((resolve: () => void) => {
              setTimeout(resolve, 300);
            });
            continue;
          }
          this.status = '写入失败：' + message;
          this.notifyState();
          hilog.error(DOMAIN, TAG, 'frame_write_failed kind=%{public}d error=%{public}s',
            kind, message);
          return 0;
        }
      }
      return 0;
    } finally {
      this.writeInFlight = false;
    }
  }

  async writeContentPush(
    push: BleContentPush,
    deliveryId: number = 0
  ): Promise<boolean> {
    const eventId: string = push.eventId.trim();
    const kind: string = push.kind.trim().toLowerCase();
    const value: string = push.value.trim();
    if (eventId.length === 0 || value.length === 0 ||
      (kind !== 'url' && kind !== 'text')) {
      return false;
    }
    const queued: BleContentPush = {
      eventId,
      kind,
      value,
      title: push.title.trim().substring(0, 200),
      createdAt: push.createdAt > 0 ? push.createdAt : Date.now(),
      deliveryId: deliveryId > 0 ? deliveryId : undefined
    };
    if (this.pendingContentPushes.find(
      (item: BleContentPush): boolean => item.eventId === eventId
    ) === undefined) {
      this.pendingContentPushes.push(queued);
      if (this.pendingContentPushes.length > 20) {
        this.pendingContentPushes = this.pendingContentPushes.slice(
          this.pendingContentPushes.length - 20
        );
      }
      this.persistPendingContentPushes();
    }
    return this.flushPendingContentPushes();
  }

  /**
   * The main process owns the proven GATT link. The share extension asks it to
   * send here and only reports success after iPhone returns a 0x31 ACK.
   */
  async writeContentPushWithAck(push: BleContentPush): Promise<boolean> {
    const deliveryId: number = this.newContentDeliveryId();
    const acknowledged: Promise<boolean> = new Promise<boolean>(
      (resolve: (delivered: boolean) => void): void => {
        const timer: number = setTimeout((): void => {
          this.pendingContentAcks.delete(deliveryId);
          resolve(false);
        }, 2600);
        this.pendingContentAcks.set(deliveryId,
          (delivered: boolean): void => {
            clearTimeout(timer);
            resolve(delivered);
          });
      }
    );
    const written: boolean = await this.writeContentPush(push, deliveryId);
    if (!written) {
      this.pendingContentAcks.delete(deliveryId);
      return false;
    }
    const delivered: boolean = await acknowledged;
    if (!delivered) {
      // Keep the event for the next heartbeat/reconnect instead of claiming
      // that a stack-level write callback means the iPhone consumed it.
      if (this.pendingContentPushes.find(
        (item: BleContentPush): boolean => item.eventId === push.eventId
      ) === undefined) {
        this.pendingContentPushes.push({
          eventId: push.eventId,
          kind: push.kind,
          value: push.value,
          title: push.title,
          createdAt: push.createdAt,
          deliveryId: this.newContentDeliveryId()
        });
        this.persistPendingContentPushes();
      }
    }
    return delivered;
  }

  private newContentDeliveryId(): number {
    const value: number = this.nextContentDeliveryId;
    this.nextContentDeliveryId = value >= 0x7ffffffe ? 1 : value + 1;
    return value;
  }

  /**
   * 写一条 0x40 日程命令帧，严格按协议 v1 的偏移和小端序（与 BLELive 一致）：
   *   0 frameType=0x40 | 1 version=0x01 | 2 target | 3 flags
   *   4 requestId(u32 LE) | 8 startEpochSeconds(u32 LE)
   *   12 durationMinutes(u16 LE) | 14 alarmMinutesBefore(u16 LE)
   *   16 titleUtf8(1..120 bytes)
   * 返回实际写入的 requestId；0 表示未连接、字段非法或写入失败。
   */
  async writeCalendarCommand(
    command: BleCalendarCommand,
    requestId: number = 0
  ): Promise<number> {
    const gatt: ble.GattClientDevice | null = this.gatt;
    const characteristic: ble.BLECharacteristic | null = this.characteristic;
    if (!this.connected || gatt === null || characteristic === null) return 0;

    if (command.target !== 0 && command.target !== 1) return 0;
    const request: number =
      requestId > 0 ? Math.floor(requestId) >>> 0 : this.newCalendarRequestId();
    // 0x31 ACK 按有符号 32 位重组，requestId 保持在正数范围内。
    if (request <= 0 || request > 0x7FFFFFFE) return 0;

    const start: number = Math.floor(command.startEpochSeconds);
    if (!Number.isFinite(start) || start <= 0 || start > 0xFFFFFFFF) return 0;

    const duration: number = Math.floor(command.durationMinutes);
    if (!Number.isFinite(duration) || duration < 1 || duration > 1440) {
      return 0;
    }

    const rawAlarm: number = Math.floor(command.alarmMinutesBefore);
    let flags: number = 0;
    let alarmField: number = 0xFFFF;
    if (Number.isFinite(rawAlarm) && rawAlarm > 0) {
      if (rawAlarm > 10080) return 0;
      flags = 0x01;
      alarmField = rawAlarm;
    }

    const title: string = this.sanitizeCalendarTitle(command.title);
    if (title.length === 0) return 0;
    const titleBytes: Uint8Array =
      new util.TextEncoder('utf-8').encodeInto(title);
    if (titleBytes.length < 1 || titleBytes.length > 120) return 0;

    const frame: ArrayBuffer = new ArrayBuffer(16 + titleBytes.length);
    const view: DataView = new DataView(frame);
    view.setUint8(0, 0x40);
    view.setUint8(1, 0x01);
    view.setUint8(2, command.target);
    view.setUint8(3, flags);
    view.setUint32(4, request, true);
    view.setUint32(8, start, true);
    view.setUint16(12, duration, true);
    view.setUint16(14, alarmField, true);
    const bytes: Uint8Array = new Uint8Array(frame);
    bytes.set(titleBytes, 16);

    hilog.info(DOMAIN, TAG,
      'calendar_frame_write_start request=%{public}d target=%{public}d ' +
      'duration=%{public}d alarm=%{public}d title_bytes=%{public}d',
      request, command.target, duration, alarmField, titleBytes.length);
    const sent: boolean =
      await this.writeRawCharacteristic(frame, 'calendar_command');
    if (!sent) {
      hilog.warn(DOMAIN, TAG,
        'calendar_frame_write_failed request=%{public}d', request);
      return 0;
    }
    return request;
  }

  /**
   * 写 0x40 并等待 4 秒内的 0x31 ACK。
   * requestId 默认用随机 31 位 ID；重发时可传入上次的 ID，
   * iPhone 对同一 ID 只建一次日程并补发 ACK。
   */
  async writeCalendarCommandWithAck(
    command: BleCalendarCommand,
    requestId: number = 0
  ): Promise<CalendarCommandAck> {
    const id: number =
      requestId > 0 ? Math.floor(requestId) >>> 0 : this.newCalendarRequestId();
    const result: CalendarCommandAck = {
      requestId: id,
      written: false,
      acknowledged: false
    };
    if (id <= 0 || id > 0x7FFFFFFE) {
      result.requestId = 0;
      return result;
    }

    // 先挂 ACK 监听再写：iPhone 的回执可能比 GATT 写入 Promise 更早到达。
    const acknowledged: Promise<boolean> = new Promise<boolean>(
      (resolve: (delivered: boolean) => void): void => {
        const timer: number = setTimeout((): void => {
          this.pendingContentAcks.delete(id);
          hilog.warn(DOMAIN, TAG,
            'calendar ack timeout request=%{public}d', id);
          resolve(false);
        }, CALENDAR_ACK_TIMEOUT_MS);
        this.pendingContentAcks.set(id,
          (delivered: boolean): void => {
            clearTimeout(timer);
            resolve(delivered);
          });
      }
    );

    const writtenId: number =
      await this.writeCalendarCommand(command, id);
    if (writtenId === 0) {
      this.pendingContentAcks.delete(id);
      return result;
    }
    result.written = true;
    result.acknowledged = await acknowledged;
    hilog.info(DOMAIN, TAG,
      'calendar command request=%{public}d ack=%{public}s',
      id, result.acknowledged ? 'true' : 'false');
    return result;
  }

  /** 去掉 NUL / 控制字符，折叠空白，并按 UTF-8 字节安全截到 120 字节。 */
  private sanitizeCalendarTitle(raw: string): string {
    let cleaned: string = '';
    for (let i = 0; i < raw.length; i += 1) {
      const code: number = raw.charCodeAt(i);
      if (code < 0x20) continue;
      cleaned += raw.charAt(i);
    }
    cleaned = cleaned.replace(/\s+/g, ' ').trim();
    if (cleaned.length === 0) return '';
    return this.truncateUtf8(cleaned, 120);
  }

  private truncateUtf8(text: string, maxBytes: number): string {
    let bytes: number = 0;
    let out: string = '';
    let i: number = 0;
    while (i < text.length) {
      const codePoint: number | undefined = text.codePointAt(i);
      const code: number = codePoint !== undefined ? codePoint : 0;
      const units: number = code > 0xFFFF ? 2 : 1;
      let width: number = 1;
      if (code > 0x7F && code <= 0x7FF) {
        width = 2;
      } else if (code > 0x7FF && code <= 0xFFFF) {
        width = 3;
      } else if (code > 0xFFFF) {
        width = 4;
      }
      if (bytes + width > maxBytes) break;
      out += text.substring(i, i + units);
      bytes += width;
      i += units;
    }
    return out;
  }

  /**
   * 日程 requestId 必须跨 App 重启也不容易碰撞：iOS 用它做长期去重，
   * 递增计数器重启后会从 1 重来，不能用于日程。
   */
  private newCalendarRequestId(): number {
    return Math.floor(Math.random() * 0x7FFFFFFE) + 1;
  }

  private handleContentAck(bytes: Uint8Array): void {
    if (bytes.length !== 5 || bytes[0] !== 0x31) return;
    const deliveryId: number = bytes[1] |
      (bytes[2] << 8) |
      (bytes[3] << 16) |
      (bytes[4] << 24);
    const resolver = this.pendingContentAcks.get(deliveryId);
    if (resolver !== undefined) {
      this.pendingContentAcks.delete(deliveryId);
      resolver(true);
    }
    hilog.info(DOMAIN, TAG,
      'content ack delivery=%{public}d matched=%{public}s',
      deliveryId, resolver !== undefined ? 'true' : 'false');
  }

  private async restorePendingContentPushes(
    context: common.Context
  ): Promise<void> {
    try {
      const store = await preferences.getPreferences(context, PREF_NAME);
      const raw: string = await store.get(KEY_CONTENT_OUTBOX, '') as string;
      if (raw.length === 0) return;
      const saved: BleContentPush[] = JSON.parse(raw) as BleContentPush[];
      if (!Array.isArray(saved)) return;
      for (let i = 0; i < saved.length; i += 1) {
        const item: BleContentPush = saved[i];
        if (item.eventId.length === 0 || item.value.length === 0 ||
          (item.kind !== 'url' && item.kind !== 'text')) {
          continue;
        }
        if (this.pendingContentPushes.find(
          (existing: BleContentPush): boolean =>
            existing.eventId === item.eventId
        ) === undefined) {
          this.pendingContentPushes.push(item);
        }
      }
      if (this.pendingContentPushes.length > 20) {
        this.pendingContentPushes = this.pendingContentPushes.slice(
          this.pendingContentPushes.length - 20
        );
      }
      hilog.info(DOMAIN, TAG,
        'restored pending content pushes=%{public}d',
        this.pendingContentPushes.length);
    } catch (error) {
      hilog.warn(DOMAIN, TAG,
        'restore content outbox failed: %{public}s',
        (error as Error).message);
    }
  }

  private persistPendingContentPushes(): void {
    const context: common.Context | null = this.context;
    if (context === null) return;
    const payload: string = JSON.stringify(this.pendingContentPushes);
    preferences.getPreferences(context, PREF_NAME).then(
      (store): void => {
        store.put(KEY_CONTENT_OUTBOX, payload).then(
          (): void => {
            store.flush().catch((): void => {
              // Best-effort persistence.
            });
          }
        ).catch((): void => {
          // Best-effort persistence.
        });
      }
    ).catch((): void => {
      // Best-effort persistence.
    });
  }

  async heartbeat(): Promise<boolean> {
    if (this.gatt === null || this.characteristic === null) return false;
    this.heartbeatSeq = nextHeartbeatSequence(this.heartbeatSeq);
    const seq: number = this.heartbeatSeq;
    const result: number = await this.writeFrame(2, seq, false, false);
    if (result > 0) {
      this.heartbeatCount += 1;
      if (this.firstHeartbeatSentAt === 0) {
        this.firstHeartbeatSentAt = Date.now();
      }
      if (this.heartbeatCount % 20 === 0) {
        this.republishHuaweiEndpoint().catch((error: Error) => {
          hilog.warn(DOMAIN, TAG,
            'periodic endpoint publish failed: %{public}s', error.message);
        });
      }
      const now: number = Date.now();
      if (this.awaitingFirstHeartbeatAck) {
        if (firstAckTimedOut(now, this.firstHeartbeatSentAt,
          FIRST_HEARTBEAT_ACK_TIMEOUT_MS)) {
          this.repairStaleLink();
        }
      } else if (steadyAckTimedOut(now, this.lastHeartbeatAckAt,
        HEARTBEAT_ACK_TIMEOUT_MS, this.missedHeartbeatAcks,
        HEARTBEAT_MISS_LIMIT)) {
        this.repairStaleLink();
      } else if (this.lastHeartbeatAckAt > 0 &&
        now - this.lastHeartbeatAckAt >= HEARTBEAT_ACK_TIMEOUT_MS) {
        this.missedHeartbeatAcks += 1;
      }
    } else {
      this.handleLinkFailure('心跳写入失败，正在重连');
      return false;
    }
    return result > 0;
  }

  pauseHeartbeat(): void {
    this.heartbeatPaused = true;
    this.stopHeartbeat();
  }

  resumeHeartbeat(): void {
    this.heartbeatPaused = false;
    if (this.isConnected()) this.startHeartbeat();
  }

  private async startBackgroundTask(context: common.Context): Promise<void> {
    if (this.backgroundStarted) return;
    const info: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: 'com.example.blelive',
        abilityName: 'EntryAbility'
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    const agent: WantAgent = await wantAgent.getWantAgent(info);
    await backgroundTaskManager.startBackgroundRunning(
      context,
      ['bluetoothInteraction'],
      agent
    );
    this.backgroundStarted = true;
    hilog.info(DOMAIN, TAG, 'background bluetooth task started');
  }

  private async stopBackgroundTask(): Promise<void> {
    if (!this.backgroundStarted || this.context === null) return;
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
    } catch {
      // The system may already have reclaimed the task.
    }
    this.backgroundStarted = false;
  }

  private async startScan(): Promise<void> {
    if (this.gatt !== null || this.connected) return;
    await this.stopScanOnly();
    const scanner = ble.createBleScanner();
    this.scanner = scanner;
    scanner.on('BLEDeviceFind', (report: ble.ScanReport) => {
      if (this.scanner !== scanner || this.connected || this.connecting ||
        this.gatt !== null) return;
      for (const result of report.scanResult) {
        if (result.connectable && result.deviceId.length > 0) {
          const advertised: string = (result.deviceName ?? '').toUpperCase();
          if (this.pairedIphonePairCode.length > 0) {
            const expected: string =
              `XHBR-${this.pairedIphonePairCode}`.toUpperCase();
            if (!advertised.includes(expected)) {
              continue;
            }
          } else if (advertised.length > 0 &&
            !advertised.startsWith('XHBR')) {
            continue;
          }
          this.status = '发现 iPhone，正在连接';
          this.notifyState();
          this.connectTo(result.deviceId).catch((error: Error) => {
            this.handleLinkFailure('连接失败：' + error.message);
          });
          break;
        }
      }
    });
    const filter: ble.ScanFilter = { serviceUuid: SERVICE_UUID };
    const options: ble.ScanOptions = {
      interval: 500,
      dutyMode: ble.ScanDuty.SCAN_MODE_LOW_POWER,
      matchMode: ble.MatchMode.MATCH_MODE_AGGRESSIVE
    };
    await scanner.startScan([filter], options);
    if (this.scanner !== scanner) return;
    this.scanning = true;
    this.status = '正在寻找 iPhone 星河桥';
    this.notifyState();
    hilog.info(DOMAIN, TAG, 'scan started service=%{public}s', SERVICE_UUID);
  }

  private async connectTo(deviceId: string): Promise<void> {
    if (this.gatt !== null || this.connecting || this.connected) return;
    this.connecting = true;
    await this.stopScanOnly();
    const gatt = ble.createGattClientDevice(deviceId);
    this.gatt = gatt;
    this.clearConnectTimer();
    this.connectTimer = setTimeout(() => {
      if (this.gatt !== gatt || this.connected ||
        this.characteristic !== null) return;
      hilog.warn(DOMAIN, TAG,
        'gatt connect timeout device=%{public}s', deviceId);
      this.handleLinkFailure('连接超时，正在重新扫描');
    }, CONNECT_TIMEOUT_MS);
    gatt.on('BLEConnectionStateChange', (state: ble.BLEConnectionChangeState) => {
      if (this.gatt !== gatt) return;
      if (state.state === constant.ProfileConnectionState.STATE_CONNECTED) {
        this.connecting = false;
        this.clearConnectTimer();
        this.status = '蓝牙通道已建立，正在发现服务';
        this.notifyState();
        this.discoverServices(gatt).catch((error: Error) => {
          this.handleLinkFailure('服务发现失败：' + error.message);
        });
      } else if (state.state === constant.ProfileConnectionState.STATE_DISCONNECTED) {
        this.connecting = false;
        this.handleLinkFailure('连接断开，准备重连');
      }
    });
    try {
      gatt.connect();
    } catch (error) {
      this.handleLinkFailure('连接失败：' + (error as Error).message);
    }
  }

  private async discoverServices(gatt: ble.GattClientDevice): Promise<void> {
    if (this.gatt !== gatt || this.discoveryStartedForGatt === gatt) return;
    this.discoveryStartedForGatt = gatt;
    let services: ble.GattService[] = [];
    let found: ble.BLECharacteristic | null = null;
    for (let attempt: number = 0;
      attempt < SERVICE_DISCOVERY_ATTEMPTS; attempt += 1) {
      try {
        services = await gatt.getServices();
      } catch (error) {
        hilog.warn(DOMAIN, TAG,
          'get services failed attempt=%{public}d: %{public}s',
          attempt + 1, (error as Error).message);
        services = [];
      }
      if (this.gatt !== gatt) return;
      for (const service of services) {
        if (service.serviceUuid.toUpperCase() !== SERVICE_UUID) continue;
        for (const characteristic of service.characteristics) {
          if (characteristic.characteristicUuid.toUpperCase() === CHARACTERISTIC_UUID) {
            found = characteristic;
            break;
          }
        }
        if (found !== null) break;
      }
      if (found !== null) break;
      if (attempt + 1 < SERVICE_DISCOVERY_ATTEMPTS) {
        await this.delay(SERVICE_DISCOVERY_RETRY_MS);
      }
    }
    if (found === null) {
      throw new Error('未找到星河桥主特征（已重试' +
        SERVICE_DISCOVERY_ATTEMPTS + '次）');
    }
    this.characteristic = found;
    gatt.on('BLECharacteristicChange', (change: ble.BLECharacteristic) => {
      const bytes: Uint8Array =
        new Uint8Array(change.characteristicValue);
      if (bytes.length > 1 && bytes[0] === 0x05) {
        this.handlePairResultFrame(bytes.subarray(1));
        return;
      }
      if (bytes.length === 5 && bytes[0] === 0x31) {
        this.handleContentAck(bytes);
        return;
      }
      if (bytes.length === 5 && bytes[0] === 0x04) {
        const heartbeatSeq: number = bytes[1] |
          (bytes[2] << 8) |
          (bytes[3] << 16) |
          (bytes[4] << 24);
        this.handleHeartbeatAck(heartbeatSeq);
        return;
      }
      if (bytes.length > 1 && bytes[0] === 0x20) {
        try {
          const json: string = util.TextDecoder.create('utf-8')
            .decodeToString(bytes.subarray(1));
          CalendarResultFeed.shared().ingestControlFrame(json);
          BridgeChangeFeed.shared().ingestControlFrame(json);
          this.dispatchJsonContinuityEvent(bytes.subarray(1));
          hilog.info(DOMAIN, TAG,
            'control frame received bytes=%{public}d', bytes.length);
        } catch (error) {
          hilog.warn(DOMAIN, TAG,
            'control frame parse failed: %{public}s',
            (error as Error).message);
        }
        return;
      }
      if (bytes.length === 5 && bytes[0] === 3 &&
        this.continuityReadyListener !== null) {
        hilog.info(DOMAIN, TAG, 'continuity ready frame received');
        this.dispatchContinuityEvent({
          type: 'continuity.ready',
          port: 18081,
          added: 0,
          removed: 0,
          token: '',
          root: '',
          op: '',
          path: '',
          size: 0,
          mtime: 0,
          preview: ''
        });
        this.continuityReadyListener();
        return;
      }
      if (this.dispatchJsonContinuityEvent(bytes)) return;
      const listener = this.frameListener;
      if (listener !== null) {
        listener(bytes);
      }
    });
    try {
      await gatt.setCharacteristicChangeNotification(found, true);
    } catch (error) {
      throw new Error('订阅通知失败：' + (error as Error).message);
    }
    if (this.gatt !== gatt) return;
    const pairPromise = this.waitForPairResult(2500);
    try {
      await this.sendPairRequest(gatt, found);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'ble pair request failed: %{public}s',
        (error as Error).message);
    }
    const pairResult = await pairPromise;
    if (this.gatt !== gatt) return;
    if (pairResult === null) {
      this.abortForPairingConflict(
        'iPhone 未确认配对，请先在 iPhone 点开始连接'
      );
      return;
    }
    if (!pairResult.ok) {
      const ownerName = pairResult.pairedName.length > 0
        ? pairResult.pairedName
        : '另一台华为';
      this.abortForPairingConflict(
        `iPhone 已与 ${ownerName} 配对，请先在 iPhone 解除配对`
      );
      return;
    }
    this.applyPairResult(pairResult);
    this.lastEndpointReadBlocked = false;
    const endpointReady: boolean = await this.exchangeEndpointConfig(gatt, found);
    if (this.gatt !== gatt) return;
    if (!endpointReady) {
      if (this.lastEndpointReadBlocked) {
        this.abortForPairingConflict('iPhone 已被其他华为占用，请先解除配对');
        return;
      }
      throw new Error('读取 iPhone endpoint 失败');
    }
    this.rememberIphonePairing();
    this.connected = false;
    this.lastHeartbeatAckAt = 0;
    this.awaitingFirstHeartbeatAck = true;
    this.firstHeartbeatSentAt = 0;
    this.missedHeartbeatAcks = 0;
    // Leave a gap between GATT sessions so a delayed ACK from the previous
    // connection cannot satisfy the new one.
    this.heartbeatSeq = (this.heartbeatSeq + 16) >>> 0;
    if (this.heartbeatSeq === 0) this.heartbeatSeq = 1;
    this.status = '蓝牙链路已建立，正在等待 iPhone 心跳确认';
    this.startHeartbeat();
    this.notifyState();
    hilog.info(DOMAIN, TAG,
      'gatt ready services=%{public}d waiting for first heartbeat ack',
      services.length);
  }

  private dispatchJsonContinuityEvent(bytes: Uint8Array): boolean {
    if (bytes.length < 2 || bytes[0] !== 0x7b) return false;
    try {
      const text: string = util.TextDecoder.create('utf-8')
        .decodeToString(bytes);
      const raw = JSON.parse(text) as Record<string, Object>;
      const type: string = this.textValue(raw['type']);
      if (type !== 'continuity.ready' &&
        type !== 'gallery.changed' &&
        type !== 'files.changed' &&
        type !== 'clipboard.changed') {
        return false;
      }
      const event: BleContinuityEvent = {
        type,
        port: this.numberValue(raw['port']),
        added: this.numberValue(raw['added']),
        removed: this.numberValue(raw['removed']),
        token: this.textValue(raw['token']),
        root: this.textValue(raw['root']),
        op: this.textValue(raw['op']),
        path: this.textValue(raw['path']),
        size: this.numberValue(raw['size']),
        mtime: this.numberValue(raw['mtime']),
        preview: this.textValue(raw['preview'])
      };
      this.dispatchContinuityEvent(event);
      if (type === 'continuity.ready' &&
        this.continuityReadyListener !== null) {
        this.continuityReadyListener();
      }
      hilog.info(DOMAIN, TAG,
        'continuity event type=%{public}s path=%{public}s',
        event.type, event.path);
      return true;
    } catch {
      return false;
    }
  }

  private dispatchContinuityEvent(event: BleContinuityEvent): void {
    const listeners: BleContinuityEventListener[] =
      this.continuityEventListeners.slice();
    for (let i = 0; i < listeners.length; i += 1) {
      try {
        listeners[i](event);
      } catch (error) {
        hilog.warn(DOMAIN, TAG,
          'continuity event listener failed: %{public}s',
          (error as Error).message);
      }
    }
  }

  private textValue(value: Object | undefined): string {
    if (value === undefined || value === null) return '';
    return `${value}`;
  }

  private numberValue(value: Object | undefined): number {
    if (value === undefined || value === null) return 0;
    const parsed: number = Number(`${value}`);
    return Number.isFinite(parsed) ? parsed : 0;
  }

  /**
   * BLE 不只是心跳：iPhone 的 GATT 特征同时承载当前 Wi-Fi IP 和各功能端口。
   * 连接后读一次，网络切换重连时会自动刷新，不再依赖二维码写死 IP。
   */
  private async exchangeEndpointConfig(
    gatt: ble.GattClientDevice,
    characteristic: ble.BLECharacteristic
  ): Promise<boolean> {
    let text: string = '';
    let config: IphoneEndpointConfig | null = null;
    // HarmonyOS occasionally returns a stale tail on a short GATT read.
    // Retry and parse the first complete JSON object instead of trusting
    // the whole characteristic buffer.
    for (let attempt: number = 0; attempt < 3; attempt++) {
      try {
        const read: ble.BLECharacteristic =
          await gatt.readCharacteristicValue(characteristic);
        const bytes: Uint8Array =
          new Uint8Array(read.characteristicValue);
        if (bytes.length > 0 && bytes[0] !== 0x7B) {
          config = this.parseBinaryEndpoint(bytes);
          text = `binary:${bytes.length}`;
        } else {
          text = util.TextDecoder.create('utf-8')
            .decodeToString(bytes);
          config = this.parseEndpoint(text);
        }
      } catch (error) {
        config = null;
        const message: string = (error as Error).message;
        const lower: string = message.toLowerCase();
        if (lower.includes('gatt read forbiden') ||
          lower.includes('gatt read forbidden') ||
          lower.includes('insufficient authentication')) {
          this.lastEndpointReadBlocked = true;
        }
        hilog.warn(DOMAIN, TAG,
          'iphone endpoint read attempt=%{public}d failed: %{public}s',
          attempt + 1, message);
      }
      if (config !== null) break;
      hilog.warn(DOMAIN, TAG,
        'iphone endpoint parse attempt=%{public}d len=%{public}d tail=%{public}s',
        attempt + 1, text.length,
        text.substring(Math.max(0, text.length - 48)));
      await this.delay(120);
    }
    if (config === null) {
      hilog.warn(DOMAIN, TAG, 'iphone endpoint parse failed len=%{public}d',
        text.length);
      return false;
    }
    this.lastEndpoint = config;
    await this.saveEndpoint(config);
    if (this.endpointListener !== null) {
      this.endpointListener(config);
    }
    hilog.info(DOMAIN, TAG,
      'iphone endpoint ip=%{public}s continuity=%{public}d',
      config.ip, config.continuityPort);
    const published: boolean =
      await this.publishHuaweiEndpoint(gatt, characteristic);
    if (!published) {
      hilog.warn(DOMAIN, TAG, 'huawei endpoint publish incomplete');
    }
    return true;
  }

  private async sendPairRequest(
    gatt: ble.GattClientDevice,
    characteristic: ble.BLECharacteristic
  ): Promise<void> {
    const payload: string = JSON.stringify({
      type: 'blePair',
      deviceId: this.localDeviceId,
      deviceName: this.localDeviceName,
      requestedAt: Date.now()
    });
    const textBytes: Uint8Array =
      new util.TextEncoder('utf-8').encodeInto(payload);
    const encoded: ArrayBuffer = new ArrayBuffer(textBytes.length);
    new Uint8Array(encoded).set(textBytes);
    const value: ble.BLECharacteristic = {
      serviceUuid: characteristic.serviceUuid,
      characteristicUuid: characteristic.characteristicUuid,
      characteristicValue: encoded,
      descriptors: characteristic.descriptors,
      properties: characteristic.properties
    };
    await gatt.writeCharacteristicValue(value, ble.GattWriteType.WRITE);
    hilog.info(DOMAIN, TAG, 'ble pair request sent device=%{public}s',
      this.localDeviceId);
  }

  private waitForPairResult(timeoutMs: number): Promise<BlePairResult | null> {
    return new Promise<BlePairResult | null>(
      (resolve: (result: BlePairResult | null) => void): void => {
        let settled: boolean = false;
        const timer: number = setTimeout((): void => {
          if (settled) return;
          settled = true;
          this.pairResultWaiter = null;
          resolve(null);
        }, timeoutMs);
        this.pairResultWaiter = (result: BlePairResult | null): void => {
          if (settled) return;
          settled = true;
          clearTimeout(timer);
          this.pairResultWaiter = null;
          resolve(result);
        };
      }
    );
  }

  private handlePairResultFrame(payload: Uint8Array): void {
    if (payload.length >= 1 && payload[0] !== 0x7B) {
      const ok: boolean = payload[0] === 0x01;
      const result: BlePairResult = {
        ok,
        reason: ok ? '' : 'busy',
        iphoneDeviceId: '',
        iphoneDeviceName: '',
        pairCode: '',
        pairedName: ''
      };
      const waiter = this.pairResultWaiter;
      if (waiter !== null) {
        waiter(result);
      }
      hilog.info(DOMAIN, TAG, 'ble pair result ok=%{public}s', `${ok}`);
      return;
    }
    try {
      const text: string = util.TextDecoder.create('utf-8')
        .decodeToString(payload);
      const raw = JSON.parse(text) as Record<string, Object>;
      const result: BlePairResult = {
        ok: `${raw['ok'] ?? ''}` === 'true',
        reason: `${raw['reason'] ?? ''}`,
        iphoneDeviceId: `${raw['iphoneDeviceId'] ?? ''}`.trim(),
        iphoneDeviceName: `${raw['iphoneDeviceName'] ?? ''}`.trim(),
        pairCode: `${raw['pairCode'] ?? ''}`.trim().toUpperCase(),
        pairedName: `${raw['pairedName'] ?? ''}`.trim()
      };
      const waiter = this.pairResultWaiter;
      if (waiter !== null) {
        waiter(result);
      }
      hilog.info(DOMAIN, TAG,
        'ble pair result ok=%{public}s paired=%{public}s',
        `${result.ok}`, result.pairedName);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'ble pair result parse failed: %{public}s',
        (error as Error).message);
    }
  }

  private applyPairResult(result: BlePairResult): void {
    if (!result.ok) return;
    if (result.iphoneDeviceId.length > 0) {
      this.pairedIphoneDeviceId = result.iphoneDeviceId;
    }
    if (result.iphoneDeviceName.length > 0) {
      this.pairedIphoneName = result.iphoneDeviceName;
    }
    if (result.pairCode.length > 0) {
      this.pairedIphonePairCode = result.pairCode;
    }
    this.savePairing().catch((error: Error) => {
      hilog.warn(DOMAIN, TAG, 'save pair result failed: %{public}s',
        error.message);
    });
  }

  private rememberIphonePairing(): void {
    const endpoint = this.lastEndpoint;
    if (endpoint === null || this.pairedIphoneDeviceId.length > 0) return;
    this.pairedIphoneDeviceId = endpoint.deviceId.length > 0
      ? endpoint.deviceId
      : `iphone-${endpoint.pairCode}`;
    this.pairedIphoneName = endpoint.deviceName ?? 'iPhone';
    this.pairedIphonePairCode =
      (endpoint.pairCode ?? '').trim().toUpperCase();
    this.savePairing().catch((error: Error) => {
      hilog.warn(DOMAIN, TAG, 'save endpoint pairing failed: %{public}s',
        error.message);
    });
  }

  private abortForPairingConflict(message: string): void {
    this.connected = false;
    this.awaitingFirstHeartbeatAck = false;
    this.firstHeartbeatSentAt = 0;
    this.missedHeartbeatAcks = 0;
    this.lastHeartbeatAckAt = 0;
    this.stopHeartbeat();
    this.closeClient();
    this.status = message;
    this.notifyState();
    hilog.warn(DOMAIN, TAG, 'pairing conflict: %{public}s', message);
  }

  /**
   * Re-read the iPhone endpoint without reconnecting GATT. Wi-Fi can change
   * while the BLE link stays up; polling the characteristic lets the pull
   * path pick up the new iPhone IP within one retry cycle.
   */
  async refreshIphoneEndpoint(): Promise<IphoneEndpointConfig | null> {
    const gatt: ble.GattClientDevice | null = this.gatt;
    const characteristic: ble.BLECharacteristic | null = this.characteristic;
    if (gatt === null || characteristic === null || !this.connected) {
      return this.lastEndpoint;
    }
    await this.exchangeEndpointConfig(gatt, characteristic);
    return this.lastEndpoint;
  }

  async refreshNetworkEndpoint(): Promise<boolean> {
    if (this.networkRefreshBusy || !this.isConnected()) return false;
    const gatt: ble.GattClientDevice | null = this.gatt;
    const characteristic: ble.BLECharacteristic | null = this.characteristic;
    if (gatt === null || characteristic === null) return false;
    this.networkRefreshBusy = true;
    try {
      return await this.exchangeEndpointConfig(gatt, characteristic);
    } finally {
      this.networkRefreshBusy = false;
    }
  }

  private installNetworkChangeListener(): void {
    if (this.networkListenerInstalled) return;
    this.networkListenerInstalled = true;
    try {
      const netConnection: connection.NetConnection =
        connection.createNetConnection();
      this.netConnection = netConnection;
      netConnection.on('netAvailable', (_net: connection.NetHandle): void => {
        this.scheduleNetworkEndpointRefresh('netAvailable');
      });
      netConnection.on('netLost', (_net: connection.NetHandle): void => {
        this.scheduleNetworkEndpointRefresh('netLost');
      });
      netConnection.on('netConnectionPropertiesChange',
        (_info: connection.NetConnectionPropertyInfo): void => {
          this.scheduleNetworkEndpointRefresh('propertiesChange');
        });
      netConnection.register((error: BusinessError): void => {
        if (error !== undefined && error !== null) {
          hilog.warn(DOMAIN, TAG,
            'network listener register failed: %{public}s', error.message);
        }
      });
      hilog.info(DOMAIN, TAG, 'network endpoint listeners installed');
    } catch (error) {
      hilog.warn(DOMAIN, TAG,
        'network listener install failed: %{public}s',
        (error as Error).message);
    }
  }

  private scheduleNetworkEndpointRefresh(reason: string): void {
    if (this.stopped) return;
    if (this.networkRefreshTimer !== -1) {
      clearTimeout(this.networkRefreshTimer);
    }
    this.networkRefreshTimer = setTimeout(() => {
      this.networkRefreshTimer = -1;
      hilog.info(DOMAIN, TAG,
        'network changed reason=%{public}s, refreshing endpoint', reason);
      this.refreshNetworkEndpoint().catch((error: Error) => {
        hilog.warn(DOMAIN, TAG,
          'network endpoint refresh failed: %{public}s', error.message);
      });
    }, 800);
  }

  private extractJsonObject(text: string): string {
    const start: number = text.indexOf('{');
    if (start < 0) return text;
    let depth: number = 0;
    let inString: boolean = false;
    let escaped: boolean = false;
    for (let i: number = start; i < text.length; i++) {
      const ch: string = text.charAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch === '\\') {
          escaped = true;
        } else if (ch === '"') {
          inString = false;
        }
        continue;
      }
      if (ch === '"') {
        inString = true;
      } else if (ch === '{') {
        depth++;
      } else if (ch === '}') {
        depth--;
        if (depth === 0) return text.substring(start, i + 1);
      }
    }
    return text.substring(start);
  }

  private parseEndpoint(text: string): IphoneEndpointConfig | null {
    try {
      const raw = JSON.parse(this.extractJsonObject(text)) as
        Record<string, Object>;
      const ip: string = `${raw['i'] ?? raw['ip'] ?? ''}`.trim();
      const token: string = `${raw['t'] ?? raw['token'] ?? ''}`.trim();
      const continuityPort: number =
        Number(raw['c'] ?? raw['continuityPort'] ?? 18081);
      if (ip.length === 0 || ip === '-' || token.length === 0 ||
        !Number.isFinite(continuityPort) || continuityPort <= 0) {
        return null;
      }
      return {
        ip,
        continuityPort,
        clipboardPort: Number(raw['b'] ?? raw['clipboardPort'] ?? 18082),
        galleryPort: Number(raw['g'] ?? raw['galleryPort'] ?? 18080),
        filesPort: Number(raw['f'] ?? raw['filesPort'] ?? 18083),
        token,
        deviceId: `${raw['d'] ?? raw['deviceId'] ?? ''}`.trim(),
        deviceName: `${raw['n'] ?? raw['deviceName'] ?? ''}`.trim(),
        pairCode: `${raw['p'] ?? raw['pairCode'] ?? ''}`.trim()
      };
    } catch {
      return null;
    }
  }

  private parseBinaryEndpoint(bytes: Uint8Array): IphoneEndpointConfig | null {
    if (bytes.length < 26 || bytes[0] !== 0x01) return null;
    const port = (offset: number): number =>
      bytes[offset] | (bytes[offset + 1] << 8);
    const ip: string = `${bytes[2]}.${bytes[3]}.${bytes[4]}.${bytes[5]}`;
    const token: string = this.ascii(bytes, 14, 8);
    const pairCode: string = this.ascii(bytes, 22, 4).toUpperCase();
    const continuityPort: number = port(6);
    if (token.length === 0 || continuityPort <= 0) {
      hilog.warn(DOMAIN, TAG,
        'binary endpoint invalid version=%{public}d ip=%{public}s token_len=%{public}d continuity=%{public}d',
        bytes[0], ip, token.length, continuityPort);
      return null;
    }
    return {
      ip: ip === '0.0.0.0' ? '' : ip,
      continuityPort,
      clipboardPort: port(8),
      galleryPort: port(10),
      filesPort: port(12),
      token,
      deviceId: `iphone-${pairCode}`,
      deviceName: 'iPhone',
      pairCode
    };
  }

  private ascii(bytes: Uint8Array, offset: number, length: number): string {
    let result: string = '';
    for (let i: number = 0; i < length; i += 1) {
      const value: number = bytes[offset + i];
      if (value === 0) break;
      result += String.fromCharCode(value);
    }
    return result;
  }

  private async saveEndpoint(config: IphoneEndpointConfig): Promise<void> {
    if (this.context === null) return;
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      await store.put(KEY_DIRECT_HOST, config.ip);
      await store.put(KEY_DIRECT_PORT, config.continuityPort);
      await store.put(KEY_DIRECT_TOKEN, config.token);
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'save endpoint failed: %{public}s',
        (error as Error).message);
    }
  }

  /**
   * 反向把华为当前局域网地址写给 iPhone，供分享扩展在需要直推/调试时使用。
   * 接续主链路不依赖它，但网络切换后它会让 iPhone 侧同步更新。
   */
  async republishHuaweiEndpoint(): Promise<boolean> {
    const gatt: ble.GattClientDevice | null = this.gatt;
    const characteristic: ble.BLECharacteristic | null = this.characteristic;
    if (gatt === null || characteristic === null || !this.connected) {
      return false;
    }
    return this.publishHuaweiEndpoint(gatt, characteristic);
  }

  private async publishHuaweiEndpoint(
    gatt: ble.GattClientDevice,
    characteristic: ble.BLECharacteristic
  ): Promise<boolean> {
    const peerIP: string = this.lastEndpoint !== null
      ? this.lastEndpoint.ip
      : '';
    const publishedIP: string = await chooseLocalIP(peerIP);
    if (publishedIP.length === 0) {
      hilog.warn(DOMAIN, TAG,
        'huawei endpoint skipped: no same-subnet usable LAN address peer=%{public}s',
        peerIP);
      return false;
    }
    const payload: string = JSON.stringify({
      type: 'huaweiEndpoint',
      ip: publishedIP,
      port: 18081,
      clipboardPort: 18082,
      filesPort: 18085,
      calendarPort: 18086,
      token: 'xhbr2026',
      deviceId: 'huawei-demo',
      updatedAt: Date.now()
    });
    const textBytes: Uint8Array =
      new util.TextEncoder('utf-8').encodeInto(payload);
    const encoded: ArrayBuffer = new ArrayBuffer(textBytes.length);
    new Uint8Array(encoded).set(textBytes);
    const value: ble.BLECharacteristic = {
      serviceUuid: characteristic.serviceUuid,
      characteristicUuid: characteristic.characteristicUuid,
      characteristicValue: encoded,
      descriptors: characteristic.descriptors,
      properties: characteristic.properties
    };
    try {
      await gatt.writeCharacteristicValue(value, ble.GattWriteType.WRITE);
      hilog.info(DOMAIN, TAG,
        'huawei endpoint published ip=%{public}s continuity=18081 clipboard=18082 files=18085 calendar=18086',
        publishedIP);
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'publish huawei endpoint failed: %{public}s',
        (error as Error).message);
      return false;
    }
  }

  private async flushPendingContentPushes(): Promise<boolean> {
    if (this.flushingContentPushes || !this.isConnected() ||
      this.pendingContentPushes.length === 0) {
      return false;
    }
    this.flushingContentPushes = true;
    try {
      const snapshot: BleContentPush[] = this.pendingContentPushes.slice();
      for (let i = 0; i < snapshot.length; i += 1) {
        const push: BleContentPush = snapshot[i];
        const json: string = this.contentPushJson(push);
        if (json.length === 0) {
          // A single oversized URL must not become a permanent queue head.
          // Drop only that event and keep delivering later content.
          this.pendingContentPushes = this.pendingContentPushes.filter(
            (item: BleContentPush): boolean => item.eventId !== push.eventId
          );
          this.persistPendingContentPushes();
          this.status = 'BLE 内容帧过大，已跳过一条';
          hilog.warn(DOMAIN, TAG,
            'content push too large, dropped id=%{public}s kind=%{public}s',
            push.eventId, push.kind);
          continue;
        }
        const textBytes: Uint8Array =
          new util.TextEncoder('utf-8').encodeInto(json);
        if (textBytes.length + 1 > 512) {
          this.pendingContentPushes = this.pendingContentPushes.filter(
            (item: BleContentPush): boolean => item.eventId !== push.eventId
          );
          this.persistPendingContentPushes();
          this.status = 'BLE 内容帧超过 512 字节，已跳过一条';
          hilog.warn(DOMAIN, TAG,
            'content push over 512 bytes, dropped id=%{public}s bytes=%{public}d',
            push.eventId, textBytes.length + 1);
          continue;
        }
        const frame: ArrayBuffer = new ArrayBuffer(textBytes.length + 1);
        const bytes: Uint8Array = new Uint8Array(frame);
        bytes[0] = 0x30;
        bytes.set(textBytes, 1);
        const sent: boolean =
          await this.writeRawCharacteristic(frame, 'content_push');
        if (!sent) return false;
        this.pendingContentPushes = this.pendingContentPushes.filter(
          (item: BleContentPush): boolean => item.eventId !== push.eventId
        );
        this.persistPendingContentPushes();
        hilog.info(DOMAIN, TAG,
          'content push sent id=%{public}s kind=%{public}s bytes=%{public}d',
          push.eventId, push.kind, textBytes.length + 1);
      }
      return true;
    } finally {
      this.flushingContentPushes = false;
    }
  }

  private contentPushJson(push: BleContentPush): string {
    let value: string = push.value;
    let title: string = push.title;
    let eventId: string = push.eventId;
    const encoder: util.TextEncoder = new util.TextEncoder('utf-8');
    const bytes = (text: string): number =>
      encoder.encodeInto(text).length;
    const build = (
      withCreatedAt: boolean,
      titleText: string,
      id: string
    ): string => {
      const payload: ContentPushPayload = {
        type: 'continuity.push',
        eventId: id,
        kind: push.kind,
        value,
        title: titleText
      };
      if (withCreatedAt) payload.createdAt = push.createdAt;
      if (push.deliveryId !== undefined && push.deliveryId > 0) {
        payload.deliveryId = push.deliveryId;
      }
      return JSON.stringify(payload);
    };

    // iOS negotiates a small GATT payload. The previous 226-byte Bilibili
    // frame was acknowledged by the HarmonyOS stack but never reached the
    // iPhone handler, so keep the frame below 180 bytes and preserve the URL.
    const maxBytes: number = 180;
    let json: string = build(true, title, eventId);
    if (bytes(json) + 1 <= maxBytes) return json;
    json = build(false, title, eventId);
    if (bytes(json) + 1 <= maxBytes) return json;

    for (let i = 0; i < 4 && title.length > 0; i += 1) {
      title = title.substring(
        0,
        Math.max(0, Math.floor(title.length * 0.7))
      );
      json = build(false, title, eventId);
      if (bytes(json) + 1 <= maxBytes) return json;
    }

    const shortId: string =
      'h' + eventId.substring(Math.max(0, eventId.length - 8));
    json = build(false, title, shortId);
    if (bytes(json) + 1 <= maxBytes) return json;

    if (push.kind !== 'text') return '';
    while (value.length > 0 && bytes(json) + 1 > maxBytes) {
      value = value.substring(
        0,
        Math.max(0, Math.floor(value.length * 0.8))
      );
      json = build(false, title, shortId);
    }
    return value.length > 0 ? json : '';
  }

  private async writeRawCharacteristic(
    frame: ArrayBuffer,
    label: string
  ): Promise<boolean> {
    const gatt: ble.GattClientDevice | null = this.gatt;
    const characteristic: ble.BLECharacteristic | null = this.characteristic;
    if (!this.connected || gatt === null || characteristic === null) {
      return false;
    }
    const value: ble.BLECharacteristic = {
      serviceUuid: characteristic.serviceUuid,
      characteristicUuid: characteristic.characteristicUuid,
      characteristicValue: frame,
      descriptors: characteristic.descriptors,
      properties: characteristic.properties
    };
    const waitStartedAt: number = Date.now();
    while (this.writeInFlight && Date.now() - waitStartedAt < 2000) {
      await new Promise<void>((resolve: () => void) => {
        setTimeout(resolve, 50);
      });
    }
    this.writeInFlight = true;
    try {
      for (let attempt = 0; attempt < 3; attempt += 1) {
        try {
          await gatt.writeCharacteristicValue(
            value,
            ble.GattWriteType.WRITE
          );
          return true;
        } catch (error) {
          const message: string = (error as Error).message;
          const retryable: boolean =
            message.toLowerCase().includes('busy') ||
            message.toLowerCase().includes('previous callback') ||
            message.toLowerCase().includes('operation failed');
          if (retryable && attempt < 2) {
            await new Promise<void>((resolve: () => void) => {
              setTimeout(resolve, 300);
            });
            continue;
          }
          this.status = `${label} 写入失败：${message}`;
          this.notifyState();
          return false;
        }
      }
      return false;
    } finally {
      this.writeInFlight = false;
    }
  }

  private startHeartbeat(): void {
    this.stopHeartbeat();
    if (this.heartbeatPaused) return;
    this.heartbeat().catch((error: Error) => {
      hilog.warn(DOMAIN, TAG, 'heartbeat failed: %{public}s', error.message);
    });
    this.heartbeatTimer = setInterval(() => {
      this.heartbeat().catch((error: Error) => {
        hilog.warn(DOMAIN, TAG, 'heartbeat failed: %{public}s', error.message);
      });
    }, HEARTBEAT_MS);
  }

  private stopHeartbeat(): void {
    if (this.heartbeatTimer !== -1) {
      clearInterval(this.heartbeatTimer);
      this.heartbeatTimer = -1;
    }
  }

  private scheduleReconnect(): void {
    if (this.stopped || this.reconnectTimer !== -1) return;
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      if (this.stopped || this.connected || this.connecting ||
        this.scanning || this.repairingLink) return;
      this.closeClient();
      this.startScan().catch((error: Error) => {
        this.status = '重新扫描失败：' + error.message;
        this.notifyState();
      });
    }, RECONNECT_DELAY_MS);
  }

  private async stopScanOnly(): Promise<void> {
    const scanner = this.scanner;
    this.scanner = null;
    this.scanning = false;
    if (scanner === null) return;
    try {
      await scanner.stopScan();
    } catch {
      // Scan may already be stopped by the system.
    }
    try {
      scanner.off('BLEDeviceFind');
    } catch {
      // Listener may already be detached.
    }
  }

  private closeClient(): void {
    this.clearConnectTimer();
    const gatt = this.gatt;
    this.gatt = null;
    this.characteristic = null;
    this.discoveryStartedForGatt = null;
    this.connecting = false;
    this.connected = false;
    if (gatt !== null) {
      try {
        gatt.disconnect();
      } catch {
        // Already disconnected.
      }
      try {
        gatt.close();
      } catch {
        // Already closed.
      }
    }
  }

  private clearConnectTimer(): void {
    if (this.connectTimer !== -1) {
      clearTimeout(this.connectTimer);
      this.connectTimer = -1;
    }
  }

  private delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(resolve, ms);
    });
  }

  private handleHeartbeatAck(seq: number): void {
    if (!isPlausibleHeartbeatAck(seq, this.heartbeatSeq)) {
      hilog.warn(DOMAIN, TAG,
        'heartbeat ack ignored stale seq=%{public}d latest=%{public}d',
        seq, this.heartbeatSeq);
      return;
    }
    this.lastHeartbeatAckAt = Date.now();
    this.missedHeartbeatAcks = 0;
    if (this.awaitingFirstHeartbeatAck || !this.connected) {
      this.awaitingFirstHeartbeatAck = false;
      this.connected = true;
      this.status = '已连接 iPhone 星河桥';
      this.notifyState();
      hilog.info(DOMAIN, TAG,
        'link ready after first heartbeat ack seq=%{public}d', seq);
      this.flushPendingContentPushes().catch((error: Error) => {
        hilog.warn(DOMAIN, TAG,
          'flush content pushes failed: %{public}s', error.message);
      });
    }
    hilog.info(DOMAIN, TAG,
      'heartbeat ack received seq=%{public}d', seq);
  }

  private handleLinkFailure(message: string): void {
    hilog.warn(DOMAIN, TAG, 'link failure: %{public}s', message);
    this.connected = false;
    this.awaitingFirstHeartbeatAck = false;
    this.firstHeartbeatSentAt = 0;
    this.missedHeartbeatAcks = 0;
    this.lastHeartbeatAckAt = 0;
    this.stopHeartbeat();
    if (this.reconnectTimer !== -1) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
    this.closeClient();
    this.status = message;
    this.notifyState();
  }

  private repairStaleLink(): void {
    if (this.repairingLink || this.stopped) return;
    this.repairingLink = true;
    hilog.warn(DOMAIN, TAG,
      'heartbeat ack timeout, reconnecting stale link');
    this.connected = false;
    this.awaitingFirstHeartbeatAck = false;
    this.firstHeartbeatSentAt = 0;
    this.missedHeartbeatAcks = 0;
    this.lastHeartbeatAckAt = 0;
    this.stopHeartbeat();
    if (this.reconnectTimer !== -1) {
      clearTimeout(this.reconnectTimer);
      this.reconnectTimer = -1;
    }
    this.closeClient();
    this.status = '蓝牙链路无响应，请手动重新连接';
    this.notifyState();
    this.repairingLink = false;
  }

  private notifyState(): void {
    for (const listener of this.stateListeners) {
      listener(this.connected, this.status);
    }
  }
}
