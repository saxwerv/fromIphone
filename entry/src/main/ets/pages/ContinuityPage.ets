import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { BleLinkService } from '../BleLinkService';
import { ModuleManager } from '../ModuleManager';
import { ContinuityService } from '../ContinuityService';
import { ContinuityNotifier } from '../continuity/ContinuityNotifier';
import { BilibiliProgressService } from '../BilibiliProgressService';
import {
  ContinuityRecordV1,
  ContinuitySource
} from '../ContinuityRecord';
import { ContentActionState } from '../ContentActions';
import {
  RouteContentKind,
  RouteDecision,
  RouteKind,
  SharedItemKind
} from '../ContentRouter';
import {
  FEATURE_AMBER,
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

interface ContinuityPageParams {
  id?: string;
  autoOpen?: string | number | boolean;
}

@Entry
@Component
struct ContinuityPage {
  @State connected: boolean = false;
  @State active: boolean = false;
  @State busy: boolean = false;
  @State status: string = '';
  @State source: ContinuitySource = ContinuitySource.NONE;
  @State record: ContinuityRecordV1 | null = null;
  @State decision: RouteDecision | null = null;
  @State actionState: ContentActionState = ContentActionState.READY;
  @State actionMessage: string = '';
  @State resumeLabel: string = '';
  @State error: string = '';
  @State message: string = '';
  @State directReachable: boolean = false;
  @State directError: string = '';
  @State p2pConnected: boolean = false;
  @State p2pStatus: string = '';
  @State p2pTarget: string = '';
  @State p2pPeerIP: string = '';
  @State p2pLocalIP: string = '';
  @State p2pVpnWarning: boolean = false;
  @State p2pSubnetMismatch: boolean = false;
  @State p2pHint: string = '';
  @State notificationEnabled: boolean = false;
  @State bilibiliLoggedIn: boolean = false;
  private timer: number = -1;
  private autoOpenId: string = '';
  private autoOpenHandled: boolean = false;

  aboutToAppear(): void {
    this.readLaunchParams();
    this.bootstrap();
    this.refreshBilibiliLogin();
    this.timer = setInterval(() => this.refresh(), 500);
  }

  onPageShow(): void {
    this.refreshBilibiliLogin();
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
      await ContinuityService.shared.bootstrap(ctx);
      await ContinuityService.shared.updateLocalNetworkInfo();
      if (this.autoOpenId.length > 0 && !this.autoOpenHandled) {
        this.autoOpenHandled = true;
        this.message = '正在打开通知内容';
        this.refresh();
        const opened: boolean =
          await ContinuityService.shared.openById(this.autoOpenId, true);
        this.message = opened ? '已打开接续内容' : ContinuityService.shared.actionMessage;
      }
      this.refresh();
    } catch (error) {
      this.message = '读取接续配置失败：' + (error as Error).message;
    }
    await this.checkNotification();
  }

  private async checkNotification(): Promise<void> {
    this.notificationEnabled = await ContinuityNotifier.shared.isEnabled();
  }

  private async refreshBilibiliLogin(): Promise<void> {
    this.bilibiliLoggedIn = await BilibiliProgressService.shared.hasLogin();
  }

  private async allowNotification(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await ContinuityNotifier.shared.requestPermission(ctx, true);
      await this.checkNotification();
      this.message = this.notificationEnabled
        ? '系统通知已允许'
        : '系统通知仍未允许，请到系统设置中打开“蓝牙保活”的通知';
    } catch (error) {
      this.message = '开启通知失败：' + (error as Error).message;
    }
  }

  private readLaunchParams(): void {
    const params: ContinuityPageParams =
      router.getParams() as ContinuityPageParams;
    if (params === null || params === undefined) return;
    const autoOpen: boolean = params.autoOpen === true ||
      params.autoOpen === 1 || params.autoOpen === '1';
    if (!autoOpen || params.id === undefined) return;
    this.autoOpenId = params.id.trim();
  }

  private refresh(): void {
    this.connected = BleLinkService.shared.isConnected();
    this.active = ModuleManager.shared.continuityEnabled() &&
      ContinuityService.shared.isRunning();
    this.busy = ModuleManager.shared.busy;
    const service = ContinuityService.shared;
    this.status = service.status;
    this.source = service.source;
    this.record = service.record;
    this.decision = service.decision;
    this.actionState = service.actionState;
    this.actionMessage = service.actionMessage;
    this.resumeLabel = service.resumeLabel;
    this.error = service.lastError;
    this.directReachable = service.directReachable;
    this.directError = service.lastDirectError;
    this.p2pConnected = service.p2pConnected;
    this.p2pStatus = service.p2pStatus;
    this.p2pTarget = service.p2pTarget;
    this.p2pPeerIP = service.p2pPeerIP;
    this.p2pLocalIP = service.p2pLocalIP;
    this.p2pVpnWarning = service.p2pVpnWarning;
    this.p2pSubnetMismatch = service.p2pSubnetMismatch;
    this.p2pHint = service.p2pHint;
  }

  private async toggle(): Promise<void> {
    if (this.busy) return;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.active) {
        await ModuleManager.shared.setContinuityEnabled(false, ctx);
        this.message = '跨设备接续已停止';
      } else {
        const ok = await ModuleManager.shared.setContinuityEnabled(true, ctx);
        this.message = ok ? '跨设备接续已开启' : ModuleManager.shared.lastError;
      }
      this.refresh();
    } catch (error) {
      this.message = '操作失败：' + (error as Error).message;
    }
  }

  private async rediscover(): Promise<void> {
    this.message = '正在重新发现 iPhone…';
    const ok: boolean = await ContinuityService.shared.refreshP2P();
    this.message = ok
      ? 'Wi-Fi P2P 已连接'
      : (ContinuityService.shared.p2pHint.length > 0
        ? ContinuityService.shared.p2pHint
        : '仍未连上 iPhone，请确认同一 Wi-Fi、关闭 VPN 后重试');
    this.refresh();
  }

  private async primary(): Promise<void> {
    const ok = await ContinuityService.shared.requestPrimaryAction();
    this.message = ok ? '动作已执行' : ContinuityService.shared.actionMessage;
    this.refresh();
  }

  private async confirm(): Promise<void> {
    const ok = await ContinuityService.shared.confirmAction();
    this.message = ok ? '动作已执行' : ContinuityService.shared.actionMessage;
    this.refresh();
  }

  private cancel(): void {
    ContinuityService.shared.cancelConfirmation();
    this.refresh();
  }

  private async copy(): Promise<void> {
    const ok = await ContinuityService.shared.copyCurrentValue();
    this.message = ok ? '已复制' : ContinuityService.shared.actionMessage;
    this.refresh();
  }

  private async sms(): Promise<void> {
    if (ContinuityService.shared.requestSmsConfirmation()) {
      this.message = '请确认短信动作';
    } else {
      this.message = '当前内容不能发短信';
    }
    this.refresh();
  }

  private async saveFile(): Promise<void> {
    const ok = await ContinuityService.shared.saveCurrentFile();
    this.message = ok ? '文件已保存' : ContinuityService.shared.actionMessage;
    this.refresh();
  }

  private async shareFile(): Promise<void> {
    const ok = await ContinuityService.shared.shareCurrentFile();
    this.message = ok ? '已打开分享' : ContinuityService.shared.actionMessage;
    this.refresh();
  }

  private async refreshNow(): Promise<void> {
    await ContinuityService.shared.retryNow();
    this.message = '已刷新';
    this.refresh();
  }

  private sourceLabel(): string {
    if (this.source === ContinuitySource.DIRECT) return 'iPhone 局域网推送';
    if (this.source === ContinuitySource.RELAY) return '跨网络中继';
    return '未收到';
  }

  private headline(): string {
    if (this.record !== null) {
      if (this.record.title.length > 0) return this.record.title;
      if (this.record.sharedItem !== null && this.record.sharedItem.title.length > 0) {
        return this.record.sharedItem.title;
      }
    }
    if (this.decision !== null && this.decision.label.length > 0) return this.decision.label;
    return this.active ? '等待 iPhone 分享内容' : '尚未开启跨设备接续';
  }

  private description(): string {
    if (this.record !== null) {
      if (this.record.sharedItem !== null && this.record.sharedItem.value.length > 0) {
        return this.record.sharedItem.value;
      }
      if (this.record.canonicalUrl.length > 0) return this.record.canonicalUrl;
    }
    return this.status;
  }

  private primaryLabel(): string {
    if (this.actionState === ContentActionState.SUCCESS) return '已完成';
    if (this.actionState === ContentActionState.FALLBACK) return '已回退';
    if (this.actionState === ContentActionState.EXPIRED) return '已过期';
    if (this.decision !== null && this.decision.label.length > 0) return this.decision.label;
    return '继续';
  }

  private isFile(): boolean {
    return this.record !== null && this.record.sharedItem !== null &&
      this.record.sharedItem.kind === SharedItemKind.FILE;
  }

  build() {
    Column() {
      PageHeader({
        title: '跨设备接续',
        subtitle: 'iPhone 分享，华为接着打开或复制'
      })
      Scroll() {
        Column({ space: 14 }) {
          FeatureIntro({
            title: '跨设备接续',
            status: this.active ? '运行中' : (this.connected ? '未开启' : '等待蓝牙'),
            tone: this.active ? 'green' : (this.connected ? 'gray' : 'amber'),
            connected: this.connected,
            steps: [
              'iPhone 打开“星河桥”并允许蓝牙；同一 Wi-Fi 下会自动交换 IP。',
              '华为 BLELive 等到蓝牙已连接、Wi-Fi P2P 变绿。',
              '开启后华为监听 18081；iPhone 分享时直接推送并等待 ACK。'
            ],
            note: '接续记录 10 分钟过期；敏感动作会先确认，不会自动拨号、发短信或填写验证码。',
            onConnect: () => {
              router.pushUrl({ url: 'pages/DevicePage' });
            }
          })

          Column({ space: 7 }) {
            Row() {
              Text(this.p2pConnected ? 'Wi-Fi P2P 已连接' : 'Wi-Fi P2P 未连接')
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.p2pConnected ? FEATURE_GREEN : FEATURE_RED)
                .layoutWeight(1)
              StatusChip({
                text: this.p2pConnected ? '已连接' : '未连接',
                tone: this.p2pConnected ? 'green' : 'red'
              })
            }
            .width('100%')
            Text(`华为 Wi-Fi：${this.p2pLocalIP.length > 0 ? this.p2pLocalIP : '获取中…'}`)
              .fontSize(12)
              .fontColor(FEATURE_SECONDARY)
              .width('100%')
            Text(`华为接收地址：${this.p2pTarget.length > 0 ? this.p2pTarget : '正在选择 wlan 地址'}`)
              .fontSize(12)
              .fontColor(FEATURE_SECONDARY)
              .width('100%')
            Text(`iPhone 地址：${this.p2pPeerIP.length > 0 ? this.p2pPeerIP : '等待 BLE 下发'}`)
              .fontSize(12)
              .fontColor(FEATURE_SECONDARY)
              .width('100%')
            if (!this.p2pConnected && this.p2pHint.length > 0) {
              Text(this.p2pHint)
                .fontSize(12)
                .fontColor(this.p2pVpnWarning || this.p2pSubnetMismatch
                  ? FEATURE_RED : FEATURE_AMBER)
                .lineHeight(18)
                .width('100%')
            }
            Button('重新发现 iPhone')
              .width('100%')
              .height(38)
              .fontSize(13)
              .fontColor(this.p2pConnected ? FEATURE_GREEN : FEATURE_BLUE)
              .backgroundColor(this.p2pConnected ? '#EAF7EF' : '#E9F2FF')
              .borderRadius(19)
              .onClick(() => {
                this.rediscover();
              })
          }
          .width('100%')
          .padding(14)
          .backgroundColor(this.p2pConnected ? '#EAF7EF' : '#FFF1EC')
          .borderRadius(16)
          .border({
            width: 1,
            color: this.p2pConnected ? '#BFE8CE' : '#FFD7CC'
          })

          Column({ space: 10 }) {
            Row() {
              Text('接续状态')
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
            InfoRow({
              label: '华为接收端口',
              value: this.directReachable
                ? '18081 · 已收到 iPhone 推送/探测'
                : '18081 · 已监听，等待 iPhone 推送/探测',
              tone: this.directReachable ? 'green' : 'amber'
            })
            InfoRow({
              label: '后台接收链路',
              value: 'BLE 心跳 + iPhone 直接推送 18081',
              tone: this.active ? 'green' : 'amber'
            })
            InfoRow({
              label: '系统通知',
              value: this.notificationEnabled ? '已允许' : '未允许',
              tone: this.notificationEnabled ? 'green' : 'red'
            })
            if (!this.notificationEnabled) {
              Button('允许通知')
                .width('100%')
                .height(40)
                .fontSize(13)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(20)
                .onClick(() => {
                  this.allowNotification();
                })
            }
            InfoRow({ label: '来源', value: this.sourceLabel() })
            InfoRow({ label: '状态', value: this.status, tone: this.active ? 'blue' : 'amber' })
            Text('华为是接续接收端：BLE 会把华为 wlan 地址和 18081/18082 推给 iPhone；二维码仅作兜底。')
              .fontSize(10.5)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(16)
              .width('100%')
            Button(this.active ? '停止跨设备接续' : '开启跨设备接续')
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

          Column({ space: 10 }) {
            Text(this.headline())
              .fontSize(19)
              .fontWeight(FontWeight.Bold)
              .fontColor(FEATURE_INK)
              .width('100%')
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.actionState === ContentActionState.CONFIRM) {
              Text(this.actionMessage)
                .fontSize(13)
                .fontColor('#B76300')
                .width('100%')
              Row({ space: 8 }) {
                Button('取消')
                  .layoutWeight(1)
                  .height(42)
                  .fontSize(13)
                  .fontColor(FEATURE_SECONDARY)
                  .backgroundColor(FEATURE_FILL)
                  .borderRadius(21)
                  .onClick(() => this.cancel())
                Button('确认')
                  .layoutWeight(1)
                  .height(42)
                  .fontSize(13)
                  .fontColor(Color.White)
                  .backgroundColor(FEATURE_BLUE)
                  .borderRadius(21)
                  .onClick(() => {
                    this.confirm();
                  })
              }
              .width('100%')
            } else {
              Text(this.description())
                .fontSize(12)
                .fontColor(FEATURE_SECONDARY)
                .lineHeight(18)
                .width('100%')
                .maxLines(4)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Button(this.primaryLabel())
                .width('100%')
                .height(44)
                .fontSize(14)
                .fontColor(Color.White)
                .backgroundColor(this.actionState === ContentActionState.SUCCESS
                  ? FEATURE_GREEN : FEATURE_BLUE)
                .borderRadius(22)
                .enabled(this.active && this.record !== null &&
                  this.actionState !== ContentActionState.SUCCESS &&
                  this.actionState !== ContentActionState.EXPIRED)
                .onClick(() => {
                  this.primary();
                })
            }
            Row({ space: 8 }) {
              Button('复制')
                .layoutWeight(1)
                .height(38)
                .fontSize(12)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(19)
                .enabled(this.active && this.record !== null)
                .onClick(() => {
                  this.copy();
                })
              if (this.decision !== null && this.decision.contentKind === RouteContentKind.PHONE) {
                Button('短信')
                  .layoutWeight(1)
                  .height(38)
                  .fontSize(12)
                  .fontColor(FEATURE_BLUE)
                  .backgroundColor('#E9F2FF')
                  .borderRadius(19)
                  .enabled(this.active && this.record !== null)
                  .onClick(() => {
                    this.sms();
                  })
              } else if (this.isFile()) {
                Button('保存')
                  .layoutWeight(1)
                  .height(38)
                  .fontSize(12)
                  .fontColor(FEATURE_BLUE)
                  .backgroundColor('#E9F2FF')
                  .borderRadius(19)
                  .enabled(this.active && this.record !== null)
                  .onClick(() => {
                    this.saveFile();
                  })
                Button('分享')
                  .layoutWeight(1)
                  .height(38)
                  .fontSize(12)
                  .fontColor(FEATURE_BLUE)
                  .backgroundColor('#E9F2FF')
                  .borderRadius(19)
                  .enabled(this.active && this.record !== null)
                  .onClick(() => {
                    this.shareFile();
                  })
              }
              Button('刷新')
                .layoutWeight(1)
                .height(38)
                .fontSize(12)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(19)
                .enabled(this.active)
                .onClick(() => {
                  this.refreshNow();
                })
            }
            .width('100%')
            if (this.actionMessage.length > 0 && this.actionState !== ContentActionState.CONFIRM) {
              Text(this.actionMessage)
                .fontSize(11)
                .fontColor(this.actionState === ContentActionState.ERROR ? FEATURE_RED : FEATURE_SECONDARY)
                .width('100%')
            }
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          Column({ space: 8 }) {
            Row() {
              Text('B 站续播')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(FEATURE_INK)
                .layoutWeight(1)
              StatusChip({
                text: this.resumeLabel.length > 0
                  ? `已恢复 ${this.resumeLabel}`
                  : (this.bilibiliLoggedIn ? '已登录 · 按账号历史' : '未登录 · 从头播放'),
                tone: this.resumeLabel.length > 0 ? 'green' : 'blue'
              })
            }
            .width('100%')
            Text(this.resumeLabel.length > 0
              ? '打开视频会从上次位置继续。'
              : (this.bilibiliLoggedIn
                ? '已登录。若该视频不在官方历史记录中，打开会从头播放。'
                : '分享链接本身不带播放进度。登录你的 B 站账号后，才会用官方历史记录恢复上次位置；未登录只能从头播放。'))
              .fontSize(12)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(18)
              .width('100%')
            Button(this.bilibiliLoggedIn
              ? '更换 B 站账号'
              : '登录 B 站账号（续播必需）')
              .width('100%')
              .height(38)
              .fontSize(13)
              .fontColor(FEATURE_BLUE)
              .backgroundColor('#E9F2FF')
              .borderRadius(19)
              .onClick(() => {
                router.pushUrl({ url: 'pages/BilibiliLoginPage' }).catch((error: Error) => {
                  this.message = '打开 B 站登录页失败：' + error.message;
                });
              })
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
              .fontColor(this.message.startsWith('已') || this.message.startsWith('动作')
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
