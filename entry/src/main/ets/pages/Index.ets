import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { BleLinkService } from '../BleLinkService';
import { FeatureId, FeatureMeta, FEATURES, ModuleManager } from '../ModuleManager';
import { ContinuityService } from '../ContinuityService';
import {
  ContinuityLaunchIntent,
  ContinuityLaunchListener,
  ContinuityLaunchRequest
} from '../continuity/ContinuityLaunchIntent';
import {
  FEATURE_AMBER,
  FEATURE_BG,
  FEATURE_BLUE,
  FEATURE_CARD,
  FEATURE_FILL,
  FEATURE_GREEN,
  FEATURE_GREEN_SOFT,
  FEATURE_AMBER_SOFT,
  FEATURE_INK,
  FEATURE_LINE,
  FEATURE_RED,
  FEATURE_SECONDARY,
  StatusChip
} from '../components/FeatureChrome';

@Entry
@Component
struct Index {
  @State connected: boolean = false;
  @State bleStatus: string = '未启动';
  @State activeTitle: string = '仅蓝牙保活';
  @State active: FeatureId = FeatureId.NONE;
  @State busy: boolean = false;
  @State message: string = '';
  @State p2pConnected: boolean = false;
  @State p2pStatus: string = '接续 P2P 未连接';
  @State p2pTarget: string = '';
  @State p2pHint: string = '';
  private timer: number = -1;
  private continuityLaunchListener: ContinuityLaunchListener =
    (request: ContinuityLaunchRequest): void => {
      ContinuityLaunchIntent.shared.takePending();
      this.pushContinuity(request);
    };

  aboutToAppear(): void {
    ContinuityLaunchIntent.shared.addListener(this.continuityLaunchListener);
    this.consumeContinuityLaunch();
    this.refresh();
    this.timer = setInterval(() => this.refresh(), 500);
  }

  aboutToDisappear(): void {
    ContinuityLaunchIntent.shared.removeListener(this.continuityLaunchListener);
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private consumeContinuityLaunch(): void {
    const pending: ContinuityLaunchRequest | null =
      ContinuityLaunchIntent.shared.takePending();
    if (pending !== null) this.pushContinuity(pending);
  }

  private pushContinuity(request: ContinuityLaunchRequest): void {
    router.pushUrl({
      url: 'pages/ContinuityPage',
      params: {
        autoOpen: request.autoOpen ? '1' : '0',
        id: request.id
      }
    }).catch((error: Error) => {
      this.message = '打开接续失败：' + error.message;
    });
  }

  private refresh(): void {
    this.connected = BleLinkService.shared.isConnected();
    this.bleStatus = BleLinkService.shared.status;
    this.active = ModuleManager.shared.active;
    this.activeTitle = ModuleManager.shared.activeTitle();
    this.busy = ModuleManager.shared.busy;
    this.p2pConnected = ContinuityService.shared.p2pConnected;
    this.p2pStatus = ContinuityService.shared.p2pStatus;
    this.p2pTarget = ContinuityService.shared.p2pTarget;
    this.p2pHint = ContinuityService.shared.p2pHint;
  }

  private async connectBle(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await BleLinkService.shared.start(ctx);
      this.message = '正在寻找 iPhone 星河桥';
      this.refresh();
    } catch (error) {
      this.message = '连接失败：' + (error as Error).message;
    }
  }

  private async disconnectBle(): Promise<void> {
    await BleLinkService.shared.stop();
    this.message = '蓝牙已断开';
    this.refresh();
  }

  private open(route: string): void {
    router.pushUrl({ url: route }).catch((error: Error) => {
      this.message = '打开页面失败：' + error.message;
    });
  }

  private async openFeature(feature: FeatureMeta): Promise<void> {
    // Every feature page owns its own "enable" gate, so the user can open
    // the page first, read the connection steps, then enable it. In
    // particular, do not skip the gallery instructions when BLE is offline.
    this.open(feature.route);
  }

  private async stopActive(): Promise<void> {
    if (this.active === FeatureId.NONE || this.busy) return;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await ModuleManager.shared.deactivate(ctx);
      this.message = '已停止当前功能，蓝牙保活继续运行';
      this.refresh();
    } catch (error) {
      this.message = '停止失败：' + (error as Error).message;
    }
  }

  private featureStatus(feature: FeatureMeta): string {
    if (this.active === feature.id) return '运行中';
    if (feature.id === FeatureId.CALENDAR) {
      return this.connected ? '即用' : '等待蓝牙';
    }
    if (feature.id === FeatureId.CONTINUITY &&
      ContinuityService.shared.isRunning()) return '后台监听中';
    if (!this.connected) return '等待蓝牙';
    return '未开启';
  }

  private featureTone(feature: FeatureMeta): string {
    if (this.active === feature.id) return 'green';
    if (feature.id === FeatureId.CALENDAR) {
      return this.connected ? 'green' : 'amber';
    }
    if (feature.id === FeatureId.CONTINUITY &&
      ContinuityService.shared.isRunning()) return 'green';
    if (!this.connected) return 'amber';
    return 'gray';
  }

  @Builder
  header() {
    Row() {
      Column({ space: 4 }) {
        Text('星河桥 · 跨设备')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(FEATURE_INK)
          .width('100%')
        Text('蓝牙保活常开，接续自动监听')
          .fontSize(12)
          .fontColor(FEATURE_SECONDARY)
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Button('设备')
        .height(36)
        .fontSize(12)
        .fontColor(FEATURE_BLUE)
        .backgroundColor('#E9F2FF')
        .borderRadius(18)
        .onClick(() => this.open('pages/DevicePage'))
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 12 })
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  connectionCard() {
    Column({ space: 12 }) {
      Row() {
        Circle()
          .width(9)
          .height(9)
          .fill(this.connected ? FEATURE_GREEN : '#D1D5DB')
        Column({ space: 3 }) {
          Text(this.connected ? '蓝牙保活已连接' : '等待连接 iPhone')
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor(FEATURE_INK)
            .width('100%')
          Text(this.bleStatus)
            .fontSize(11)
            .fontColor(FEATURE_SECONDARY)
            .width('100%')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        StatusChip({
          text: this.connected ? '常开' : '需连接',
          tone: this.connected ? 'green' : 'amber'
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Top)

      Column({ space: 4 }) {
        Row({ space: 8 }) {
          Circle()
            .width(9)
            .height(9)
            .fill(this.p2pConnected ? FEATURE_GREEN : '#D1D5DB')
          Text(this.p2pConnected ? 'Wi-Fi P2P 已连接' : 'Wi-Fi P2P 未连接')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.p2pConnected ? FEATURE_GREEN : FEATURE_INK)
            .layoutWeight(1)
          StatusChip({
            text: this.p2pConnected ? 'P2P' : (this.p2pHint.length > 0 ? '检查' : '待连接'),
            tone: this.p2pConnected ? 'green' : 'amber'
          })
        }
        .width('100%')
        Text(this.p2pConnected
          ? this.p2pTarget
          : (this.p2pHint.length > 0 ? this.p2pHint : '等待蓝牙交换 iPhone 地址；同一 Wi-Fi 下自动更新'))
          .fontSize(10.5)
          .fontColor(FEATURE_SECONDARY)
          .lineHeight(15)
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .padding(12)
      .backgroundColor(this.p2pConnected
        ? FEATURE_GREEN_SOFT
        : (this.p2pHint.length > 0 ? FEATURE_AMBER_SOFT : FEATURE_FILL))
      .borderRadius(12)
      .onClick(() => this.open('pages/ContinuityPage'))

      Row({ space: 8 }) {
        Button(this.connected ? '重新连接' : '连接 iPhone')
          .layoutWeight(1)
          .height(40)
          .fontSize(13)
          .fontColor(Color.White)
          .backgroundColor(FEATURE_BLUE)
          .borderRadius(20)
          .onClick(() => {
            this.connectBle();
          })
        Button('设备与连接')
          .layoutWeight(1)
          .height(40)
          .fontSize(13)
          .fontColor(FEATURE_BLUE)
          .backgroundColor('#E9F2FF')
          .borderRadius(20)
          .onClick(() => this.open('pages/DevicePage'))
      }
      .width('100%')
      if (this.connected) {
        Button('断开蓝牙')
          .width('100%')
          .height(38)
          .fontSize(12)
          .fontColor(FEATURE_RED)
          .backgroundColor('#FDE8E4')
          .borderRadius(19)
          .onClick(() => {
            this.disconnectBle();
          })
      }
    }
    .width('100%')
    .padding(16)
    .backgroundColor(FEATURE_CARD)
    .borderRadius(18)
    .border({ width: 1, color: FEATURE_LINE })
  }

  @Builder
  currentCard() {
    Row() {
      Column({ space: 3 }) {
        Text('当前功能')
          .fontSize(11)
          .fontColor(FEATURE_SECONDARY)
          .width('100%')
        Text(this.activeTitle)
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor(FEATURE_INK)
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      if (this.active !== FeatureId.NONE) {
        Button('停止')
          .height(34)
          .fontSize(12)
          .fontColor(FEATURE_RED)
          .backgroundColor('#FDE8E4')
          .borderRadius(17)
          .enabled(!this.busy)
          .onClick(() => {
            this.stopActive();
          })
      } else {
        StatusChip({ text: '仅保活', tone: 'blue' })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .backgroundColor(FEATURE_CARD)
    .borderRadius(16)
    .border({ width: 1, color: FEATURE_LINE })
  }

  @Builder
  featureRow(feature: FeatureMeta) {
    Row({ space: 12 }) {
      Text(feature.glyph)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(feature.tint)
        .textAlign(TextAlign.Center)
        .width(42)
        .height(42)
        .backgroundColor(feature.soft)
        .borderRadius(12)
      Column({ space: 3 }) {
        Text(feature.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(FEATURE_INK)
          .width('100%')
        Text(feature.subtitle)
          .fontSize(11)
          .fontColor(FEATURE_SECONDARY)
          .width('100%')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      StatusChip({ text: this.featureStatus(feature), tone: this.featureTone(feature) })
      Text('›')
        .fontSize(20)
        .fontColor('#B8BFC8')
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .backgroundColor(FEATURE_CARD)
    .borderRadius(14)
    .border({ width: 1, color: FEATURE_LINE })
    .onClick(() => {
      this.openFeature(feature);
    })
  }

  @Builder
  simpleRow(icon: string, title: string, subtitle: string, route: string, advanced: boolean) {
    Row({ space: 12 }) {
      Text(icon)
        .fontSize(21)
        .width(42)
        .height(42)
        .textAlign(TextAlign.Center)
        .backgroundColor(FEATURE_FILL)
        .borderRadius(12)
      Column({ space: 3 }) {
        Text(title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(FEATURE_INK)
          .width('100%')
        Text(subtitle)
          .fontSize(11)
          .fontColor(FEATURE_SECONDARY)
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      if (advanced) {
        StatusChip({ text: '高级', tone: 'amber' })
      }
      Text('›')
        .fontSize(20)
        .fontColor('#B8BFC8')
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .backgroundColor(FEATURE_CARD)
    .borderRadius(14)
    .border({ width: 1, color: FEATURE_LINE })
    .onClick(() => this.open(route))
  }

  build() {
    Column() {
      this.header()
      Scroll() {
        Column({ space: 12 }) {
          this.connectionCard()
          this.currentCard()

          Text('功能')
            .fontSize(12)
            .fontColor(FEATURE_SECONDARY)
            .width('100%')
            .padding({ left: 2, top: 4 })

          ForEach(FEATURES, (feature: FeatureMeta) => {
            this.featureRow(feature)
          }, (feature: FeatureMeta) => feature.id)

          Text('设置与测试')
            .fontSize(12)
            .fontColor(FEATURE_SECONDARY)
            .width('100%')
            .padding({ left: 2, top: 4 })

          this.simpleRow('连', '设备与连接', '蓝牙保活、扫码、IP / 端口 / Token', 'pages/DevicePage', false)
          this.simpleRow('测', '阶段 0 测试', '锁屏 BLE 唤醒矩阵，仅验收使用', 'pages/Stage0Page', true)

          Text('冷启动只启动蓝牙保活；每个功能独立页面，切换会先停止上一个功能。')
            .fontSize(11)
            .fontColor(FEATURE_SECONDARY)
            .lineHeight(17)
            .width('100%')
            .padding({ top: 4 })

          if (this.message.length > 0) {
            Text(this.message)
              .fontSize(12)
              .fontColor(this.message.startsWith('已') || this.message.startsWith('正在')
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
