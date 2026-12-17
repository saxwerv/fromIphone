import { calendarManager } from '@kit.CalendarKit';
import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { NearFieldEvent, CalendarBridgeClient } from './CalendarBridgeClient';

const DOMAIN: number = 0x0008;
const TAG: string = 'XHBR-CAL-SYNC';

/**
 * 把 iPhone（近场拉取）的日程同步进华为本机系统日历。
 *
 * 设计要点：
 * - 写入系统「默认日历」（用户已选：不新建专用日历）。
 * - 幂等：每条日程的 description 末尾埋一个不可见标记 [xhbid:<uid>]，
 *   同步前按标题+时间窗口查出已有事件，带同一标记的视为同一条 → updateEvent，否则 addEvent。
 *   （HarmonyOS 的 Event.identifier 不支持自定义写入，故用 description 标记做稳定键。）
 * - 权限：READ_CALENDAR + WRITE_CALENDAR，需动态申请（user_grant）。
 * - 时间：HarmonyOS 用毫秒时间戳；iPhone 传来的是 ISO8601 字符串，这里 new Date() 转换。
 * - 提醒：reminderTime = [提前分钟数]；重复：recurrenceRule（英文枚举 → RecurrenceFrequency）。
 *
 * 说明：这是「尽力而为」的单向同步（苹果→华为）。后台周期性触发的准点性受系统省电策略限制，
 * 需真机验证；前台「立即同步」按钮则即时可靠。
 */

/** 同步结果统计。 */
export interface SyncSummary {
  ok: boolean;
  message: string;
  added: number;
  updated: number;
  skipped: number;
  failed: number;
  /** 全量对账时删除的本地日程条数（增量写入恒为 0）。 */
  deleted: number;
}

/** 埋在 description 里的幂等标记前缀。 */
const TAG_PREFIX = '[xhbid:';
const TAG_SUFFIX = ']';

export class LocalCalendarSync {
  private manager: calendarManager.CalendarManager | undefined = undefined;
  private calendar: calendarManager.Calendar | undefined = undefined;

  /** 异常转可读文本（BusinessError 直接 String 会得到 [Object Object]）。 */
  private errText(e: Object): string {
    const err = e as BusinessError;
    if (err && typeof err.code === 'number' && typeof err.message === 'string') {
      return '[' + err.code + '] ' + err.message;
    }
    return String(e);
  }

  /** 动态申请日历读写权限。返回是否都已授权。 */
  async requestPermission(context: common.UIAbilityContext): Promise<boolean> {
    const atManager = abilityAccessCtrl.createAtManager();
    const perms: Permissions[] = [
      'ohos.permission.READ_CALENDAR',
      'ohos.permission.WRITE_CALENDAR'
    ];
    try {
      const res = await atManager.requestPermissionsFromUser(context, perms);
      // 两个权限都要 granted
      let all = res.authResults.length >= perms.length;
      for (let i = 0; i < res.authResults.length; i++) {
        if (res.authResults[i] !== abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
          all = false;
        }
      }
      // 尽力申请“读取全部日历”受限权限（能读到 WeLink 等其它 App 创建的日程）。
      // 该权限需签名 profile 带 ACL；申请失败不影响上面的基础读写权限。
      try {
        const wholePerms: Permissions[] = ['ohos.permission.READ_WHOLE_CALENDAR'];
        const wholeRes = await atManager.requestPermissionsFromUser(context, wholePerms);
        const wholeOk: boolean = wholeRes.authResults.length > 0 &&
          wholeRes.authResults[0] === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
        hilog.info(DOMAIN, TAG, 'read whole calendar permission: %{public}s', wholeOk ? 'granted' : 'denied');
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'read whole calendar permission failed: %{public}s', this.errText(e));
      }
      return all;
    } catch (e) {
      return false;
    }
  }

  /** 专用日历本：系统日历里显示为「来自 iPhone」，同步日程都写进这个本。 */
  private static readonly SOURCE_CALENDAR_NAME = 'xhbr_iphone';
  private static readonly SOURCE_CALENDAR_DISPLAY = '来自 iPhone';

  /**
   * 获取「来自 iPhone」专用日历本（懒加载）。
   * 先用 getAccount().displayName 找已存在的本，找不到再 createCalendar 新建。
   * 这样日历卡片上的来源名由本代码显式指定，不受应用 label / 覆盖安装影响。
   */
  private async ensureCalendar(context: common.UIAbilityContext): Promise<calendarManager.Calendar> {
    if (this.calendar) {
      return this.calendar;
    }
    if (!this.manager) {
      this.manager = calendarManager.getCalendarManager(context);
    }

    // 1) 遍历已有日历本，按 displayName 找专用本
    try {
      const all: calendarManager.Calendar[] = await this.manager.getAllCalendars();
      for (let i = 0; i < all.length; i++) {
        const account = all[i].getAccount();
        if (account && account.displayName === LocalCalendarSync.SOURCE_CALENDAR_DISPLAY) {
          this.calendar = all[i];
          hilog.info(DOMAIN, TAG, 'reuse source calendar: %{public}s', account.displayName);
          return this.calendar;
        }
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'getAllCalendars failed: %{public}s', this.errText(e));
    }

    // 2) 没找到则创建专用本
    try {
      const account: calendarManager.CalendarAccount = {
        name: LocalCalendarSync.SOURCE_CALENDAR_NAME,
        type: calendarManager.CalendarType.LOCAL,
        displayName: LocalCalendarSync.SOURCE_CALENDAR_DISPLAY
      };
      this.calendar = await this.manager.createCalendar(account);
      hilog.info(DOMAIN, TAG, 'created source calendar: %{public}s', LocalCalendarSync.SOURCE_CALENDAR_DISPLAY);
      return this.calendar;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'createCalendar failed, fallback default: %{public}s', this.errText(e));
    }

    // 3) 兜底：创建失败仍回退默认日历，保证同步不中断
    this.calendar = await this.manager.getCalendar();
    return this.calendar;
  }

  /** 从 description 里取出苹果 uid；没有标记返回空串。 */
  private extractUid(desc: string): string {
    const idx = desc.lastIndexOf(TAG_PREFIX);
    if (idx < 0) { return ''; }
    const rest = desc.slice(idx + TAG_PREFIX.length);
    const end = rest.indexOf(TAG_SUFFIX);
    if (end < 0) { return ''; }
    return rest.slice(0, end);
  }

  /** 把苹果 ISO8601 时间转毫秒时间戳；失败返回 NaN。 */
  private toMillis(iso: string): number {
    const t = new Date(iso).getTime();
    return t;
  }

  /** 英文重复枚举 → HarmonyOS RecurrenceFrequency；无法识别返回 undefined。 */
  private recurrence(raw: string | undefined): calendarManager.RecurrenceRule | undefined {
    if (!raw || raw.length === 0) { return undefined; }
    let freq: calendarManager.RecurrenceFrequency | undefined = undefined;
    switch (raw) {
      case 'daily': freq = calendarManager.RecurrenceFrequency.DAILY; break;
      case 'weekly': freq = calendarManager.RecurrenceFrequency.WEEKLY; break;
      case 'biweekly': freq = calendarManager.RecurrenceFrequency.WEEKLY; break;
      case 'monthly': freq = calendarManager.RecurrenceFrequency.MONTHLY; break;
      case 'yearly': freq = calendarManager.RecurrenceFrequency.YEARLY; break;
      default: freq = undefined; break;
    }
    if (freq === undefined) { return undefined; }
    const rule: calendarManager.RecurrenceRule = {
      recurrenceFrequency: freq,
      interval: raw === 'biweekly' ? 2 : 1
    };
    return rule;
  }

  /** 组装一条 HarmonyOS Event。description 末尾埋 uid 标记。 */
  private buildEvent(ev: NearFieldEvent, id: number | undefined): calendarManager.Event | undefined {
    const start = this.toMillis(ev.start);
    const end = this.toMillis(ev.end);
    if (isNaN(start) || isNaN(end) || end <= start) { return undefined; }

    const tag = TAG_PREFIX + (ev.uid ? ev.uid : ev.title + '|' + ev.start) + TAG_SUFFIX;
    const baseDesc = (ev.notes && ev.notes.length > 0 ? ev.notes : '') + '\n' + tag;

    const event: calendarManager.Event = {
      type: calendarManager.EventType.NORMAL,
      title: ev.title,
      startTime: start,
      endTime: end,
      description: baseDesc,
      timeZone: 'Asia/Shanghai'
    };
    if (id !== undefined) {
      event.id = id;
    }
    if (ev.location && ev.location.length > 0) {
      const loc: calendarManager.Location = { location: ev.location };
      event.location = loc;
    }
    if (ev.reminderMinutes > 0) {
      event.reminderTime = [Math.floor(ev.reminderMinutes)];
    }
    const rule = this.recurrence(ev.recurrence);
    if (rule) {
      event.recurrenceRule = rule;
    }
    return event;
  }

  /**
   * 把一批 iPhone 日程同步进系统默认日历。
   * 前置：调用方已确保权限与网络。这里只做日历写入。
   */
  async syncEvents(context: common.UIAbilityContext, events: NearFieldEvent[]): Promise<SyncSummary> {
    const summary: SyncSummary = {
      ok: false, message: '', added: 0, updated: 0, skipped: 0, failed: 0,
      deleted: 0
    };
    // 1. 取系统默认日历实例
    let calendar: calendarManager.Calendar;
    try {
      calendar = await this.ensureCalendar(context);
    } catch (e) {
      summary.ok = false;
      summary.message = '获取日历实例失败：' + this.errText(e);
      return summary;
    }

    // 2. 查现有事件用于幂等匹配。
    // 坑：getEvents(undefined, keys) 给第一个可选参数显式传 undefined，
    // 真机会抛 401 "type error"（参数类型错误，不是权限问题，权限不足是 201）。
    // 用官方无参重载，默认就返回 id/title/startTime/endTime/description 等全部字段。
    let existing: calendarManager.Event[] = [];
    try {
      existing = await calendar.getEvents();
    } catch (e) {
      summary.ok = false;
      summary.message = '查询本机日历失败：' + this.errText(e);
      return summary;
    }

    try {

      // 建索引：uid 标记 → 本地 event id
      const index = new Map<string, number>();
      for (let i = 0; i < existing.length; i++) {
        const e = existing[i];
        const uid = this.extractUid(e.description ? e.description : '');
        if (uid.length > 0 && e.id !== undefined) {
          index.set(uid, e.id);
        }
      }

      for (let i = 0; i < events.length; i++) {
        const ev = events[i];
        const uid = ev.uid ? ev.uid : ev.title + '|' + ev.start;
        const localId = index.get(uid);
        const event = this.buildEvent(ev, localId);
        if (!event) {
          summary.skipped++;
          continue;
        }
        try {
          if (localId !== undefined) {
            await calendar.updateEvent(event);
            summary.updated++;
          } else {
            const newId: number = await calendar.addEvent(event);
            index.set(uid, newId);
            summary.added++;
          }
        } catch (e) {
          summary.failed++;
        }
      }

      summary.ok = summary.failed === 0;
      summary.message = '新增 ' + summary.added + ' / 更新 ' + summary.updated +
        ' / 跳过 ' + summary.skipped + ' / 失败 ' + summary.failed;
      return summary;
    } catch (e) {
      summary.ok = false;
      summary.message = '同步失败：' + this.errText(e);
      return summary;
    }
  }

  /**
   * 全量对账：把 iPhone 推来的一整段时间窗口日程写回本机，并删除窗口内
   * 「本机有、推送里没有、且带 [xhbid:] 同步标记」的日程。
   *
   * 安全边界（避免误删用户本机的其它日程）：
   * - 只删 startTime 落在 [windowStartMs, windowEndMs] 内的事件；
   * - 只删 description 带 [xhbid:...] 标记的事件（即本同步器写进去的）；
   * - 用户手动在本机建的、没有标记的日程一律不动。
   *
   * 标记取自 description；对账时以 uid 为准。新增/更新时间仍由 buildEvent 处理。
   */
  async reconcileEvents(
    context: common.UIAbilityContext,
    events: NearFieldEvent[],
    windowStartMs: number,
    windowEndMs: number
  ): Promise<SyncSummary> {
    const summary: SyncSummary = {
      ok: false, message: '', added: 0, updated: 0, skipped: 0, failed: 0,
      deleted: 0
    };
    let calendar: calendarManager.Calendar;
    try {
      calendar = await this.ensureCalendar(context);
    } catch (e) {
      summary.message = '获取日历实例失败：' + this.errText(e);
      return summary;
    }

    let existing: calendarManager.Event[] = [];
    try {
      existing = await calendar.getEvents();
    } catch (e) {
      summary.message = '查询本机日历失败：' + this.errText(e);
      return summary;
    }

    try {
      // 推送里的 uid 集合（缺省键与 buildEvent/索引保持一致）
      const incoming = new Set<string>();
      for (let i = 0; i < events.length; i++) {
        const ev = events[i];
        incoming.add(ev.uid ? ev.uid : ev.title + '|' + ev.start);
      }

      // 建索引：uid -> 本地 event id
      const index = new Map<string, number>();
      for (let i = 0; i < existing.length; i++) {
        const e = existing[i];
        const uid = this.extractUid(e.description ? e.description : '');
        if (uid.length > 0 && e.id !== undefined) {
          index.set(uid, e.id);
        }
      }

      // 1) upsert 推送来的日程（与 syncEvents 相同的幂等逻辑）
      for (let i = 0; i < events.length; i++) {
        const ev = events[i];
        const uid = ev.uid ? ev.uid : ev.title + '|' + ev.start;
        const localId = index.get(uid);
        const event = this.buildEvent(ev, localId);
        if (!event) {
          summary.skipped++;
          continue;
        }
        try {
          if (localId !== undefined) {
            await calendar.updateEvent(event);
            summary.updated++;
          } else {
            const newId: number = await calendar.addEvent(event);
            index.set(uid, newId);
            summary.added++;
          }
        } catch (e) {
          summary.failed++;
        }
      }

      // 2) 删除窗口内「本机同步日程但推送里没有」的事件
      const toDelete: number[] = [];
      for (let i = 0; i < existing.length; i++) {
        const e = existing[i];
        const desc = e.description ? e.description : '';
        const uid = this.extractUid(desc);
        if (uid.length === 0 || e.id === undefined) continue;
        if (incoming.has(uid)) continue;
        const start = e.startTime;
        if (start === undefined || start < windowStartMs || start > windowEndMs) {
          continue;
        }
        toDelete.push(e.id);
      }
      if (toDelete.length > 0) {
        try {
          await calendar.deleteEvents(toDelete);
          summary.deleted = toDelete.length;
        } catch (e) {
          // 删除失败单独计入 failed，不回滚已完成的 upsert
          summary.failed += toDelete.length;
        }
      }

      summary.ok = summary.failed === 0;
      summary.message = '新增 ' + summary.added + ' / 更新 ' + summary.updated +
        ' / 删除 ' + summary.deleted + ' / 跳过 ' + summary.skipped +
        ' / 失败 ' + summary.failed;
      return summary;
    } catch (e) {
      summary.message = '对账失败：' + this.errText(e);
      return summary;
    }
  }

  /**
   * 读取本机系统日历在指定时间窗内的日程（含所有日历本：默认本 + 专用本 + 用户自建本）。
   * 用于「空闲时间分析」：把华为侧日程与 iPhone 日程合并交给模型。
   * @param fromMs 窗口起始（毫秒时间戳，含）
   * @param toMs   窗口结束（毫秒时间戳，含）
   */
  async readEventsInWindow(context: common.UIAbilityContext,
                           fromMs: number, toMs: number): Promise<NearFieldEvent[]> {
    const out: NearFieldEvent[] = [];
    let manager: calendarManager.CalendarManager;
    try {
      manager = calendarManager.getCalendarManager(context);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'read: getCalendarManager failed: %{public}s', this.errText(e));
      return out;
    }
    let books: calendarManager.Calendar[] = [];
    try {
      books = await manager.getAllCalendars();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'read: getAllCalendars failed, try default: %{public}s', this.errText(e));
      try {
        books = [await manager.getCalendar()];
      } catch (e2) {
        hilog.warn(DOMAIN, TAG, 'read: getCalendar failed: %{public}s', this.errText(e2));
        return out;
      }
    }
    hilog.info(DOMAIN, TAG, 'read: got %{public}d calendar books', books.length);
    for (let b = 0; b < books.length; b++) {
      let bookName = '';
      try {
        bookName = books[b].getAccount().name;
      } catch (e) {
        bookName = 'book' + b;
      }
      let events: calendarManager.Event[] = [];
      // 关键：周期性日程（如每天/每周的 WeLink 会议）只有一条原始规则记录，
      // 必须用 queryEventInstances 在窗口内展开成具体实例，否则只有"首次那天"能查到，
      // 表现为"今天能拉到、明天/后天拉不到"。getEvents(filterByTime) 不展开重复实例。
      let rangedOk = false;
      try {
        events = await books[b].queryEventInstances(fromMs, toMs);
        rangedOk = true;
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'read: queryEventInstances failed, fallback filterByTime: %{public}s', this.errText(e));
      }
      if (!rangedOk) {
        try {
          const filter = calendarManager.EventFilter.filterByTime(fromMs, toMs);
          events = await books[b].getEvents(filter);
          rangedOk = true;
        } catch (e) {
          hilog.warn(DOMAIN, TAG, 'read: ranged getEvents failed, fallback all: %{public}s', this.errText(e));
        }
      }
      if (!rangedOk) {
        try {
          events = await books[b].getEvents();
        } catch (e) {
          continue;
        }
      }
      hilog.info(DOMAIN, TAG, 'read book[%{public}d] %{public}s: %{public}d events',
        b, bookName, events.length);
      for (let i = 0; i < events.length; i++) {
        const e = events[i];
        const start = e.startTime;
        const end = e.endTime;
        if (start === undefined || end === undefined) { continue; }
        // 只取与窗口有交集的事件
        if (end < fromMs || start > toMs) { continue; }
        const desc = e.description ? e.description : '';
        const uid = this.extractUid(desc);
        // 去掉末尾的 [xhbid:...] 标记，还原纯备注
        const tagIdx = desc.lastIndexOf(TAG_PREFIX);
        const notes = tagIdx >= 0 ? desc.slice(0, tagIdx).trim() : desc;
        const ev: NearFieldEvent = {
          uid: uid.length > 0 ? uid : 'local-' + (e.id !== undefined ? e.id : start) + '-' + (e.title ? e.title : ''),
          title: e.title ? e.title : '（无标题）',
          start: CalendarBridgeClient.toISOStringLocal(new Date(start)),
          end: CalendarBridgeClient.toISOStringLocal(new Date(end)),
          location: e.location && e.location.location ? e.location.location : '',
          notes: notes,
          calendar: '',
          reminderMinutes: 0,
          recurrence: ''
        };
        out.push(ev);
      }
    }
    hilog.info(DOMAIN, TAG, 'read %{public}d events in window', out.length);
    return out;
  }
}
