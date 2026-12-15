import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { notificationManager } from '@kit.NotificationKit';
import { vibrator } from '@kit.SensorServiceKit';
import { petalMaps } from '@kit.MapKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';

const DOMAIN: number = 0x0008;
const TAG: string = 'XHBR-AGENT';
const PREF_NAME: string = 'clipboard_sync';
const KEY_BASE: string = 'clipboardRelayBase';
const KEY_TOKEN: string = 'clipboardRelayToken';
const KEY_DEVICE: string = 'clipboardDeviceId';
const KEY_CURSOR: string = 'agentCursor';
const KEY_EPOCH: string = 'agentEpoch';
const POLL_INTERVAL_MS: number = 2000;
const REQUEST_TIMEOUT_MS: number = 20000;

interface AgentParams {
  destination?: string;
  text?: string;
  title?: string;
  body?: string;
}

interface AgentCommand {
  taskId: string;
  sourceDeviceId: string;
  targetDeviceId: string;
  action: string;
  params: AgentParams;
  cursor: number;
  createdAt: number;
  expiresAt: number;
}

interface AgentInboxResponse {
  ok: boolean;
  epoch: number;
  events: AgentCommand[];
  nextCursor: number;
  error?: string;
}

function normalizeBaseURL(value: string): string {
  let result: string = value.trim();
  while (result.endsWith('/')) result = result.substring(0, result.length - 1);
  return result;
}

/**
 * Polls the relay's /agent/inbox mailbox and executes allowlisted commands.
 *
 * This is intentionally foreground-only for the first MVP. Background
 * delivery stays a BLE/notification problem; this service must not pretend
 * that a HarmonyOS app can keep an arbitrary HTTP poll alive after suspension.
 */
export class AgentCommandService {
  private static instance: AgentCommandService = new AgentCommandService();

  static get shared(): AgentCommandService {
    return AgentCommandService.instance;
  }

  status: string = '未启动';
  lastAction: string = '';
  lastMessage: string = '';
  lastError: string = '';
  processedCount: number = 0;

  private context: common.UIAbilityContext | null = null;
  private baseURL: string = '';
  private token: string = '';
  private deviceId: string = 'huawei-demo';
  private cursor: number = 0;
  private epoch: number = 0;
  private timer: number = -1;
  private polling: boolean = false;
  private notificationReady: boolean = false;

  async bootstrap(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    await this.requestNotificationPermission();
    await this.reloadConfig();
    this.status = '未启动';
  }

  async start(context: common.UIAbilityContext): Promise<void> {
    await this.bootstrap(context);
    await this.resume();
  }

  stop(): void {
    this.pause();
    this.status = '已停止';
  }

  async resume(): Promise<void> {
    await this.reloadConfig();
    this.startTimer();
    await this.pollNow();
  }

  pause(): void {
    this.stopTimer();
    this.status = '已暂停（前台轮询）';
  }

  async pollNow(): Promise<void> {
    if (this.polling || this.context === null) return;
    if (this.baseURL.length === 0 || this.token.length === 0) {
      this.status = '未配置 relay';
      return;
    }
    this.polling = true;
    try {
      this.status = '正在等待 iPhone 指令';
      const url: string = `${this.baseURL}/agent/inbox?deviceId=` +
        `${encodeURIComponent(this.deviceId)}&after=${this.cursor}&wait=10`;
      const text: string = await this.request(http.RequestMethod.GET, url);
      const response: AgentInboxResponse = JSON.parse(text) as AgentInboxResponse;
      if (!response.ok) {
        throw new Error(response.error ?? 'relay 拒绝了 agent inbox 请求');
      }
      if (response.epoch !== this.epoch) {
        this.epoch = response.epoch;
        this.cursor = 0;
        await this.saveCursor();
      }

      for (const command of response.events) {
        let resultStatus: string = 'success';
        let detail: string = '';
        try {
          detail = await this.execute(command);
          this.lastMessage = detail;
        } catch (error) {
          resultStatus = 'failed';
          detail = (error as Error).message;
          this.lastMessage = detail;
          hilog.error(DOMAIN, TAG, 'command failed: %{public}s', detail);
        }
        await this.postResult(command.taskId, resultStatus, detail);
        await this.ack(command);
        this.cursor = command.cursor;
        await this.saveCursor();
        this.processedCount += 1;
      }

      this.status = this.processedCount > 0
        ? `在线，已处理 ${this.processedCount} 条`
        : '在线，等待指令';
      this.lastError = '';
    } catch (error) {
      this.lastError = (error as Error).message;
      this.status = '等待 relay：' + this.lastError;
      hilog.warn(DOMAIN, TAG, 'poll failed: %{public}s', this.lastError);
    } finally {
      this.polling = false;
    }
  }

  async testRing(): Promise<void> {
    this.lastAction = 'ring';
    try {
      this.lastMessage = await this.ring();
      this.processedCount += 1;
      this.lastError = '';
    } catch (error) {
      this.lastError = (error as Error).message;
    }
  }

  async testNavigate(): Promise<void> {
    this.lastAction = 'navigate';
    try {
      await this.openMap('天安门');
      this.lastMessage = '已打开地图：天安门';
      this.processedCount += 1;
      this.lastError = '';
    } catch (error) {
      this.lastError = (error as Error).message;
    }
  }

  async testClipboard(): Promise<void> {
    this.lastAction = 'clipboard.set';
    try {
      await this.setTextClipboard(`星河桥测试 ${Date.now()}`);
      this.lastMessage = '已写入华为剪贴板';
      this.processedCount += 1;
      this.lastError = '';
    } catch (error) {
      this.lastError = (error as Error).message;
    }
  }

  private async execute(command: AgentCommand): Promise<string> {
    this.lastAction = command.action;
    switch (command.action) {
      case 'ring':
        return await this.ring();
      case 'navigate':
        await this.openMap(command.params.destination ?? '家');
        return `已打开地图：${command.params.destination ?? '家'}`;
      case 'clipboard.set':
        await this.setTextClipboard(command.params.text ?? '');
        return '已写入华为剪贴板';
      case 'notification.show':
        {
          const title: string = command.params.title ?? '星河桥';
          const body: string = command.params.body ?? '';
          const shown: boolean = await this.publishNotification(title, body, 2001);
          const toasted: boolean = this.showToast(`${title}\n${body}`);
          if (!shown && !toasted) {
            throw new Error('通知和应用内提示都失败');
          }
          return shown ? '已显示通知' : '已显示应用内提示（通知权限未开启）';
        }
      case 'camera.open':
        throw new Error('相机指令尚未接入，避免伪报成功');
      case 'flashlight.toggle':
        throw new Error('手电筒指令尚未接入，避免伪报成功');
      case 'tts.speak':
        throw new Error('TTS 指令尚未接入，避免伪报成功');
      default:
        throw new Error(`不支持的指令：${command.action}`);
    }
  }

  private async ring(): Promise<string> {
    const shown: boolean = await this.publishNotification(
      'iPhone 正在找你',
      'Siri 让华为响铃。正常锁屏和音量设置仍然生效。',
      1001,
    );
    let vibrated: boolean = false;
    try {
      vibrator.stopVibrationSync();
    } catch {
      // No active vibration, or the device does not expose stopVibrationSync.
    }
    try {
      await vibrator.startVibration(
        { type: 'time', duration: 2000 },
        { usage: 'alarm' },
      );
      vibrated = true;
    } catch (error) {
      // Vibration is an enhancement; the notification above is the visible
      // fallback when the device or permission does not allow it.
      hilog.warn(DOMAIN, TAG, 'vibration failed: %{public}s',
        (error as Error).message);
    }
    const toasted: boolean = this.showToast('iPhone 正在找你');
    if (shown) return '已响铃并振动';
    if (vibrated) return '已振动并显示应用内提示';
    if (toasted) return '已显示应用内提示（通知/振动不可用）';
    throw new Error('通知、振动和提示都失败');
  }

  private async openMap(destination: string): Promise<void> {
    const text: string = destination.trim();
    if (text.length === 0) throw new Error('目的地为空');
    if (this.context === null) throw new Error('应用上下文不可用');
    const params: petalMaps.TextSearchParams = {
      destinationName: text,
    };
    await petalMaps.openMapTextSearch(this.context, params);
  }

  private async setTextClipboard(text: string): Promise<void> {
    const value: string = text.trim();
    if (value.length === 0) throw new Error('剪贴板文本为空');
    const data = pasteboard.createData(
      pasteboard.MIMETYPE_TEXT_PLAIN,
      value,
    );
    await pasteboard.getSystemPasteboard().setData(data);
  }

  private async publishNotification(
    title: string,
    body: string,
    id: number,
  ): Promise<boolean> {
    if (this.context === null) return false;
    try {
      const info: wantAgent.WantAgentInfo = {
        wants: [{
          bundleName: this.context.abilityInfo.bundleName,
          abilityName: this.context.abilityInfo.name,
        }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: id,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      };
      const agent: WantAgent = await wantAgent.getWantAgent(info);
      const request: notificationManager.NotificationRequest = {
        id,
        content: {
          notificationContentType:
            notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title,
            text: body,
          },
        },
        notificationSlotType:
          notificationManager.SlotType.SOCIAL_COMMUNICATION,
        wantAgent: agent,
      };
      await notificationManager.publish(request);
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'publish notification failed: %{public}s',
        (error as Error).message);
      return false;
    }
  }

  private showToast(message: string): boolean {
    try {
      promptAction.showToast({
        message,
        duration: 3000,
      });
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'toast failed: %{public}s',
        (error as Error).message);
      return false;
    }
  }

  private async requestNotificationPermission(): Promise<void> {
    if (this.context === null || this.notificationReady) return;
    try {
      await notificationManager.requestEnableNotification(this.context);
      this.notificationReady = true;
    } catch (error) {
      this.notificationReady = false;
      hilog.warn(DOMAIN, TAG, 'notification permission not granted: %{public}s',
        (error as Error).message);
    }
  }

  private startTimer(): void {
    if (this.timer !== -1) return;
    this.timer = setInterval(() => {
      this.pollNow().catch((error: Error) => {
        hilog.warn(DOMAIN, TAG, 'timer poll failed: %{public}s', error.message);
      });
    }, POLL_INTERVAL_MS);
  }

  private stopTimer(): void {
    if (this.timer === -1) return;
    clearInterval(this.timer);
    this.timer = -1;
  }

  private async reloadConfig(): Promise<void> {
    if (this.context === null) return;
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      this.baseURL = normalizeBaseURL(
        await store.get(KEY_BASE, '') as string,
      );
      this.token = await store.get(KEY_TOKEN, '') as string;
      this.deviceId = await store.get(KEY_DEVICE, 'huawei-demo') as string;
      this.cursor = await store.get(KEY_CURSOR, 0) as number;
      this.epoch = await store.get(KEY_EPOCH, 0) as number;
    } catch (error) {
      this.lastError = (error as Error).message;
      hilog.warn(DOMAIN, TAG, 'load config failed: %{public}s', this.lastError);
    }
  }

  private async saveCursor(): Promise<void> {
    if (this.context === null) return;
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      await store.put(KEY_CURSOR, this.cursor);
      await store.put(KEY_EPOCH, this.epoch);
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'save cursor failed: %{public}s',
        (error as Error).message);
    }
  }

  private async postResult(
    taskId: string,
    status: string,
    detail: string,
  ): Promise<void> {
    const body: string = JSON.stringify({
      deviceId: this.deviceId,
      taskId,
      status,
      detail,
    });
    await this.request(
      http.RequestMethod.POST,
      `${this.baseURL}/agent/result`,
      body,
    );
  }

  private async ack(command: AgentCommand): Promise<void> {
    const body: string = JSON.stringify({
      deviceId: this.deviceId,
      epoch: this.epoch,
      taskId: command.taskId,
    });
    await this.request(
      http.RequestMethod.POST,
      `${this.baseURL}/agent/ack`,
      body,
    );
  }

  private request(
    method: http.RequestMethod,
    url: string,
    body?: string,
  ): Promise<string> {
    return new Promise((resolve, reject) => {
      const req = http.createHttp();
      const options: http.HttpRequestOptions = {
        method,
        header: {
          'Authorization': `Bearer ${this.token}`,
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
        readTimeout: REQUEST_TIMEOUT_MS,
        connectTimeout: 10000,
      };
      if (body !== undefined) options.extraData = body;
      req.request(url, options)
        .then((response) => {
          const text = typeof response.result === 'string' ? response.result : '';
          if (response.responseCode >= 200 && response.responseCode < 300) {
            resolve(text);
          } else {
            reject(new Error(
              `HTTP ${response.responseCode}: ${text.substring(0, 200)}`,
            ));
          }
        })
        .catch((error: Error) => reject(error))
        .finally(() => req.destroy());
    });
  }
}
