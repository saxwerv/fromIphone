import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BleLinkService, BleStateListener } from './BleLinkService';
import { ContinuityService } from './ContinuityService';
import { HuaweiContinuityStore } from './continuity/HuaweiContinuityStore';
import { ShareRelayService } from './continuity/ShareRelayService';
import {
  ClipboardDirectServer,
  CalendarInboundServer
} from './continuity/ContinuityDirectServer';
import { ClipboardSyncService } from './ClipboardSyncService';
import { AgentCommandService } from './AgentCommandService';
import { Stage0BleProbe } from './Stage0BleProbe';
import { HuaweiFileServer } from './fs/HuaweiFileServer';

const DOMAIN: number = 0x000A;
const TAG: string = 'XHBR-MODULE';

export enum FeatureId {
  NONE = 'none',
  CLIPBOARD = 'clipboard',
  CONTINUITY = 'continuity',
  FILES = 'files',
  GALLERY = 'gallery',
  AGENT = 'agent',
  CALENDAR = 'calendar',
  STAGE0 = 'stage0'
}

export interface FeatureMeta {
  id: FeatureId;
  title: string;
  subtitle: string;
  glyph: string;
  tint: string;
  soft: string;
  route: string;
}

export const FEATURES: FeatureMeta[] = [
  {
    id: FeatureId.CLIPBOARD,
    title: '剪贴板同步',
    subtitle: 'iPhone 复制，华为直接粘贴',
    glyph: '剪',
    tint: '#2F6BFF',
    soft: '#EAF1FF',
    route: 'pages/ClipboardPage'
  },
  {
    id: FeatureId.CONTINUITY,
    title: '跨设备接续',
    subtitle: '网页、B 站、文本和文件接到华为',
    glyph: '接',
    tint: '#6B4EFF',
    soft: '#F1EDFF',
    route: 'pages/ContinuityPage'
  },
  {
    id: FeatureId.FILES,
    title: '分布式文管',
    subtitle: '双向浏览、上传和下载文件',
    glyph: '文',
    tint: '#1F9D55',
    soft: '#E9F7F1',
    route: 'pages/FilesPage'
  },
  {
    id: FeatureId.GALLERY,
    title: '分布式图库',
    subtitle: '浏览 iPhone 相册并保存到华为',
    glyph: '图',
    tint: '#B88414',
    soft: '#FFF4E5',
    route: 'pages/GalleryPage'
  },
  {
    id: FeatureId.AGENT,
    title: 'Siri 指令',
    subtitle: '让华为响铃、导航或写剪贴板',
    glyph: 'S',
    tint: '#2A8F9A',
    soft: '#EAF6FA',
    route: 'pages/AgentPage'
  },
  {
    id: FeatureId.CALENDAR,
    title: '日程',
    subtitle: '在 iPhone 日历/提醒事项建日程',
    glyph: '历',
    tint: '#C2410C',
    soft: '#FFF1E8',
    route: 'pages/SchedulePage'
  }
];

export class ModuleManager {
  private static instance: ModuleManager = new ModuleManager();

  static get shared(): ModuleManager {
    return ModuleManager.instance;
  }

  active: FeatureId = FeatureId.NONE;
  busy: boolean = false;
  lastError: string = '';

  private context: common.UIAbilityContext | null = null;
  private bleStateListener: BleStateListener =
    (connected: boolean, status: string): void => {
      this.onBleState(connected, status);
    };

  private constructor() {
  }

  async initialize(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    await ContinuityService.shared.bootstrap(context);
    await ContinuityService.shared.updateLocalNetworkInfo();
    await HuaweiContinuityStore.shared.attach(context);
    this.active = FeatureId.NONE;
    BleLinkService.shared.addStateListener(this.bleStateListener);
    await ShareRelayService.shared.start();
    // iPhone 日历变更推送监听（18086）常驻，与功能互斥状态机无关。
    await this.ensureCalendarInbound(context);
    hilog.info(DOMAIN, TAG, 'initialized, manual bluetooth connection only');
  }

  /** 确保 iPhone→华为 日历自动同步的入站监听在运行。 */
  private async ensureCalendarInbound(context: common.UIAbilityContext): Promise<void> {
    if (CalendarInboundServer.shared.running) return;
    const started: boolean = await CalendarInboundServer.shared.start(context);
    if (!started) {
      hilog.warn(DOMAIN, TAG, 'calendar inbound start failed %{public}s',
        CalendarInboundServer.shared.lastError);
    }
  }

  isBleReady(): boolean {
    return BleLinkService.shared.isConnected();
  }

  activeTitle(): string {
    if (this.active === FeatureId.NONE) {
      return ContinuityService.shared.isRunning()
        ? '接续后台监听中'
        : '仅蓝牙保活';
    }
    for (const feature of FEATURES) {
      if (feature.id === this.active) return feature.title;
    }
    return this.active === FeatureId.STAGE0 ? '阶段 0 测试' : '未开启';
  }

  continuityEnabled(): boolean {
    return this.active === FeatureId.CONTINUITY &&
      ContinuityService.shared.isRunning();
  }

  async activate(id: FeatureId, context: common.UIAbilityContext): Promise<boolean> {
    if (id === FeatureId.CALENDAR) {
      // 日程页无长驻模块，只在发送时短暂使用 BLE；不抢占当前功能。
      this.lastError = '';
      hilog.info(DOMAIN, TAG, 'calendar is stateless, activate passthrough');
      return true;
    }
    if (this.busy) return false;
    if (this.active === id) {
      if (id === FeatureId.CLIPBOARD &&
        !ClipboardDirectServer.shared.running) {
        const restarted: boolean =
          await ClipboardDirectServer.shared.start(context);
        if (!restarted) {
          this.lastError = ClipboardDirectServer.shared.lastError;
          return false;
        }
      }
      if (id === FeatureId.CLIPBOARD) {
        await ClipboardSyncService.shared.startBleFallback(context);
      }
      if (id === FeatureId.CONTINUITY &&
        !ContinuityService.shared.isRunning()) {
        await ContinuityService.shared.start(context);
      }
      if (id === FeatureId.FILES) {
        try {
          await this.ensureHuaweiFileServer(context);
        } catch (error) {
          this.lastError = (error as Error).message;
          hilog.error(DOMAIN, TAG, 'restart Huawei files failed %{public}s',
            this.lastError);
          return false;
        }
      }
      return true;
    }
    if (!BleLinkService.shared.isConnected()) {
      this.lastError = '请先连接 iPhone 蓝牙保活';
      return false;
    }
    this.busy = true;
    this.lastError = '';
    try {
      if (this.active !== FeatureId.NONE) {
        await this.stopActive(context);
      }
      if (id === FeatureId.CONTINUITY) {
        await ContinuityService.shared.start(context);
        this.active = FeatureId.CONTINUITY;
      } else {
        if (ContinuityService.shared.isRunning()) {
          ContinuityService.shared.stop();
        }
        switch (id) {
          case FeatureId.CLIPBOARD: {
            const started: boolean =
              await ClipboardDirectServer.shared.start(context);
            if (!started) {
              throw new Error(ClipboardDirectServer.shared.lastError);
            }
            await ClipboardSyncService.shared.startBleFallback(context);
            break;
          }
          case FeatureId.AGENT:
            await AgentCommandService.shared.start(context);
            break;
          case FeatureId.STAGE0:
            break;
          case FeatureId.FILES:
            await this.ensureHuaweiFileServer(context);
            break;
          case FeatureId.GALLERY:
            break;
          default:
            break;
        }
        this.active = id;
      }
      hilog.info(DOMAIN, TAG, 'activated %{public}s', id);
      return true;
    } catch (error) {
      this.lastError = (error as Error).message;
      this.active = FeatureId.NONE;
      hilog.error(DOMAIN, TAG, 'activate failed %{public}s', this.lastError);
      return false;
    } finally {
      this.busy = false;
    }
  }

  async deactivate(context: common.UIAbilityContext): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      await this.stopActive(context);
      this.active = FeatureId.NONE;
      this.lastError = '';
    } finally {
      this.busy = false;
    }
  }

  async setContinuityEnabled(
    enabled: boolean,
    context: common.UIAbilityContext
  ): Promise<boolean> {
    if (enabled) {
      return this.activate(FeatureId.CONTINUITY, context);
    }
    if (this.active === FeatureId.CONTINUITY) {
      this.active = FeatureId.NONE;
    }
    ContinuityService.shared.stop();
    this.lastError = '';
    return true;
  }

  async onForeground(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    await this.ensureCalendarInbound(context);
    if (BleLinkService.shared.isConnected()) {
      await BleLinkService.shared.refreshNetworkEndpoint();
    }
    if (this.active === FeatureId.CONTINUITY &&
      BleLinkService.shared.isConnected()) {
      await ContinuityService.shared.resume();
    } else if (this.active === FeatureId.AGENT) {
      await AgentCommandService.shared.resume();
    }
    if (this.active === FeatureId.FILES) {
      try {
        await this.ensureHuaweiFileServer(context);
      } catch (error) {
        this.lastError = (error as Error).message;
        hilog.error(DOMAIN, TAG, 'foreground Huawei files restart failed %{public}s',
          this.lastError);
      }
    }
  }

  onBackground(): void {
    if (this.active === FeatureId.CONTINUITY) {
      ContinuityService.shared.pause();
    }
    if (this.active === FeatureId.AGENT) {
      AgentCommandService.shared.pause();
    }
  }

  private async stopActive(context: common.UIAbilityContext): Promise<void> {
    const previous: FeatureId = this.active;
    if (previous === FeatureId.CLIPBOARD) {
      ClipboardSyncService.shared.stopBleFallback();
      await ClipboardDirectServer.shared.stop();
    } else if (previous === FeatureId.CONTINUITY) {
      ContinuityService.shared.stop();
    } else if (previous === FeatureId.AGENT) {
      AgentCommandService.shared.stop();
    } else if (previous === FeatureId.STAGE0) {
      await Stage0BleProbe.shared.stop();
    } else if (previous === FeatureId.FILES) {
      await HuaweiFileServer.shared().stop();
    }
    if (HuaweiFileServer.shared().isRunning()) {
      await HuaweiFileServer.shared().stop();
    }
    hilog.info(DOMAIN, TAG, 'stopped %{public}s', previous);
  }

  private async ensureHuaweiFileServer(context: common.UIAbilityContext): Promise<void> {
    const server: HuaweiFileServer = HuaweiFileServer.shared();
    if (!server.isRunning()) {
      await server.start(context);
    }
    const endpoint = BleLinkService.shared.lastEndpoint;
    const peerIP: string = endpoint !== null ? endpoint.ip : '';
    server.refreshNetworkStatus(peerIP).then((status) => {
      hilog.info(DOMAIN, TAG,
        'Huawei files ready running=%{public}s address=%{public}s health=%{public}s',
        String(status.running), status.address, String(status.healthOk));
    }).catch((error: Error) => {
      hilog.warn(DOMAIN, TAG, 'Huawei files health failed %{public}s', error.message);
    });
    const published: boolean = await BleLinkService.shared.republishHuaweiEndpoint();
    if (!published) {
      hilog.warn(DOMAIN, TAG, 'Huawei endpoint republish skipped');
    }
    this.lastError = '';
  }

  private onBleState(connected: boolean, status: string): void {
    hilog.info(DOMAIN, TAG, 'ble state connected=%{public}s status=%{public}s',
      `${connected}`, status);
  }
}
