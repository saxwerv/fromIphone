import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { BleLinkService } from '../BleLinkService';
import { FeatureId, ModuleManager } from '../ModuleManager';
import {
  ClipboardDirectServer,
  ClipboardPushItem
} from '../continuity/ContinuityDirectServer';
import {
  FEATURE_BG,
  FEATURE_BLUE,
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

@Entry
@Component
struct ClipboardPage {
  @State connected: boolean = false;
  @State active: boolean = false;
  @State busy: boolean = false;
  @State status: string = '未开启';
  @State heartbeats: number = 0;
  @State applied: number = 0;
  @State cursor: number = 0;
  @State lastPreview: string = '';
  @State history: ClipboardPushItem[] = [];
  @State message: string = '';
  private timer: number = -1;

  aboutToAppear(): void {
    this.bootstrap();
    this.timer = setInterval(() => this.refresh(), 500);
  }

  aboutToDisappear(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private async bootstrap(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await BleLinkService.shared.start(ctx);
      this.refresh();
    } catch (error) {
      this.message = '读取配置失败：' + (error as Error).message;
    }
  }

  private refresh(): void {
    this.connected = BleLinkService.shared.isConnected();
    this.active = ModuleManager.shared.active === FeatureId.CLIPBOARD &&
      ClipboardDirectServer.shared.running;
    this.busy = ModuleManager.shared.busy;
    const service = ClipboardDirectServer.shared;
    this.status = service.status;
    this.heartbeats = BleLinkService.shared.heartbeatCount;
    this.applied = service.appliedCount;
    this.cursor = service.cursor;
    this.lastPreview = service.lastPreview;
    this.history = service.history.slice();
  }

  private async toggle(): Promise<void> {
    if (this.busy) return;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.active) {
        await ModuleManager.shared.deactivate(ctx);
        this.message = '剪贴板同步已停止';
      } else {
        const ok = await ModuleManager.shared.activate(FeatureId.CLIPBOARD, ctx);
        this.message = ok ? '剪贴板同步已开启' : ModuleManager.shared.lastError;
      }
      this.refresh();
    } catch (error) {
      this.message = '操作失败：' + (error as Error).message;
    }
  }

  private async requestSync(): Promise<void> {
    const ok = await ClipboardDirectServer.shared.requestSync();
    this.message = ok ? '已请求 iPhone 推送剪贴板' : '蓝牙未连接，暂时无法请求';
    this.refresh();
  }

  private async fetchNow(): Promise<void> {
    this.message = ClipboardDirectServer.shared.running
      ? '18082 接收端正在运行'
      : '18082 接收端未运行';
    this.refresh();
  }

  private async copyHistory(item: ClipboardPushItem): Promise<void> {
    try {
      await ClipboardDirectServer.shared.copyHistory(item);
      this.message = '已重新写入系统剪贴板';
      this.refresh();
    } catch (error) {
      this.message = '写入失败：' + (error as Error).message;
    }
  }

  build() {
    Column() {
      PageHeader({
        title: '剪贴板同步',
        subtitle: 'iPhone 复制，华为直接粘贴'
      })
      Scroll() {
        Column({ space: 14 }) {
          FeatureIntro({
            title: '剪贴板同步',
            status: this.active ? '运行中' : (this.connected ? '未开启' : '等待蓝牙'),
            tone: this.active ? 'green' : (this.connected ? 'gray' : 'amber'),
            connected: this.connected,
            steps: [
              'iPhone 打开“星河桥”，允许蓝牙和通知。',
              '华为打开 BLELive，等到“已连接 iPhone 星河桥”。',
              '开启后华为监听 18082；iPhone 复制后直接推送到华为。'
            ],
            note: 'iOS 不允许第三方 App 在后台静默读剪贴板；未自动同步时，打开一次星河桥或配置 Shortcuts 通知自动化。',
            onConnect: () => {
              router.pushUrl({ url: 'pages/DevicePage' });
            }
          })

          Column({ space: 10 }) {
            Row() {
              Text('同步状态')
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
            InfoRow({ label: '心跳', value: `${this.heartbeats}` })
            InfoRow({ label: '已接收事件', value: `${this.applied} 条` })
            InfoRow({ label: '游标', value: `${this.cursor}` })
            InfoRow({ label: '状态', value: this.status, tone: this.active ? 'blue' : 'amber' })
            InfoRow({
              label: '接收端口',
              value: '18082 · iPhone 推送到华为',
              tone: ClipboardDirectServer.shared.running ? 'green' : 'amber'
            })
            if (this.lastPreview.length > 0) {
              Text('最近写入系统剪贴板')
                .fontSize(11)
                .fontColor(FEATURE_SECONDARY)
                .width('100%')
              Text(this.lastPreview)
                .fontSize(13)
                .fontColor(FEATURE_INK)
                .maxLines(3)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
                .padding(10)
                .backgroundColor(FEATURE_FILL)
                .borderRadius(10)
            }
            Text('华为是剪贴板接收端：iPhone 通过局域网直接 POST 到华为 18082，不再由华为轮询 iPhone。')
              .fontSize(10.5)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(16)
              .width('100%')
            Button(this.active ? '停止剪贴板同步' : '开启剪贴板同步')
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
            Row({ space: 8 }) {
              Button('立即同步')
                .layoutWeight(1)
                .height(40)
                .fontSize(13)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(20)
                .enabled(this.connected)
                .onClick(() => {
                  this.requestSync();
                })
              Button('刷新一次')
                .layoutWeight(1)
                .height(40)
                .fontSize(13)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(20)
                .enabled(this.active)
                .onClick(() => {
                  this.fetchNow();
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          if (this.history.length > 0) {
            Column({ space: 8 }) {
              Text('最近收到')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(FEATURE_INK)
                .width('100%')
              ForEach(this.history, (item: ClipboardPushItem) => {
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(item.preview)
                      .fontSize(12)
                      .fontColor(FEATURE_INK)
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .width('100%')
                    Text(`${item.kind === 'otp' ? '验证码' : '文本'} · 游标 ${item.cursor}`)
                      .fontSize(10)
                      .fontColor(FEATURE_SECONDARY)
                      .width('100%')
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  Button('复制')
                    .height(28)
                    .fontSize(11)
                    .fontColor(FEATURE_BLUE)
                    .backgroundColor('#E9F2FF')
                    .borderRadius(14)
                    .onClick(() => {
                      this.copyHistory(item);
                    })
                }
                .width('100%')
                .padding(10)
                .backgroundColor(FEATURE_FILL)
                .borderRadius(10)
              }, (item: ClipboardPushItem) => item.eventId)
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
              .fontColor(this.message.startsWith('已') || this.message.startsWith('剪贴板')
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
