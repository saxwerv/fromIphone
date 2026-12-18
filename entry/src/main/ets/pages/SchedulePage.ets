import { router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { BleLinkService } from '../BleLinkService';
import {
  CalendarCommandParser,
  CalendarParseResult
} from '../CalendarCommandParser';
import { CalendarCommandService } from '../CalendarCommandService';
import { CalendarResult } from '../CalendarResultFeed';
import {
  CalendarSyncService,
  toISOStringLocal
} from '../services/CalendarSyncService';
import {
  NearFieldEvent,
  CalendarEventPayload
} from '../services/CalendarBridgeClient';
import { AsrManager } from '../services/AsrManager';
import {
  VoiceScheduleParser,
  DeepSeekConfigStore,
  ScheduleDraft,
  ParseResult
} from '../services/VoiceScheduleParser';
import { LocalCalendarSync } from '../services/LocalCalendarSync';
import {
  FreeTimeAnalyzer,
  DateResolution,
  FreeTimeResult,
  FreeSlot,
  AgendaItem
} from '../services/FreeTimeAnalyzer';
import {
  FEATURE_AMBER,
  FEATURE_AMBER_SOFT,
  FEATURE_BG,
  FEATURE_BLUE,
  FEATURE_BLUE_SOFT,
  FEATURE_CARD,
  FEATURE_FILL,
  FEATURE_GREEN,
  FEATURE_INK,
  FEATURE_LINE,
  FEATURE_RED,
  FEATURE_SECONDARY,
  FeatureIntro,
  InfoRow,
  PageHeader,
  StatusChip
} from '../components/FeatureChrome';

/** 忙闲时间轴上的一段：占用（标来源）或空闲。 */
interface TimelineSeg {
  startMin: number;
  endMin: number;
  busy: boolean;
  source: string;
}

@Entry
@Component
struct SchedulePage {
  @State connected: boolean = false;
  @State targetIndex: number = 0;
  // —— 可编辑的解析预览（唯一的数据源，语音解析/示例都会全量覆盖它）——
  @State previewTitle: string = '会议';
  @State previewDate: string = '';
  @State previewTime: string = '09:00';
  @State previewDurationMinutes: string = '60';
  @State previewAlarmMinutes: string = '10';
  @State previewNotes: string = '';
  @State previewLocation: string = '';
  @State previewRecurrence: string = '';
  @State status: string = '未发送';
  @State sending: boolean = false;
  @State lastRequestId: number = 0;
  @State lastAck: boolean = false;
  @State resultDetail: string = '';
  @State resultFailed: boolean = false;
  @State canResend: boolean = false;
  @State message: string = '';

  // —— 读/改/删 + 同步到华为日历 ——
  @State ip: string = '';
  @State lanStatus: string = '未测试';
  @State lanBusy: boolean = false;
  @State events: NearFieldEvent[] = [];
  @State selectedUid: string = '';
  @State editTitle: string = '';
  @State editStart: string = '';
  @State editEnd: string = '';
  @State editNotes: string = '';
  @State editLocation: string = '';
  @State editReminder: string = '';
  @State syncStatus: string = '';

  // —— AI 语音一句话 ——
  @State apiKey: string = '';
  @State apiKeyMasked: boolean = false;
  @State aiStatus: string = '';
  @State aiBusy: boolean = false;
  @State listening: boolean = false;
  @State asrDebug: string = '';
  @State voiceText: string = '';
  /** 当前语音识别的归属：schedule=AI建日程区，free=空闲分析问题输入。 */
  private voiceTarget: string = 'schedule';
  private asr: AsrManager = new AsrManager();
  private parser: VoiceScheduleParser = new VoiceScheduleParser('');

  // —— 空闲时间分析（白色按钮）——
  @State analyzeQuestion: string = '';
  @State analyzeBusy: boolean = false;
  @State analyzeStatus: string = '';
  @State analyzeResult: FreeTimeResult | null = null;
  private analyzer: FreeTimeAnalyzer = new FreeTimeAnalyzer('');
  private localSync: LocalCalendarSync = new LocalCalendarSync();

  private timer: number = -1;

  aboutToAppear(): void {
    // 初始化预览为“现在 + 1 小时”的默认值
    this.previewDate = this.todayText();
    this.refresh();
    this.timer = setInterval(() => this.refresh(), 500);
    // 语音识别回调：按当前用途分流到建日程输入框或空闲分析输入框
    this.asr.onText = (text: string, isLast: boolean): void => {
      if (this.voiceTarget === 'free') {
        this.analyzeQuestion = text;
        if (isLast) {
          this.analyzeStatus = '✓ 已填入问题，点右侧「发送」查询';
        }
      } else {
        this.voiceText = text;
        if (isLast) {
          this.aiStatus = '识别完成，可点「AI 解析并写入」';
        }
      }
    };
    this.asr.onStatus = (text: string): void => {
      if (this.voiceTarget === 'free') {
        this.analyzeStatus = text;
      } else {
        this.aiStatus = text;
      }
      this.listening = this.asr.isListening();
    };
    this.asr.onDebug = (text: string): void => {
      this.asrDebug = text;
    };
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    DeepSeekConfigStore.loadApiKey(ctx).then((key: string): void => {
      if (key.length > 0) {
        this.apiKey = key;
        this.apiKeyMasked = true;
        this.parser.setApiKey(key);
      }
    });
  }

  aboutToDisappear(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
    this.asr.release();
  }

  private todayText(): string {
    const d: Date = new Date();
    const pad = (n: number): string => (n < 10 ? '0' : '') + n;
    return d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate());
  }

  /** 保存 DeepSeek API Key 到本机。 */
  private async onSaveKey(): Promise<void> {
    if (!this.apiKey.trim()) {
      this.aiStatus = '请先填入 API Key';
      return;
    }
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    await DeepSeekConfigStore.saveApiKey(ctx, this.apiKey);
    this.parser.setApiKey(this.apiKey);
    this.apiKeyMasked = true;
    this.aiStatus = '✓ API Key 已保存到本机';
  }

  /** 开始 / 停止语音识别。target：schedule=建日程区，free=空闲分析问题输入。 */
  private async onToggleListen(target: string): Promise<void> {
    if (this.asr.isListening()) {
      this.asr.stop();
      return;
    }
    // 停止时保持原归属（结果回调还要用当前 target），只在开始新识别时切换。
    this.voiceTarget = target;
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const granted: boolean = await this.asr.requestPermission(ctx);
    if (!granted) {
      return;
    }
    await this.asr.start();
  }

  /**
   * AI 解析一句话 → 草稿 → 全量覆盖「解析预览」。用户可在预览里修改后再点发送。
   */
  private async onParseAndSend(): Promise<void> {
    if (!this.apiKey.trim()) {
      this.aiStatus = '请先填入并保存 DeepSeek API Key';
      return;
    }
    if (!this.voiceText.trim()) {
      this.aiStatus = '请先说话或输入一句日程描述';
      return;
    }
    this.aiBusy = true;
    this.aiStatus = 'AI 解析中…';
    this.parser.setApiKey(this.apiKey);
    const res: ParseResult = await this.parser.parse(this.voiceText, this.todayText());
    this.aiBusy = false;
    if (!res.ok || res.draft === null) {
      this.aiStatus = '✗ ' + res.message;
      return;
    }
    const draft: ScheduleDraft = res.draft as ScheduleDraft;
    this.fillPreviewFromDraft(draft);
    this.aiStatus = '✓ 已解析并填入上方「解析预览」，可修改后点「发送日程」';
  }

  /**
   * 空闲时间分析：解析问题日期 → 拉 iPhone(18084) + 华为本机日程 → DeepSeek 分析 09:00-21:00 空档。
   * 示例问题：“看看我明天什么时间段有时间”。
   */
  private async onAnalyzeFreeTime(): Promise<void> {
    if (this.analyzeBusy) return;
    if (!this.apiKey.trim()) {
      this.analyzeStatus = '✗ 请先在上方填入并保存 DeepSeek API Key';
      return;
    }
    const question = this.analyzeQuestion.trim();
    if (question.length === 0) {
      this.analyzeStatus = '✗ 请输入想问的问题，例如“看看我明天什么时间段有时间”';
      return;
    }
    this.analyzeBusy = true;
    this.analyzeResult = null;
    this.analyzer.setApiKey(this.apiKey);
    try {
      // 1) 解析目标日期
      this.analyzeStatus = '① 正在理解你说的日期…';
      const res: DateResolution = await this.analyzer.resolveDate(question, this.todayText());
      if (!res.ok) {
        this.analyzeStatus = '✗ ' + res.message;
        return;
      }

      // 2) 目标日 00:00:00 ~ 23:59:59 窗口（ISO 字符串 + 毫秒）
      const win = this.dayWindow(res.date);
      const iphone: NearFieldEvent[] = [];
      const huawei: NearFieldEvent[] = [];

      // 3a) iPhone 日程：走 18084 拉取，并在拉取的同时直接同步写入华为日历。
      //     syncToLocal = 拉取 + 写回；写回按苹果 uid 幂等（description 埋 [xhbid:] 标记），
      //     重复同步不会产生重复日程，也不会删除用户本机自建日程。
      //     同步失败不阻断分析，仍用拉取到的事件继续。
      this.analyzeStatus = '② 正在拉取 iPhone 日程并同步到华为日历…';
      let syncNote: string = '';
      try {
        const ip = await this.resolveIp();
        if (ip.length > 0) {
          const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
          const synced = await CalendarSyncService.shared.syncToLocal(ctx, ip, win[0], win[1]);
          if (synced.read.ok) {
            for (let i = 0; i < synced.read.events.length; i++) iphone.push(synced.read.events[i]);
          }
          if (synced.sync !== null) {
            syncNote = '（同步华为日历：' + synced.sync.message + '）';
          }
        }
      } catch (e) {
        // iPhone 侧不可用只影响覆盖度，继续用华为侧分析
      }

      // 3b) 华为本机日程（需日历读权限）——按来源分流：
      // 之前从 iPhone 同步进来的日程，description 带 [xhbid:] 标记，
      // readEventsInWindow 会把它的 uid 还原成苹果原始 uid；本机自建的 uid 以 'local-' 开头。
      // 因此：苹果 uid → 计入 iPhone（按 uid 去重，避免与 18084 实时拉取重复）；
      //       local- uid → 才是真正的华为本机自建日程。
      this.analyzeStatus = '③ 正在读取华为日历…';
      try {
        const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
        const granted: boolean = await CalendarSyncService.shared.ensurePermission(ctx);
        if (granted) {
          const local = await this.localSync.readEventsInWindow(ctx, win[2], win[3]);
          const iphoneUids = new Set<string>();
          for (let i = 0; i < iphone.length; i++) {
            if (iphone[i].uid.length > 0) {
              iphoneUids.add(iphone[i].uid);
            }
          }
          for (let i = 0; i < local.length; i++) {
            const item = local[i];
            const fromIphone: boolean = item.uid.length > 0 && !item.uid.startsWith('local-');
            if (fromIphone) {
              if (iphoneUids.has(item.uid)) {
                continue; // 18084 已拉到同一条，去重避免重复计数
              }
              iphone.push(item);
              iphoneUids.add(item.uid);
            } else {
              huawei.push(item);
            }
          }
        }
      } catch (e) {
        // 华为侧读取失败不影响 iPhone 侧分析
      }

      if (iphone.length === 0 && huawei.length === 0) {
        this.analyzeStatus = '✗ 两端都没读到日程；请确认 iPhone IP 可达、且华为日历权限已授予';
        return;
      }

      // 4) 交给模型分析空闲时段
      this.analyzeStatus = '④ 正在分析空闲时段…';
      const analyzed: FreeTimeResult = await this.analyzer.analyze(
        question, res.date, res.dateRaw, res.topic, iphone, huawei);
      if (!analyzed.ok) {
        this.analyzeStatus = '✗ ' + analyzed.message;
        return;
      }
      this.analyzeResult = analyzed;
      this.analyzeStatus = '✓ 已分析 ' + res.date + ' 的空闲时间' + syncNote;
    } finally {
      this.analyzeBusy = false;
    }
  }

  /** 目标日窗口：[fromISO, toISO, fromMs, toMs]。 */
  private dayWindow(date: string): [string, string, number, number] {
    const from = new Date(date + 'T00:00:00');
    const to = new Date(date + 'T23:59:59');
    return [toISOStringLocal(from), toISOStringLocal(to), from.getTime(), to.getTime()];
  }

  private refresh(): void {
    this.connected = BleLinkService.shared.isConnected();
    const service: CalendarCommandService = CalendarCommandService.shared;
    this.status = service.status;
    this.sending = service.sending;
    this.lastRequestId = service.lastRequestId;
    this.lastAck = service.lastAck;
    this.canResend = service.canResend();
    const result: CalendarResult | null = service.lastResult;
    this.resultDetail = result !== null ? result.detail : '';
    this.resultFailed = result !== null && result.status === 'failed';
  }

  private selectTarget(index: number): void {
    this.targetIndex = index;
  }

  /** 把 Date 转成 YYYY-MM-DD（本地时区）。 */
  private formatDate(d: Date): string {
    const pad = (n: number): string => (n < 10 ? '0' : '') + n;
    return d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate());
  }

  /** 把 Date 转成 HH:mm（本地时区）。 */
  private formatTime(d: Date): string {
    const pad = (n: number): string => (n < 10 ? '0' : '') + n;
    return pad(d.getHours()) + ':' + pad(d.getMinutes());
  }

  /**
   * 示例按钮：用一句话命令解析后，全量覆盖预览。target 传 -1 时用解析推断的目标。
   */
  private fillPreviewFromCommand(value: string, target: number): void {
    const preview: CalendarParseResult = CalendarCommandParser.parse(value, target);
    const start: Date = new Date(preview.startEpochSeconds * 1000);
    this.targetIndex = target >= 0 ? target : preview.target;
    this.previewTitle = preview.title;
    this.previewDate = this.formatDate(start);
    this.previewTime = this.formatTime(start);
    this.previewDurationMinutes = String(preview.durationMinutes);
    this.previewAlarmMinutes = String(preview.alarmMinutesBefore > 0 ? preview.alarmMinutesBefore : 0);
    this.previewNotes = '';
    this.previewLocation = '';
    this.previewRecurrence = '';
    this.message = '';
  }

  /**
   * 语音解析出来的 ScheduleDraft：全量覆盖预览（每次都用最新结果，不合并旧值）。
   */
  private fillPreviewFromDraft(draft: ScheduleDraft): void {
    let minutes: number = 60;
    try {
      const s: Date = new Date(draft.date + 'T' + draft.startTime + ':00');
      let e: Date = new Date(draft.date + 'T' + draft.endTime + ':00');
      if (Number.isFinite(e.getTime()) && e.getTime() > s.getTime()) {
        minutes = Math.round((e.getTime() - s.getTime()) / 60000);
      }
    } catch {
      minutes = 60;
    }
    this.previewTitle = draft.title;
    this.previewDate = draft.date;
    this.previewTime = draft.startTime;
    this.previewDurationMinutes = String(minutes);
    this.previewAlarmMinutes = String(draft.reminderMinutes > 0 ? draft.reminderMinutes : 0);
    this.previewNotes = draft.notes;
    this.previewLocation = draft.location;
    this.previewRecurrence = draft.recurrence;
    this.message = '';
  }

  /**
   * 新建日程：走 HTTP 18084（与拉取/改/删同一条已验证可用的链路）。
   * 之前走 BLE 0x40 整帧写入，GATT 返回成功但帧到不了 iOS handler、
   * 不回 0x31 ACK，导致 4 秒超时；HTTP 通道已被拉取/同步证明可用。
   */
  private async send(): Promise<void> {
    if (this.sending) return;
    this.message = '';
    // 直接从可编辑预览构造：日期 + 开始时间 + 时长 + 提醒 + 备注/地点/重复。
    const start: Date = new Date(this.previewDate + 'T' + this.previewTime + ':00');
    if (!Number.isFinite(start.getTime())) {
      this.message = '✗ 日期或时间格式不对，请按 YYYY-MM-DD / HH:mm 填写';
      return;
    }
    const title: string = this.previewTitle.trim().length > 0 ? this.previewTitle.trim() : '（未命名日程）';
    let durationMinutes: number = parseInt(this.previewDurationMinutes, 10);
    if (!Number.isFinite(durationMinutes) || durationMinutes < 1) durationMinutes = 60;
    let alarmMinutes: number = parseInt(this.previewAlarmMinutes, 10);
    if (!Number.isFinite(alarmMinutes) || alarmMinutes < 0) alarmMinutes = 0;
    const end: Date = new Date(start.getTime() + durationMinutes * 60000);
    const ip: string = await this.resolveIp();
    if (ip.length === 0) {
      this.message = '获取 iPhone IP 失败：请连接蓝牙，或在下方手动填写 IP 后重试。';
      return;
    }
    const payload: CalendarEventPayload = {
      title: title,
      start: toISOStringLocal(start),
      end: toISOStringLocal(end),
      notes: this.previewNotes,
      location: this.previewLocation,
      calendarName: '',
      uid: 'hcal-' + Date.now().toString(),
      reminderMinutes: alarmMinutes,
      recurrence: this.recurrenceEnum(this.previewRecurrence)
    };
    this.lanBusy = true;
    this.message = '正在写入 iPhone 日历…';
    try {
      const res = await CalendarSyncService.shared.create(ip, payload);
      this.message = res.ok
        ? '✓ 已写入 iPhone 日历：' + res.message
        : '✗ 写入失败（HTTP ' + res.code + '）：' + res.message;
    } catch (e) {
      this.message = '✗ 写入异常：' + (e as Error).message;
    } finally {
      this.lanBusy = false;
    }
  }

  /** 中文重复词转 iOS 枚举。 */
  private recurrenceEnum(cn: string): string {
    if (cn === '每天') return 'daily';
    if (cn === '每周') return 'weekly';
    if (cn === '每两周') return 'biweekly';
    if (cn === '每月') return 'monthly';
    if (cn === '每年') return 'yearly';
    return '';
  }

  // —— LAN 读/改/删 + 同步 ——

  /** 从 BLE 端点自动解析出 iPhone IP；失败给出提示。 */
  private async resolveIp(): Promise<string> {
    if (this.ip.trim().length > 0) {
      return this.ip.trim();
    }
    const found: string = await CalendarSyncService.shared.refreshIp();
    if (found.length > 0) {
      this.ip = found;
    }
    return found;
  }

  private async testConnection(): Promise<void> {
    if (this.lanBusy) return;
    this.lanBusy = true;
    this.lanStatus = '测试中…';
    try {
      const ip = await this.resolveIp();
      if (ip.length === 0) {
        this.lanStatus = '未获取到 iPhone IP：请先连接星河桥蓝牙，或手动填写 IP';
        return;
      }
      const ok: boolean = await CalendarSyncService.shared.ping(ip);
      this.lanStatus = ok
        ? '连接成功（18084 服务可达）'
        : '连接失败：请确认 iPhone 星河桥已开启「日程同步」且在同一 WiFi';
    } finally {
      this.lanBusy = false;
    }
  }

  /** 拉取时间窗口：今天 00:00 前 1 天 ~ 后 30 天。 */
  private dateWindow(): [string, string] {
    const now = new Date();
    const from = new Date(now.getTime() - 24 * 60 * 60 * 1000);
    const to = new Date(now.getTime() + 30 * 24 * 60 * 60 * 1000);
    from.setHours(0, 0, 0, 0);
    to.setHours(23, 59, 59, 0);
    return [toISOStringLocal(from), toISOStringLocal(to)];
  }

  private async fetchEvents(force: boolean = false): Promise<void> {
    if (this.lanBusy && !force) return;
    this.lanBusy = true;
    if (!force) this.lanStatus = '拉取中…';
    try {
      const ip = await this.resolveIp();
      if (ip.length === 0) {
        this.lanStatus = '未获取到 iPhone IP，请先连接蓝牙或手动填写';
        return;
      }
      const win = this.dateWindow();
      const result = await CalendarSyncService.shared.fetch(ip, win[0], win[1]);
      if (!result.ok) {
        this.events = [];
        this.lanStatus = '拉取失败：' + result.message;
        return;
      }
      this.events = result.events;
      // 拉取到最新数据后，若当前有选中条目，用最新字段全量覆盖编辑框；
      // 找不到（已被删/uid 变化）则收起编辑框。
      if (this.selectedUid.length > 0) {
        let latest: NearFieldEvent | null = null;
        for (const ev of result.events) {
          if (ev.uid === this.selectedUid) {
            latest = ev;
            break;
          }
        }
        if (latest !== null) {
          this.selectEvent(latest);
        } else {
          this.closeEdit();
        }
      }
      if (!force) this.lanStatus = `已拉取 ${result.events.length} 条日程`;
    } finally {
      this.lanBusy = false;
    }
  }

  /** 选中一条日程，把字段带进编辑框。 */
  private selectEvent(ev: NearFieldEvent): void {
    this.selectedUid = ev.uid;
    this.editTitle = ev.title;
    this.editStart = ev.start;
    this.editEnd = ev.end;
    this.editNotes = ev.notes;
    this.editLocation = ev.location;
    this.editReminder = ev.reminderMinutes > 0 ? `${ev.reminderMinutes}` : '';
  }

  private buildPayload(): CalendarEventPayload | null {
    if (this.selectedUid.length === 0) {
      this.lanStatus = '请先从列表选择一条日程';
      return null;
    }
    const startMs = new Date(this.editStart.trim()).getTime();
    const endMs = new Date(this.editEnd.trim()).getTime();
    if (isNaN(startMs) || isNaN(endMs) || endMs <= startMs) {
      this.lanStatus = '开始/结束时间格式无效或结束早于开始';
      return null;
    }
    const reminder = Number.parseInt(this.editReminder.trim(), 10);
    const payload: CalendarEventPayload = {
      title: this.editTitle.trim().length > 0 ? this.editTitle.trim() : '（未命名日程）',
      start: this.editStart.trim(),
      end: this.editEnd.trim(),
      uid: this.selectedUid
    };
    if (this.editNotes.trim().length > 0) payload.notes = this.editNotes.trim();
    if (this.editLocation.trim().length > 0) payload.location = this.editLocation.trim();
    if (!isNaN(reminder) && reminder > 0) payload.reminderMinutes = reminder;
    return payload;
  }

  private async applyUpdate(): Promise<void> {
    if (this.lanBusy) return;
    const payload = this.buildPayload();
    if (payload === null) return;
    this.lanBusy = true;
    this.lanStatus = '修改中…';
    try {
      const ip = await this.resolveIp();
      if (ip.length === 0) {
        this.lanStatus = '未获取到 iPhone IP';
        return;
      }
      const result = await CalendarSyncService.shared.update(ip, payload);
      if (result.ok) {
        this.lanStatus = '';
        this.closeEdit();
        await this.fetchEvents(true);
      } else {
        this.lanStatus = '修改失败：' + result.message;
      }
    } finally {
      this.lanBusy = false;
    }
  }

  /** 收起编辑框：清空选中与编辑字段。 */
  private closeEdit(): void {
    this.selectedUid = '';
    this.editTitle = '';
    this.editStart = '';
    this.editEnd = '';
    this.editNotes = '';
    this.editLocation = '';
    this.editReminder = '';
  }

  private async removeEvent(): Promise<void> {
    if (this.lanBusy) return;
    if (this.selectedUid.length === 0) {
      this.lanStatus = '请先从列表选择一条日程';
      return;
    }
    this.lanBusy = true;
    this.lanStatus = '删除中…';
    try {
      const ip = await this.resolveIp();
      if (ip.length === 0) {
        this.lanStatus = '未获取到 iPhone IP';
        return;
      }
      const result = await CalendarSyncService.shared.remove(ip, this.selectedUid);
      if (result.ok) {
        // 删除成功后不保留“删除成功”提示，同时收起编辑框并刷新列表
        this.lanStatus = '';
        this.closeEdit();
        await this.fetchEvents(true);
      } else {
        this.lanStatus = '删除失败：' + result.message;
      }
    } finally {
      this.lanBusy = false;
    }
  }

  /** 拉取 iPhone 日程并写回华为本机日历（前台即时可靠）。 */
  private async syncToLocal(): Promise<void> {
    if (this.lanBusy) return;
    this.lanBusy = true;
    this.syncStatus = '同步中…';
    try {
      const ip = await this.resolveIp();
      if (ip.length === 0) {
        this.syncStatus = '未获取到 iPhone IP，请先连接蓝牙或手动填写';
        return;
      }
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const win = this.dateWindow();
      const result = await CalendarSyncService.shared.syncToLocal(ctx, ip, win[0], win[1]);
      if (!result.read.ok) {
        this.syncStatus = '拉取失败：' + result.read.message;
        return;
      }
      if (result.sync === null) {
        this.syncStatus = '未知同步错误';
        return;
      }
      this.syncStatus = result.sync.ok
        ? '同步成功：' + result.sync.message
        : '同步未完全成功：' + result.sync.message;
      this.events = result.read.events;
    } finally {
      this.lanBusy = false;
    }
  }

  /** 预览表单：带小标签的输入框（label 在上、输入框在下）。 */
  @Builder
  previewField(label: string, placeholder: string, value: string, onChange: (v: string) => void) {
    Column({ space: 4 }) {
      Text(label)
        .fontSize(11)
        .fontColor(FEATURE_SECONDARY)
        .width('100%')
      TextInput({ placeholder: placeholder, text: value })
        .width('100%')
        .height(38)
        .fontSize(13)
        .fontColor(FEATURE_INK)
        .backgroundColor(FEATURE_FILL)
        .borderRadius(10)
        .padding({ left: 10, right: 10 })
        .onChange((v: string) => { onChange(v); })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  targetButton(label: string, index: number) {
    Text(label)
      .fontSize(13)
      .fontWeight(this.targetIndex === index
        ? FontWeight.Medium
        : FontWeight.Normal)
      .fontColor(this.targetIndex === index ? Color.White : FEATURE_SECONDARY)
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .height(36)
      .borderRadius(18)
      .backgroundColor(this.targetIndex === index ? FEATURE_BLUE : '#EEF3F8')
      .onClick(() => {
        this.selectTarget(index);
      })
  }

  /** HH:mm → 当天分钟数；解析失败返回 -1。 */
  private toMinutes(hhmm: string): number {
    const parts: string[] = hhmm.split(':');
    if (parts.length < 2) return -1;
    const h: number = Number.parseInt(parts[0], 10);
    const m: number = Number.parseInt(parts[1], 10);
    if (isNaN(h) || isNaN(m)) return -1;
    return h * 60 + m;
  }

  /**
   * 把当天日程切成 09:00–21:00 的忙闲段（时间轴用）。
   * 跨天/全天日程被裁剪到窗口内；重叠的占用段合并；段与段之间补空闲段。
   * 这里只做可视化，不改变分析结果本身。
   */
  private buildTimeline(result: FreeTimeResult): TimelineSeg[] {
    const DAY_START: number = 9 * 60;   // 09:00
    const DAY_END: number = 21 * 60;    // 21:00
    const segs: TimelineSeg[] = [];
    for (let i = 0; i < result.agenda.length; i++) {
      const item: AgendaItem = result.agenda[i];
      let s: number = this.toMinutes(item.start);
      let e: number = this.toMinutes(item.end);
      if (s < 0 || e < 0) continue;
      // 结束早于开始：视为跨天日程，落到窗口终点
      if (e < s) e = DAY_END;
      s = Math.max(s, DAY_START);
      e = Math.min(e, DAY_END);
      if (e <= s) continue;
      segs.push({ startMin: s, endMin: e, busy: true, source: item.source });
    }
    if (segs.length === 0) {
      segs.push({ startMin: DAY_START, endMin: DAY_END, busy: false, source: '' });
      return segs;
    }
    // 按开始时间排序后合并重叠占用段
    segs.sort((a: TimelineSeg, b: TimelineSeg): number => a.startMin - b.startMin);
    const merged: TimelineSeg[] = [];
    for (let i = 0; i < segs.length; i++) {
      const cur: TimelineSeg = segs[i];
      const last: TimelineSeg = merged[merged.length - 1];
      if (merged.length > 0 && cur.startMin <= last.endMin) {
        if (cur.endMin > last.endMin) last.endMin = cur.endMin;
      } else {
        merged.push({ startMin: cur.startMin, endMin: cur.endMin, busy: true, source: cur.source });
      }
    }
    // 补段与段之间的空闲，并补齐首尾
    const out: TimelineSeg[] = [];
    let cursor: number = DAY_START;
    for (let i = 0; i < merged.length; i++) {
      const seg: TimelineSeg = merged[i];
      if (seg.startMin > cursor) {
        out.push({ startMin: cursor, endMin: seg.startMin, busy: false, source: '' });
      }
      out.push(seg);
      cursor = seg.endMin;
    }
    if (cursor < DAY_END) {
      out.push({ startMin: cursor, endMin: DAY_END, busy: false, source: '' });
    }
    return out;
  }

  private segColor(seg: TimelineSeg): string {
    if (!seg.busy) return '#BFE6CC';
    return seg.source === 'iPhone' ? FEATURE_BLUE : FEATURE_AMBER;
  }

  /** 忙闲时间轴：09:00–21:00 一条色带 + 图例。 */
  @Builder
  timelineBar(result: FreeTimeResult) {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        Text('当日忙闲时间轴')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(FEATURE_SECONDARY)
        Text('09:00–21:00')
          .fontSize(10)
          .fontColor(FEATURE_SECONDARY)
      }
      .width('100%')

      Row() {
        ForEach(this.buildTimeline(result), (seg: TimelineSeg, idx: number) => {
          Row()
            .layoutWeight(Math.max(seg.endMin - seg.startMin, 1))
            .height(20)
            .backgroundColor(this.segColor(seg))
        }, (seg: TimelineSeg, idx: number) => idx + '_' + seg.startMin + '_' + seg.endMin)
      }
      .width('100%')
      .height(20)
      .borderRadius(6)
      .clip(true)

      Row({ space: 14 }) {
        Row({ space: 5 }) {
          Row().width(10).height(10).borderRadius(2).backgroundColor(FEATURE_BLUE)
          Text('iPhone').fontSize(10).fontColor(FEATURE_SECONDARY)
        }
        Row({ space: 5 }) {
          Row().width(10).height(10).borderRadius(2).backgroundColor(FEATURE_AMBER)
          Text('华为').fontSize(10).fontColor(FEATURE_SECONDARY)
        }
        Row({ space: 5 }) {
          Row().width(10).height(10).borderRadius(2).backgroundColor('#BFE6CC')
          Text('空闲').fontSize(10).fontColor(FEATURE_SECONDARY)
        }
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 12, bottom: 12 })
    .backgroundColor('#FFFFFF')
    .borderRadius(12)
    .border({ width: 1, color: FEATURE_LINE })
  }

  /** 当日日程清单中的一行：时间 + 标题 + 来源标签。 */
  @Builder
  agendaRow(item: AgendaItem) {
    Row({ space: 10 }) {
      Text(item.start + '\n' + item.end)
        .fontSize(11)
        .fontColor(FEATURE_SECONDARY)
        .textAlign(TextAlign.Center)
        .lineHeight(14)
        .width(42)
      Column({ space: 2 }) {
        Text(item.title)
          .fontSize(13)
          .fontColor(FEATURE_INK)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(item.source === 'iPhone' ? '来自 iPhone' : '华为本机')
          .fontSize(10)
          .fontColor(item.source === 'iPhone' ? FEATURE_BLUE : FEATURE_AMBER)
          .padding({ left: 6, right: 6, top: 1, bottom: 1 })
          .borderRadius(6)
          .backgroundColor(item.source === 'iPhone' ? FEATURE_BLUE_SOFT : FEATURE_AMBER_SOFT)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
    .backgroundColor('#F7F9FC')
    .borderRadius(10)
  }

  @Builder
  freeSlotRow(slot: FreeSlot) {
    Row({ space: 10 }) {
      Column() {
        Text('●')
          .fontSize(9)
          .fontColor(FEATURE_GREEN)
      }
      .width(10)
      Column({ space: 2 }) {
        Text(slot.start + ' — ' + slot.end)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(FEATURE_INK)
        if (slot.note.length > 0) {
          Text(slot.note)
            .fontSize(11)
            .fontColor(FEATURE_SECONDARY)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text((slot.minutes >= 60 ? (slot.minutes / 60).toFixed(1) + ' 小时' : slot.minutes + ' 分钟'))
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(FEATURE_GREEN)
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .backgroundColor('#F0FBF4')
    .borderRadius(12)
    .border({ width: 1, color: '#D9F2E3' })
  }

  /** 点快捷提问：填入问题并立即发起分析。 */
  private quickAsk(question: string): void {
    if (this.analyzeBusy) return;
    this.analyzeQuestion = question;
    this.onAnalyzeFreeTime();
  }

  @Builder
  quickAskChip(label: string, question: string) {
    Button(label)
      .layoutWeight(1)
      .height(32)
      .fontSize(10.5)
      .fontColor(FEATURE_BLUE)
      .backgroundColor(FEATURE_BLUE_SOFT)
      .borderRadius(16)
      .enabled(!this.analyzeBusy)
      .onClick(() => { this.quickAsk(question); })
  }

  /** 底部白色按钮 + 分析结果卡片。 */
  @Builder
  buildFreeTimeCard() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text('◷')
          .fontSize(18)
          .fontColor(FEATURE_BLUE)
        Text('问一句，查日程空闲')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(FEATURE_INK)
          .layoutWeight(1)
      }
      .width('100%')

      Text('输入你想问的话，点下面的「发送」按钮查询。比如「今天有哪些日程」「我明天什么时候有空」，会把 iPhone 和华为两端日程合在一起，告诉你 09:00–21:00 的空档。')
        .fontSize(11.5)
        .fontColor(FEATURE_SECONDARY)
        .lineHeight(17)
        .width('100%')

      // 快捷提问：点一下直接填入并查询
      Row({ space: 8 }) {
        this.quickAskChip('今天的日程', '看看我今天的日程')
        this.quickAskChip('明天何时有空', '我明天什么时候有空')
        this.quickAskChip('明天的安排', '看看我明天的安排')
      }
      .width('100%')

      // 输入栏 + 右侧白色透明发送按钮（同一行）
      Row({ space: 8 }) {
        TextInput({
          placeholder: '例如：看看我今天的日程 / 我明天什么时候有空',
          text: $$this.analyzeQuestion
        })
          .layoutWeight(1)
          .height(46)
          .fontSize(13)
          .backgroundColor('#EEF3F8')
          .borderRadius(12)
          .padding({ left: 12, right: 12 })

        Button() {
          if (this.analyzeBusy) {
            LoadingProgress()
              .width(18)
              .height(18)
              .color(FEATURE_BLUE)
          } else {
            Text('➤')
              .fontSize(19)
              .fontWeight(FontWeight.Bold)
              .fontColor(FEATURE_BLUE)
          }
        }
          .width(46)
          .height(46)
          .backgroundColor(Color.White)
          .borderRadius(12)
          .border({ width: 1.5, color: FEATURE_BLUE })
          .enabled(!this.analyzeBusy)
          .onClick(() => { this.onAnalyzeFreeTime(); })
      }
      .width('100%')

      if (this.analyzeStatus.length > 0) {
        Text(this.analyzeStatus)
          .fontSize(12)
          .fontColor(this.analyzeStatus.startsWith('✗') ? FEATURE_RED : FEATURE_SECONDARY)
          .lineHeight(18)
          .width('100%')
      }

      if (this.analyzeResult !== null) {
        this.buildFreeTimeResult(this.analyzeResult as FreeTimeResult)
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(FEATURE_CARD)
    .borderRadius(16)
    .border({ width: 1, color: FEATURE_LINE })
  }

  /** 分析结果：日期 + 摘要 + 空闲时段列表 + 数据来源。 */
  @Builder
  buildFreeTimeResult(result: FreeTimeResult) {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text(result.date + (result.dateRaw.length > 0 ? '（' + result.dateRaw + '）' : ''))
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor(Color.White)
        Text('共 ' + result.busyCount + ' 项日程')
          .fontSize(11)
          .fontColor('#DCEBFF')
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .backgroundColor(FEATURE_BLUE)
      .borderRadius(12)

      if (result.summary.length > 0) {
        Text(result.summary)
          .fontSize(13)
          .fontColor(FEATURE_INK)
          .lineHeight(19)
          .width('100%')
      }

      // 当日忙闲时间轴（可视化）
      this.timelineBar(result)

      // 当日日程清单（两端合并，逐条标来源）
      Text('当天日程（' + result.agenda.length + ' 项）')
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(FEATURE_SECONDARY)
        .width('100%')
      if (result.agenda.length > 0) {
        ForEach(result.agenda, (item: AgendaItem, idx: number) => {
          this.agendaRow(item)
        }, (item: AgendaItem, idx: number) => idx + '_' + item.start + '_' + item.title)
      } else {
        Text('这一天两端都没有日程。')
          .fontSize(12)
          .fontColor(FEATURE_SECONDARY)
          .width('100%')
      }

      if (result.slots.length > 0) {
        Text('空闲时段（09:00–21:00）')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(FEATURE_SECONDARY)
          .width('100%')
        ForEach(result.slots, (slot: FreeSlot, idx: number) => {
          this.freeSlotRow(slot)
        }, (slot: FreeSlot, idx: number) => idx + '_' + slot.start)
      } else {
        Text('这一天 09:00–21:00 已排满，没有空档。')
          .fontSize(13)
          .fontColor(FEATURE_SECONDARY)
          .width('100%')
      }

      Text('日程来源：iPhone ' + result.iphoneCount + ' 条（含已同步到本机的）· 华为本机 ' + result.huaweiCount + ' 条')
        .fontSize(10.5)
        .fontColor(FEATURE_SECONDARY)
        .lineHeight(15)
        .width('100%')
    }
    .width('100%')
    .padding(12)
    .backgroundColor('#F7FAFD')
    .borderRadius(12)
    .border({ width: 1, color: FEATURE_LINE })
  }

  build() {
    Column() {
      PageHeader({
        title: '日程',
        subtitle: '在 iPhone 日历建日程并同步到华为'
      })
      Scroll() {
        Column({ space: 14 }) {
          FeatureIntro({
            title: '日程',
            status: this.connected ? '即用' : '等待蓝牙',
            tone: this.connected ? 'green' : 'amber',
            connected: this.connected,
            steps: [
              '先在首页或设备页连接 iPhone 星河桥蓝牙。',
              '用语音说一句，或点下方快捷示例生成日程。',
              '在「解析预览」里核对/修改标题、时间、时长、提醒后点发送；iPhone 会请求日历权限。'
            ],
            note: '新建/拉取/修改/删除/同步均走局域网 18084：需 iPhone 星河桥开启「日程同步」且在同一 WiFi。提醒事项暂不支持，统一按日历事件写入。',
            onConnect: () => {
              router.pushUrl({ url: 'pages/DevicePage' });
            }
          })

          // —— AI 语音一句话（语音识别 + DeepSeek 解析，结果全量覆盖「解析预览」）——
          Column({ space: 10 }) {
            Row() {
              Text('语音一句话建日程')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(FEATURE_INK)
                .layoutWeight(1)
              StatusChip({
                text: this.connected ? 'BLE 已连接' : '未连接',
                tone: this.connected ? 'green' : 'amber'
              })
              StatusChip({
                text: this.listening ? '聆听中' : '待命',
                tone: this.listening ? 'red' : 'gray'
              })
            }
            .width('100%')
            Text('说一句“明天下午三点和张三在星巴克开会，提前半小时提醒”，AI 解析后写入下方「解析预览」，可修改后再发送。')
              .fontSize(11.5)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(17)
              .width('100%')

            // 快捷示例（从原「一句话命令」迁过来）：点了直接解析并覆盖预览
            Row({ space: 8 }) {
              Button('明天9点会议')
                .layoutWeight(1)
                .height(34)
                .fontSize(11)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(17)
                .onClick(() => {
                  this.fillPreviewFromCommand('帮我设置明天上午9点的会议日程', 0);
                })
              Button('下午3点半提醒')
                .layoutWeight(1)
                .height(34)
                .fontSize(11)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(17)
                .onClick(() => {
                  this.fillPreviewFromCommand('明天下午3点半提醒我交材料', 1);
                })
              Button('明天九点半')
                .layoutWeight(1)
                .height(34)
                .fontSize(11)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(17)
                .onClick(() => {
                  this.fillPreviewFromCommand('明天上午九点半的会议日程', 0);
                })
            }
            .width('100%')

            Row() {
              TextInput({
                placeholder: this.apiKeyMasked
                  ? 'API Key 已保存（密文），修改请重新输入'
                  : 'DeepSeek API Key（sk-...）',
                text: $$this.apiKey
              })
                .type(InputType.Password)
                .layoutWeight(1)
                .height(40)
                .fontSize(13)
                .backgroundColor('#EEF3F8')
                .borderRadius(10)
                .onChange((value: string) => {
                  // 用户重新输入就退出“已保存”掩码提示
                  if (this.apiKeyMasked) this.apiKeyMasked = false;
                })
              Button('保存')
                .width(64)
                .height(40)
                .fontSize(12)
                .fontColor(Color.White)
                .backgroundColor(FEATURE_BLUE)
                .borderRadius(10)
                .onClick(() => { this.onSaveKey(); })
            }
            .width('100%')

            Button(this.listening ? '■ 停止并识别' : '● 点此开始说话')
              .width('100%')
              .height(40)
              .fontSize(14)
              .fontColor(Color.White)
              .backgroundColor(this.listening ? FEATURE_RED : FEATURE_BLUE)
              .borderRadius(20)
              .enabled(!this.aiBusy)
              .onClick(() => {
                this.onToggleListen('schedule');
              })

            TextInput({
              placeholder: '语音识别结果 / 也可手动输入一句话',
              text: $$this.voiceText
            })
              .width('100%')
              .height(56)
              .fontSize(13)
              .backgroundColor('#EEF3F8')
              .borderRadius(10)

            if (this.asrDebug.length > 0) {
              Text('识别回调：' + this.asrDebug)
                .fontSize(10)
                .fontColor(FEATURE_SECONDARY)
                .width('100%')
            }

            Button(this.aiBusy ? '处理中…' : 'AI 解析并写入 iPhone 日历')
              .width('100%')
              .height(42)
              .fontSize(14)
              .fontColor(Color.White)
              .backgroundColor(FEATURE_GREEN)
              .borderRadius(21)
              .enabled(!this.aiBusy)
              .onClick(() => {
                this.onParseAndSend();
              })

            if (this.aiStatus.length > 0) {
              Text(this.aiStatus)
                .fontSize(12)
                .fontColor(this.aiStatus.startsWith('✗') ? FEATURE_RED : FEATURE_GREEN)
                .lineHeight(17)
                .width('100%')
            }
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          Column({ space: 12 }) {
            // 标题栏
            Row() {
              Row({ space: 6 }) {
                Text('解析预览')
                  .fontSize(16)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(FEATURE_INK)
                Text('可修改')
                  .fontSize(10)
                  .fontColor(FEATURE_BLUE)
                  .backgroundColor(FEATURE_BLUE_SOFT)
                  .borderRadius(8)
                  .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              }
              .layoutWeight(1)
              StatusChip({
                text: this.targetIndex === 1 ? '提醒事项' : '日历',
                tone: this.targetIndex === 1 ? 'amber' : 'blue'
              })
            }
            .width('100%')

            // 摘要卡片：一眼看清最终要写入的内容
            Column({ space: 4 }) {
              Text(this.previewTitle.trim().length > 0 ? this.previewTitle : '未命名日程')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(FEATURE_INK)
                .width('100%')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(`${this.previewDate}  ${this.previewTime}  ·  时长 ${this.previewDurationMinutes || '60'} 分钟  ·  提前 ${this.previewAlarmMinutes || '0'} 分钟提醒`)
                .fontSize(11.5)
                .fontColor(FEATURE_SECONDARY)
                .width('100%')
            }
            .width('100%')
            .padding(12)
            .backgroundColor(FEATURE_BLUE_SOFT)
            .borderRadius(12)

            // 标题
            Column({ space: 4 }) {
              Text('标题')
                .fontSize(11)
                .fontColor(FEATURE_SECONDARY)
                .width('100%')
              TextInput({ placeholder: '如：会议', text: $$this.previewTitle })
                .width('100%')
                .height(38)
                .fontSize(13)
                .fontColor(FEATURE_INK)
                .backgroundColor(FEATURE_FILL)
                .borderRadius(10)
                .padding({ left: 10, right: 10 })
            }
            .width('100%')

            // 日期 + 开始时间
            Row({ space: 8 }) {
              this.previewField('日期', 'YYYY-MM-DD', this.previewDate, (v: string) => { this.previewDate = v; })
              this.previewField('开始时间', 'HH:mm', this.previewTime, (v: string) => { this.previewTime = v; })
            }
            .width('100%')

            // 时长 + 提醒
            Row({ space: 8 }) {
              this.previewField('时长（分钟）', '60', this.previewDurationMinutes, (v: string) => { this.previewDurationMinutes = v; })
              this.previewField('提前提醒（分钟）', '10', this.previewAlarmMinutes, (v: string) => { this.previewAlarmMinutes = v; })
            }
            .width('100%')

            // 地点 + 备注（可选）
            this.previewField('地点（可选）', '如：星巴克', this.previewLocation, (v: string) => { this.previewLocation = v; })
            this.previewField('备注（可选）', '补充说明', this.previewNotes, (v: string) => { this.previewNotes = v; })
            this.previewField('重复（可选）', '每天/每周/每两周/每月/每年', this.previewRecurrence, (v: string) => { this.previewRecurrence = v; })

            // 目标选择
            Column({ space: 4 }) {
              Text('写入目标')
                .fontSize(11)
                .fontColor(FEATURE_SECONDARY)
                .width('100%')
              Row({ space: 8 }) {
                this.targetButton('日历', 0)
                this.targetButton('提醒事项', 1)
              }
              .width('100%')
            }
            .width('100%')
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          Column({ space: 10 }) {
            Row() {
              Text('发送状态')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(FEATURE_INK)
                .layoutWeight(1)
              StatusChip({
                text: this.lanBusy
                  ? '发送中'
                  : (this.message.startsWith('✓') ? '已写入' : '待发送'),
                tone: this.lanBusy ? 'blue'
                  : (this.message.startsWith('✓') ? 'green' : 'gray')
              })
            }
            .width('100%')
            InfoRow({
              label: '目标 IP',
              value: this.ip.length > 0 ? this.ip : '蓝牙自动发现（未连接可手填）'
            })
            if (this.message.length > 0) {
              Text(this.message)
                .fontSize(12)
                .fontColor(this.message.startsWith('✗') ? FEATURE_RED : FEATURE_GREEN)
                .lineHeight(18)
                .width('100%')
                .padding(10)
                .backgroundColor(this.message.startsWith('✗') ? '#FDE8E4' : '#EAF7EF')
                .borderRadius(10)
            }
            Button(this.lanBusy ? '正在发送…' : '发送日程（写入 iPhone 日历）')
              .width('100%')
              .height(46)
              .fontSize(15)
              .fontColor(Color.White)
              .backgroundColor(FEATURE_BLUE)
              .borderRadius(23)
              .enabled(!this.lanBusy)
              .onClick(() => {
                this.send();
              })
            Text('说明：新建走局域网 18084（与拉取/修改/删除同一通道，已验证可用）。' +
              'IP 由蓝牙自动发现；若获取失败，请在下方“管理 iPhone 日程”里手动填写后重试。')
              .fontSize(11)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(17)
              .width('100%')
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          // —— 读/改/删 + 同步到华为日历 ——
          Column({ space: 10 }) {
            Row() {
              Text('管理 iPhone 日程')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(FEATURE_INK)
                .layoutWeight(1)
              StatusChip({
                text: this.ip.length > 0 ? 'IP 已获取' : 'IP 待获取',
                tone: this.ip.length > 0 ? 'green' : 'amber'
              })
            }
            .width('100%')

            Text('通过局域网 18084 端口读取/修改/删除 iPhone 日程。IP 由蓝牙自动发现，也可手动填写。')
              .fontSize(11)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(17)
              .width('100%')

            TextInput({ text: this.ip, placeholder: 'iPhone IP（留空则自动获取）' })
              .height(40)
              .fontSize(13)
              .backgroundColor('#EEF3F8')
              .borderRadius(10)
              .onChange((value: string) => {
                this.ip = value;
              })

            Row({ space: 8 }) {
              Button('测试连接')
                .layoutWeight(1)
                .height(38)
                .fontSize(13)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(19)
                .enabled(!this.lanBusy)
                .onClick(() => this.testConnection())
              Button('拉取日程')
                .layoutWeight(1)
                .height(38)
                .fontSize(13)
                .fontColor(Color.White)
                .backgroundColor(FEATURE_BLUE)
                .borderRadius(19)
                .enabled(!this.lanBusy)
                .onClick(() => this.fetchEvents())
            }
            .width('100%')

            if (this.lanStatus.length > 0) {
              Text(this.lanStatus)
                .fontSize(12)
                .fontColor(FEATURE_SECONDARY)
                .lineHeight(18)
                .width('100%')
            }

            if (this.events.length > 0) {
              Text(`日程列表（${this.events.length} 条，点选进入编辑）`)
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(FEATURE_INK)
                .width('100%')
              List({ space: 8 }) {
                ForEach(this.events, (ev: NearFieldEvent) => {
                  ListItem() {
                    Row() {
                      Column({ space: 2 }) {
                        Text(ev.title)
                          .fontSize(13)
                          .fontColor(FEATURE_INK)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        Text(ev.start)
                          .fontSize(11)
                          .fontColor(FEATURE_SECONDARY)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                      }
                      .layoutWeight(1)
                      .alignItems(HorizontalAlign.Start)
                      if (this.selectedUid === ev.uid) {
                        Text('已选')
                          .fontSize(11)
                          .fontColor(Color.White)
                          .backgroundColor(FEATURE_BLUE)
                          .borderRadius(10)
                          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                      }
                    }
                    .width('100%')
                    .padding(10)
                    .backgroundColor(this.selectedUid === ev.uid ? '#E9F2FF' : '#F5F8FC')
                    .borderRadius(10)
                    .onClick(() => this.selectEvent(ev))
                  }
                }, (ev: NearFieldEvent) => ev.uid)
              }
              .width('100%')
              .height(160)
            }

            if (this.selectedUid.length > 0) {
              Column({ space: 8 }) {
                Text('编辑选中日程')
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(FEATURE_INK)
                  .width('100%')
                TextInput({ text: this.editTitle, placeholder: '标题' })
                  .height(38).fontSize(13).backgroundColor('#EEF3F8').borderRadius(10)
                  .onChange((v: string) => { this.editTitle = v; })
                TextInput({ text: this.editStart, placeholder: '开始 ISO8601，如 2026-12-16T09:00:00+08:00' })
                  .height(38).fontSize(12).backgroundColor('#EEF3F8').borderRadius(10)
                  .onChange((v: string) => { this.editStart = v; })
                TextInput({ text: this.editEnd, placeholder: '结束 ISO8601' })
                  .height(38).fontSize(12).backgroundColor('#EEF3F8').borderRadius(10)
                  .onChange((v: string) => { this.editEnd = v; })
                TextInput({ text: this.editNotes, placeholder: '备注' })
                  .height(38).fontSize(13).backgroundColor('#EEF3F8').borderRadius(10)
                  .onChange((v: string) => { this.editNotes = v; })
                TextInput({ text: this.editLocation, placeholder: '地点' })
                  .height(38).fontSize(13).backgroundColor('#EEF3F8').borderRadius(10)
                  .onChange((v: string) => { this.editLocation = v; })
                TextInput({ text: this.editReminder, placeholder: '提前提醒分钟数（留空为不提醒）' })
                  .height(38).fontSize(13).backgroundColor('#EEF3F8').borderRadius(10)
                  .onChange((v: string) => { this.editReminder = v; })
                Row({ space: 8 }) {
                  Button('保存修改')
                    .layoutWeight(1).height(38).fontSize(13)
                    .fontColor(Color.White).backgroundColor(FEATURE_BLUE).borderRadius(19)
                    .enabled(!this.lanBusy)
                    .onClick(() => this.applyUpdate())
                  Button('删除日程')
                    .layoutWeight(1).height(38).fontSize(13)
                    .fontColor(FEATURE_RED).backgroundColor('#FDE8E4').borderRadius(19)
                    .enabled(!this.lanBusy)
                    .onClick(() => this.removeEvent())
                }
                .width('100%')
              }
              .width('100%')
              .padding(12)
              .backgroundColor('#F5F8FC')
              .borderRadius(12)
            }

            Row() {
              Button('同步到华为日历')
                .layoutWeight(1)
                .height(42)
                .fontSize(14)
                .fontColor(Color.White)
                .backgroundColor(FEATURE_GREEN)
                .borderRadius(21)
                .enabled(!this.lanBusy)
                .onClick(() => this.syncToLocal())
            }
            .width('100%')
            if (this.syncStatus.length > 0) {
              Text(this.syncStatus)
                .fontSize(12)
                .fontColor(FEATURE_SECONDARY)
                .lineHeight(18)
                .width('100%')
            }
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          if (this.message.length > 0) {
            Text(this.message)
              .fontSize(12)
              .fontColor(this.message.startsWith('✗') ? FEATURE_RED : FEATURE_GREEN)
              .lineHeight(18)
              .width('100%')
              .padding(12)
              .backgroundColor(FEATURE_CARD)
              .borderRadius(12)
          }

          // —— 空闲时间分析（白色按钮）——
          this.buildFreeTimeCard()

        }
        .width('100%')
        .padding({ left: 20, right: 20, bottom: 24 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)

      // —— 固定在页面底部的白色圆形语音按钮（无文字无图标，点击开始语音输入问题）——
      Row() {
        Button('')
          .width(56)
          .height(56)
          .backgroundColor(Color.White)
          .borderRadius(28)
          .border({
            width: 2,
            color: this.listening && this.voiceTarget === 'free' ? FEATURE_RED : '#CFDCEC'
          })
          .shadow({ radius: 16, color: '#1A3A6F33', offsetY: 4 })
          .onClick(() => { this.onToggleListen('free'); })
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .padding({ top: 10, bottom: 14 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(FEATURE_BG)
  }
}
