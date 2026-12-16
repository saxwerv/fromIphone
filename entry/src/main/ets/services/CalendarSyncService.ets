import { common } from '@kit.AbilityKit';
import { BleLinkService, IphoneEndpointConfig } from '../BleLinkService';
import {
  CalendarBridgeClient,
  CalendarEventPayload,
  NearFieldEvent,
  NearFieldReadResult,
  CalendarSendResult
} from './CalendarBridgeClient';
import { LocalCalendarSync, SyncSummary } from './LocalCalendarSync';

/** syncToLocal 的返回结构（ArkTS 要求显式接口，不能用内联对象类型）。 */
export interface SyncToLocalResult {
  read: NearFieldReadResult;
  sync: SyncSummary | null;
}

/**
 * 日程同步适配层（华为侧）。
 *
 * 职责：
 * - 自动从 BLE 的 lastEndpoint 拿 iPhone IP，避免手输；
 * - 封装 Calender 工程移植过来的 CalendarBridgeClient（HTTP 增删改读）
 *   和 LocalCalendarSync（写回华为本机日历）；
 * - 把「拉取 + 写回」组合成一步 syncToLocal()。
 *
 * 新建日程仍走 BLE 0x40（CalendarCommandService），不在这里。
 */
export class CalendarSyncService {
  private static instance: CalendarSyncService = new CalendarSyncService();
  private client: CalendarBridgeClient = new CalendarBridgeClient();
  private localSync: LocalCalendarSync = new LocalCalendarSync();

  static get shared(): CalendarSyncService {
    return CalendarSyncService.instance;
  }

  /** 从 BLE 端点拿 iPhone IP；未连接或未交换端点时返回空串。 */
  getIp(): string {
    const endpoint: IphoneEndpointConfig | null = BleLinkService.shared.lastEndpoint;
    if (endpoint === null || !endpoint.ip || endpoint.ip.length === 0) {
      return '';
    }
    return endpoint.ip;
  }

  /** 若 BLE 尚未交换端点，尝试主动刷新一次再取。 */
  async refreshIp(): Promise<string> {
    let ip = this.getIp();
    if (ip.length > 0) return ip;
    try {
      await BleLinkService.shared.refreshNetworkEndpoint();
    } catch {
      // 刷新失败就保持空串，由调用方提示用户
    }
    return this.getIp();
  }

  /** 健康检查：iPhone 18084 服务是否可达。 */
  async ping(ip: string): Promise<boolean> {
    return await this.client.ping(ip);
  }

  /** 新建一条日程（HTTP 通道，BLE 新建请用 CalendarCommandService）。 */
  async create(ip: string, payload: CalendarEventPayload): Promise<CalendarSendResult> {
    return await this.client.sendEvent(ip, payload);
  }

  /** 按 uid 修改日程。 */
  async update(ip: string, payload: CalendarEventPayload): Promise<CalendarSendResult> {
    return await this.client.updateEvent(ip, payload);
  }

  /** 按 uid 删除日程。 */
  async remove(ip: string, uid: string): Promise<CalendarSendResult> {
    return await this.client.deleteEvent(ip, uid);
  }

  /** 拉取时间范围内的日程。from/to 用 ISO8601（带时区偏移）。 */
  async fetch(ip: string, fromISO: string, toISO: string): Promise<NearFieldReadResult> {
    return await this.client.fetchEvents(ip, fromISO, toISO);
  }

  /** 动态申请日历读写权限。 */
  async ensurePermission(context: common.UIAbilityContext): Promise<boolean> {
    return await this.localSync.requestPermission(context);
  }

  /** 把一批 iPhone 日程写回华为本机默认日历（带 uid 幂等）。 */
  async writeBack(
    context: common.UIAbilityContext,
    events: NearFieldEvent[]
  ): Promise<SyncSummary> {
    return await this.localSync.syncEvents(context, events);
  }

  /**
   * 全量对账：iPhone 把时间窗口内全部日程推过来，华为侧 upsert + 删除窗口内多余。
   * 用于 iOS 日历变更自动同步（iPhone → 华为 单向）。
   */
  async reconcile(
    context: common.UIAbilityContext,
    events: NearFieldEvent[],
    windowStartMs: number,
    windowEndMs: number
  ): Promise<SyncSummary> {
    const granted: boolean = await this.ensurePermission(context);
    if (!granted) {
      return {
        ok: false,
        message: '日历读写权限未授予',
        added: 0, updated: 0, skipped: 0, failed: 0, deleted: 0
      };
    }
    return await this.localSync.reconcileEvents(
      context, events, windowStartMs, windowEndMs
    );
  }

  /** 一步到位：拉取 iPhone 日程 → 写回华为日历。返回两步结果。 */
  async syncToLocal(
    context: common.UIAbilityContext,
    ip: string,
    fromISO: string,
    toISO: string
  ): Promise<SyncToLocalResult> {
    const read: NearFieldReadResult = await this.fetch(ip, fromISO, toISO);
    const denied: SyncSummary = {
      ok: false,
      message: '日历读写权限未授予',
      added: 0,
      updated: 0,
      skipped: 0,
      failed: 0,
      deleted: 0
    };
    if (!read.ok) {
      const failed: SyncToLocalResult = { read: read, sync: null };
      return failed;
    }
    const granted: boolean = await this.ensurePermission(context);
    if (!granted) {
      const noPerm: SyncToLocalResult = { read: read, sync: denied };
      return noPerm;
    }
    const sync: SyncSummary = await this.writeBack(context, read.events);
    const done: SyncToLocalResult = { read: read, sync: sync };
    return done;
  }
}

/** 把 Date 格式化成带 +08:00 偏移的 ISO8601（复用客户端实现）。 */
export function toISOStringLocal(date: Date): string {
  return CalendarBridgeClient.toISOStringLocal(date);
}
