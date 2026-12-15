import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { BleLinkService } from '../BleLinkService';
import { FeatureId, ModuleManager } from '../ModuleManager';
import { AgentCommandService } from '../AgentCommandService';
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
struct AgentPage {
  @State connected: boolean = false;
  @State active: boolean = false;
  @State busy: boolean = false;
  @State status: string = '';
  @State lastAction: string = '';
  @State lastMessage: string = '';
  @State processed: number = 0;
  @State error: string = '';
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
    this.active = ModuleManager.shared.active === FeatureId.AGENT;
    this.busy = ModuleManager.shared.busy;
    const service = AgentCommandService.shared;
    this.status = service.status;
    this.lastAction = service.lastAction;
    this.lastMessage = service.lastMessage;
    this.processed = service.processedCount;
    this.error = service.lastError;
  }

  private async toggle(): Promise<void> {
    if (this.busy) return;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.active) {
        await ModuleManager.shared.deactivate(ctx);
        this.message = 'Siri 指令已停止';
      } else {
        const ok = await ModuleManager.shared.activate(FeatureId.AGENT, ctx);
        this.message = ok ? 'Siri 指令已开启' : ModuleManager.shared.lastError;
      }
      this.refresh();
    } catch (error) {
      this.message = '操作失败：' + (error as Error).message;
    }
  }

  private async ring(): Promise<void> {
    await AgentCommandService.shared.testRing();
    this.message = AgentCommandService.shared.lastMessage;
    this.refresh();
  }

  private async navigate(): Promise<void> {
    await AgentCommandService.shared.testNavigate();
    this.message = AgentCommandService.shared.lastMessage;
    this.refresh();
  }

  private async clipboard(): Promise<void> {
    await AgentCommandService.shared.testClipboard();
    this.message = AgentCommandService.shared.lastMessage;
    this.refresh();
  }

  build() {
    Column() {
      PageHeader({
        title: 'Siri 指令',
        subtitle: '让 iPhone 通过 relay 指挥华为'
      })
      Scroll() {
        Column({ space: 14 }) {
          FeatureIntro({
            title: 'Siri 指令',
            status: this.active ? '运行中' : (this.connected ? '未开启' : '等待蓝牙'),
            tone: this.active ? 'green' : (this.connected ? 'gray' : 'amber'),
            connected: this.connected,
            steps: [
              'iPhone 星河桥设置里配置 relay 地址、Token 和 Device ID。',
              '华为 BLELive 等到“已连接 iPhone 星河桥”。',
              '对 iPhone 说“用星河桥找我的华为”，或在本页点测试按钮。'
            ],
            note: '华为端是前台轮询；切到后台会暂停，命令会在回到前台后继续处理。',
            onConnect: () => {
              router.pushUrl({ url: 'pages/DevicePage' });
            }
          })

          Column({ space: 10 }) {
            Row() {
              Text('指令状态')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(FEATURE_INK)
                .layoutWeight(1)
              StatusChip({
                text: this.active ? '运行中' : '未开启',
                tone: this.active ? 'green' : 'gray'
              })
            }
            .width('100%')
            InfoRow({ label: '蓝牙', value: this.connected ? '已连接' : '等待连接', tone: this.connected ? 'green' : 'amber' })
            InfoRow({ label: '状态', value: this.status, tone: this.active ? 'blue' : 'amber' })
            InfoRow({ label: '已执行', value: `${this.processed}` })
            InfoRow({ label: '最近动作', value: this.lastAction.length > 0 ? this.lastAction : '无' })
            if (this.lastMessage.length > 0) {
              Text(this.lastMessage)
                .fontSize(12)
                .fontColor(FEATURE_INK)
                .width('100%')
                .padding(10)
                .backgroundColor('#EEF3F8')
                .borderRadius(10)
            }
            Button(this.active ? '停止 Siri 指令' : '开启 Siri 指令')
              .width('100%')
              .height(46)
              .fontSize(15)
              .fontColor(Color.White)
              .backgroundColor(this.active ? FEATURE_RED : FEATURE_BLUE)
              .borderRadius(23)
              .enabled(!this.busy && (this.active || this.connected))
              .onClick(() => {
                this.toggle();
              })
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          Column({ space: 8 }) {
            Text('本机测试')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(FEATURE_INK)
              .width('100%')
            Row({ space: 8 }) {
              Button('响铃')
                .layoutWeight(1)
                .height(40)
                .fontSize(13)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(20)
                .enabled(this.active)
                .onClick(() => {
                  this.ring();
                })
              Button('导航')
                .layoutWeight(1)
                .height(40)
                .fontSize(13)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(20)
                .enabled(this.active)
                .onClick(() => {
                  this.navigate();
                })
              Button('剪贴板')
                .layoutWeight(1)
                .height(40)
                .fontSize(13)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(20)
                .enabled(this.active)
                .onClick(() => {
                  this.clipboard();
                })
            }
            .width('100%')
            Text('支持 ring / navigate / clipboard.set / notification.show；camera、flashlight、tts 尚未接入。')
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

          if (this.error.length > 0) {
            Text(this.error)
              .fontSize(11)
              .fontColor(FEATURE_RED)
              .width('100%')
              .padding(12)
              .backgroundColor(FEATURE_CARD)
              .borderRadius(12)
          }
          if (this.message.length > 0) {
            Text(this.message)
              .fontSize(12)
              .fontColor(this.message.startsWith('已') || this.message.startsWith('Siri')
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
