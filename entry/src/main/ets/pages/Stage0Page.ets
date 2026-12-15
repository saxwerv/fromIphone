import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { router } from '@kit.ArkUI';
import { BleLinkService } from '../BleLinkService';
import { FeatureId, ModuleManager } from '../ModuleManager';
import { Stage0BleProbe } from '../Stage0BleProbe';
import {
  FEATURE_BG,
  FEATURE_BLUE,
  FEATURE_CARD,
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

@Entry
@Component
struct Stage0Page {
  @State connected: boolean = false;
  @State active: boolean = false;
  @State busy: boolean = false;
  @State status: string = '未连接';
  @State lastLabel: string = '';
  @State lastSequence: number = 0;
  @State matrixActive: boolean = false;
  @State matrixStatus: string = '';
  @State message: string = '';
  private timer: number = -1;

  aboutToAppear(): void {
    this.refresh();
    this.timer = setInterval(() => this.refresh(), 500);
  }

  aboutToDisappear(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private refresh(): void {
    this.connected = BleLinkService.shared.isConnected();
    this.active = ModuleManager.shared.active === FeatureId.STAGE0;
    this.busy = ModuleManager.shared.busy;
    const probe = Stage0BleProbe.shared;
    this.status = probe.status;
    this.lastLabel = probe.lastTriggerLabel;
    this.lastSequence = probe.lastSequence;
    this.matrixActive = probe.matrixActive;
    this.matrixStatus = probe.matrixStatus;
  }

  private async enable(): Promise<void> {
    if (this.busy) return;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const ok = await ModuleManager.shared.activate(FeatureId.STAGE0, ctx);
      if (!ok) {
        this.message = ModuleManager.shared.lastError;
        return;
      }
      const connected = await Stage0BleProbe.shared.connect();
      this.message = connected ? '阶段 0 已连接，可以触发' : Stage0BleProbe.shared.status;
      this.refresh();
    } catch (error) {
      this.message = '连接失败：' + (error as Error).message;
    }
  }

  private async stop(): Promise<void> {
    if (this.busy) return;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await ModuleManager.shared.deactivate(ctx);
      await this.setKeepScreenOn(false);
      this.message = '阶段 0 已停止，蓝牙心跳已恢复';
      this.refresh();
    } catch (error) {
      this.message = '停止失败：' + (error as Error).message;
    }
  }

  private async trigger(): Promise<void> {
    const ok = await Stage0BleProbe.shared.triggerOnce('manual_' + Date.now());
    this.message = ok ? '已写入触发帧' : Stage0BleProbe.shared.status;
    this.refresh();
  }

  private async startMatrix(kind: string): Promise<void> {
    await this.setKeepScreenOn(true);
    const started = Stage0BleProbe.shared.startMatrix(kind);
    this.message = started ? '矩阵已启动，请保持华为前台' : '已有矩阵在运行';
    this.refresh();
  }

  private async setKeepScreenOn(value: boolean): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const win = await window.getLastWindow(ctx);
      await win.setWindowKeepScreenOn(value);
    } catch {
      // Keep-screen is an enhancement; the test can still run.
    }
  }

  build() {
    Column() {
      PageHeader({
        title: '阶段 0 测试',
        subtitle: '锁屏后台 BLE 唤醒矩阵，仅验收使用'
      })
      Scroll() {
        Column({ space: 14 }) {
          FeatureIntro({
            title: '阶段 0 测试',
            status: this.active ? '运行中' : (this.connected ? '未开启' : '等待蓝牙'),
            tone: this.active ? 'green' : (this.connected ? 'gray' : 'amber'),
            connected: this.connected,
            steps: [
              'iPhone 打开“星河桥”，完成 BLE 服务注册。',
              '华为 BLELive 先连接蓝牙保活。',
              '开始矩阵后不要点亮 iPhone，保持华为 App 在前台。'
            ],
            note: '历史结论：10 分钟锁屏矩阵 0/3，阶段 0 已 STOP；这里只保留测试入口，不要把“一碰传”当已交付功能。',
            onConnect: () => {
              router.pushUrl({ url: 'pages/DevicePage' });
            }
          })

          Column({ space: 10 }) {
            Row() {
              Text('探针状态')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(FEATURE_INK)
                .layoutWeight(1)
              StatusChip({
                text: this.active ? '测试中' : '未开启',
                tone: this.active ? 'green' : 'gray'
              })
            }
            .width('100%')
            InfoRow({ label: '蓝牙', value: this.connected ? '已连接' : '等待连接', tone: this.connected ? 'green' : 'amber' })
            InfoRow({ label: '状态', value: this.status, tone: this.active ? 'blue' : 'amber' })
            if (this.lastSequence > 0) {
              InfoRow({ label: '最近触发', value: `#${this.lastSequence} · ${this.lastLabel}` })
            }
            if (this.matrixStatus.length > 0) {
              InfoRow({ label: '矩阵', value: this.matrixStatus, tone: this.matrixActive ? 'blue' : 'green' })
            }
            if (!this.active) {
              Button('开启阶段 0 测试')
                .width('100%')
                .height(44)
                .fontSize(14)
                .fontColor(Color.White)
                .backgroundColor(FEATURE_BLUE)
                .borderRadius(22)
                .enabled(this.connected)
                .onClick(() => {
                  this.enable();
                })
            } else {
              Button('停止阶段 0 测试')
                .width('100%')
                .height(44)
                .fontSize(14)
                .fontColor(FEATURE_RED)
                .backgroundColor('#FDE8E4')
                .borderRadius(22)
                .onClick(() => {
                  this.stop();
                })
            }
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          if (this.active) {
            Column({ space: 8 }) {
              Button('触发一次')
                .width('100%')
                .height(44)
                .fontSize(14)
                .fontColor(Color.White)
                .backgroundColor(FEATURE_BLUE)
                .borderRadius(22)
                .onClick(() => {
                  this.trigger();
                })
              Row({ space: 8 }) {
                Button('常温矩阵 60m')
                  .layoutWeight(1)
                  .height(40)
                  .fontSize(12)
                  .fontColor(FEATURE_BLUE)
                  .backgroundColor('#E9F2FF')
                  .borderRadius(20)
                  .enabled(!this.matrixActive)
                  .onClick(() => {
                    this.startMatrix('normal');
                  })
                Button('低电量矩阵 30m')
                  .layoutWeight(1)
                  .height(40)
                  .fontSize(12)
                  .fontColor('#B76300')
                  .backgroundColor('#FFF4E6')
                  .borderRadius(20)
                  .enabled(!this.matrixActive)
                  .onClick(() => {
                    this.startMatrix('lowPower');
                  })
              }
              .width('100%')
            }
            .width('100%')
            .padding(16)
            .backgroundColor(FEATURE_CARD)
            .borderRadius(16)
            .border({ width: 1, color: FEATURE_LINE })
          }

          if (this.message.length > 0) {
            Text(this.message)
              .fontSize(12)
              .fontColor(this.message.startsWith('已') || this.message.startsWith('阶段')
                ? FEATURE_GREEN : FEATURE_RED)
              .width('100%')
              .padding(12)
              .backgroundColor(FEATURE_CARD)
              .borderRadius(12)
          }
        }
        .width('100%')
        .padding({ left: 20, right: 20, bottom: 28 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(FEATURE_BG)
  }
}
