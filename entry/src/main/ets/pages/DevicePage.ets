import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { scanBarcode } from '@kit.ScanKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BleLinkService } from '../BleLinkService';
import { ClipboardConfig, ClipboardSyncService } from '../ClipboardSyncService';
import { PairInfo, parsePair } from '../pairing/QrPairing';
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

const DOMAIN: number = 0x000B;
const TAG: string = 'XHBR-DEVICE';

@Entry
@Component
struct DevicePage {
  @State connected: boolean = false;
  @State bleStatus: string = '未启动';
  @State heartbeats: number = 0;
  @State host: string = '';
  @State port: string = '18081';
  @State clipboardPort: string = '18082';
  @State token: string = 'xhbr2026';
  @State relayBase: string = '';
  @State relayToken: string = '';
  @State deviceId: string = 'huawei-demo';
  @State useDirect: boolean = true;
  @State message: string = '';
  @State busy: boolean = false;
  @State pairedName: string = '';
  @State pairedCode: string = '';
  private timer: number = -1;

  aboutToAppear(): void {
    this.load();
    this.timer = setInterval(() => this.refresh(), 500);
  }

  aboutToDisappear(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private async load(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const config = await ClipboardSyncService.shared.loadConfig(ctx);
      this.host = config.directHost;
      this.port = `${config.directPort}`;
      this.clipboardPort = `${config.clipboardPort > 0 ? config.clipboardPort : 18082}`;
      this.token = config.directToken;
      this.relayBase = config.baseURL;
      this.relayToken = config.token;
      this.deviceId = config.deviceId;
      this.useDirect = config.useDirect;
      this.refresh();
    } catch (error) {
      this.message = '读取配置失败：' + (error as Error).message;
    }
  }

  private refresh(): void {
    this.connected = BleLinkService.shared.isConnected();
    this.bleStatus = BleLinkService.shared.status;
    this.heartbeats = BleLinkService.shared.heartbeatCount;
    this.pairedName = BleLinkService.shared.pairedIphoneName;
    this.pairedCode = BleLinkService.shared.pairedIphonePairCode;
  }

  private async requestBluetooth(): Promise<boolean> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const result = await abilityAccessCtrl.createAtManager()
        .requestPermissionsFromUser(ctx, ['ohos.permission.ACCESS_BLUETOOTH']);
      return result.authResults.length > 0 && result.authResults[0] === 0;
    } catch (error) {
      this.message = '蓝牙授权失败：' + (error as Error).message;
      return false;
    }
  }

  private async startBle(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      if (!await this.requestBluetooth()) {
        this.message = '蓝牙权限被拒绝，无法启动保活';
        return;
      }
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const ok = await BleLinkService.shared.start(ctx);
      this.message = ok ? '正在寻找 iPhone 星河桥' : BleLinkService.shared.status;
      this.refresh();
    } finally {
      this.busy = false;
    }
  }

  private async stopBle(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      await BleLinkService.shared.stop();
      this.message = '蓝牙保活已停止，其他功能将不可用';
      this.refresh();
    } finally {
      this.busy = false;
    }
  }

  private async clearPairing(): Promise<void> {
    await BleLinkService.shared.clearPairing();
    this.message = '已解除与 iPhone 的配对';
    this.refresh();
  }

  private async scanPair(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const result = await scanBarcode.startScanForResult(ctx);
      if (!result || !result.originalValue) return;
      const info: PairInfo = parsePair(result.originalValue);
      if (!info.ok) {
        this.message = '二维码格式不对，需要星河桥连接二维码';
        return;
      }
      if (info.feature === 'gallery') {
        // v3 图库码只写图库自己的地址；图库页从这些 key 读取。
        AppStorage.setOrCreate('xhbrGalleryIp', info.ip);
        AppStorage.setOrCreate('xhbrGalleryPort', info.port);
        AppStorage.setOrCreate('xhbrGalleryToken', info.token);
        this.message = `扫码成功：图库 ${info.ip}:${info.port}`;
        return;
      }
      if (info.feature === 'files') {
        // v3 文管码只写文管自己的地址；文件页从这些 key 读取。
        AppStorage.setOrCreate('xhbrFilesIpV2', info.ip);
        AppStorage.setOrCreate('xhbrFilesPortV2', info.port);
        AppStorage.setOrCreate('xhbrFilesTokenV2', info.token);
        this.message = `扫码成功：文管 ${info.ip}:${info.port}`;
        return;
      }
      this.host = info.ip;
      this.token = info.token;
      if (info.feature === 'clipboard') {
        this.clipboardPort = info.port;
        this.message = `扫码成功：剪贴板 ${info.ip}:${info.port}`;
      } else {
        // 接续 v3 与旧 v2 多合一码都写 directPort；旧码的 fs 即接续端口。
        this.port = info.port;
        this.message = `扫码成功：${info.ip}:${info.port}`;
      }
      await this.save();
    } catch (error) {
      this.message = '扫码已取消';
      hilog.warn(DOMAIN, TAG, 'scan cancelled: %{public}s', (error as Error).message);
    }
  }

  private async save(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const current = await ClipboardSyncService.shared.loadConfig(ctx);
      const port = Number(this.port.trim());
      const config: ClipboardConfig = {
        baseURL: this.relayBase.trim(),
        token: this.relayToken.trim(),
        deviceId: this.deviceId.trim() || 'huawei-demo',
        enabled: current.enabled,
        useDirect: this.useDirect,
        directHost: this.host.trim(),
        directPort: port > 0 ? port : 18081,
        clipboardPort: Number(this.clipboardPort.trim()) > 0 ? Number(this.clipboardPort.trim()) : 0,
        directToken: this.token.trim() || 'xhbr2026'
      };
      await ClipboardSyncService.shared.saveConfig(ctx, config);
      if (!this.message.startsWith('扫码成功')) {
        this.message = '局域网与中继配置已保存';
      }
    } catch (error) {
      this.message = '保存失败：' + (error as Error).message;
    }
  }

  build() {
    Column() {
      PageHeader({
        title: '设备与连接',
        subtitle: '蓝牙保活是所有功能的前置条件'
      })
      Scroll() {
        Column({ space: 14 }) {
          FeatureIntro({
            title: '先连蓝牙，再开功能',
            status: this.connected ? '已连接' : '等待连接',
            tone: this.connected ? 'green' : 'amber',
            connected: this.connected,
            steps: [
              'iPhone 打开“星河桥”，允许蓝牙和通知。',
              '华为打开 BLELive，允许蓝牙。',
              '保持两台手机靠近，等待这里显示“已连接 iPhone 星河桥”。'
            ],
        note: '蓝牙连接本身不需要扫码。扫码只用于填写对应功能的局域网 IP / 端口（接续 18081、剪贴板 18082、图库 18080、文管 18083）/ Token。',
            onConnect: () => {
              this.startBle();
            }
          })

          Column({ space: 10 }) {
            Row() {
              Text('蓝牙保活')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(FEATURE_INK)
                .layoutWeight(1)
              StatusChip({
                text: this.connected ? '已连接' : '未连接',
                tone: this.connected ? 'green' : 'gray'
              })
            }
            .width('100%')
            InfoRow({ label: '状态', value: this.bleStatus, tone: this.connected ? 'green' : 'amber' })
            InfoRow({ label: '心跳次数', value: `${this.heartbeats}` })
            InfoRow({
              label: '已配对 iPhone',
              value: this.pairedName.length > 0
                ? `${this.pairedName}${this.pairedCode.length > 0 ? ` (${this.pairedCode})` : ''}`
                : '未配对'
            })
            if (this.pairedName.length > 0) {
              Button('解除配对')
                .width('100%')
                .height(36)
                .fontSize(12)
                .fontColor(FEATURE_RED)
                .backgroundColor('#FDE8E4')
                .borderRadius(18)
                .enabled(!this.busy)
                .onClick(() => {
                  this.clearPairing();
                })
            }
            Button(this.connected ? '重新连接' : '开始连接')
              .width('100%')
              .height(40)
              .fontSize(13)
              .fontColor(FEATURE_BLUE)
              .backgroundColor('#E9F2FF')
              .borderRadius(20)
              .enabled(!this.busy)
              .onClick(() => {
                this.startBle();
              })
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          Column({ space: 10 }) {
            Text('高级：手动配置')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(FEATURE_INK)
              .width('100%')
            Text('普通使用请到接续、剪贴板、图库、文管各自页面点“扫码连接”。这里是调试/手动填写入口。接续 18081、剪贴板 18082、图库 18080、文管 18083。')
              .fontSize(12)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(18)
              .width('100%')
            Button('兼容旧码扫码（高级）')
              .width('100%')
              .height(44)
              .fontSize(14)
              .fontColor(FEATURE_BLUE)
              .backgroundColor('#E9F2FF')
              .borderRadius(22)
              .onClick(() => {
                this.scanPair();
              })
            TextInput({ text: this.host, placeholder: 'iPhone IP，例如 192.168.43.24' })
              .height(44)
              .fontSize(13)
              .backgroundColor('#EEF3F8')
              .borderRadius(12)
              .onChange((value: string) => {
                this.host = value;
              })
            Text('接续端口')
              .fontSize(11)
              .fontColor(FEATURE_SECONDARY)
              .width('100%')
            TextInput({ text: this.port, placeholder: '18081' })
              .height(44)
              .fontSize(13)
              .type(InputType.Number)
              .backgroundColor('#EEF3F8')
              .borderRadius(12)
              .onChange((value: string) => {
                this.port = value;
              })
            Text('剪贴板端口')
              .fontSize(11)
              .fontColor(FEATURE_SECONDARY)
              .width('100%')
            TextInput({ text: this.clipboardPort, placeholder: '18082' })
              .height(44)
              .fontSize(13)
              .type(InputType.Number)
              .backgroundColor('#EEF3F8')
              .borderRadius(12)
              .onChange((value: string) => {
                this.clipboardPort = value;
              })
            TextInput({ text: this.token, placeholder: '直连 Token' })
              .height(44)
              .fontSize(13)
              .type(InputType.Password)
              .backgroundColor('#EEF3F8')
              .borderRadius(12)
              .onChange((value: string) => {
                this.token = value;
              })
            Row() {
              Column({ space: 2 }) {
                Text('优先使用局域网直连')
                  .fontSize(13)
                  .fontColor(FEATURE_INK)
                  .width('100%')
                Text('关闭后剪贴板改走 relay')
                  .fontSize(10.5)
                  .fontColor(FEATURE_SECONDARY)
                  .width('100%')
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              Toggle({ type: ToggleType.Switch, isOn: this.useDirect })
                .onChange((value: boolean) => {
                  this.useDirect = value;
                })
            }
            .width('100%')
            .padding({ top: 2, bottom: 2 })
            Button('保存直连配置')
              .width('100%')
              .height(40)
              .fontSize(13)
              .fontColor(FEATURE_BLUE)
              .backgroundColor('#E9F2FF')
              .borderRadius(20)
              .onClick(() => {
                this.save();
              })
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          Column({ space: 10 }) {
            Text('跨网络中继（可选）')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(FEATURE_INK)
              .width('100%')
            Text('不同 Wi-Fi 时，接续和 Siri 指令通过 relay 转发。')
              .fontSize(12)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(18)
              .width('100%')
            TextInput({ text: this.relayBase, placeholder: 'Relay 地址，例如 http://127.0.0.1:8787' })
              .height(44)
              .fontSize(13)
              .backgroundColor('#EEF3F8')
              .borderRadius(12)
              .onChange((value: string) => {
                this.relayBase = value;
              })
            TextInput({ text: this.relayToken, placeholder: 'Relay Bearer Token' })
              .height(44)
              .fontSize(13)
              .type(InputType.Password)
              .backgroundColor('#EEF3F8')
              .borderRadius(12)
              .onChange((value: string) => {
                this.relayToken = value;
              })
            TextInput({ text: this.deviceId, placeholder: '本机 Device ID，例如 huawei-demo' })
              .height(44)
              .fontSize(13)
              .backgroundColor('#EEF3F8')
              .borderRadius(12)
              .onChange((value: string) => {
                this.deviceId = value;
              })
            Button('保存中继配置')
              .width('100%')
              .height(40)
              .fontSize(13)
              .fontColor(FEATURE_BLUE)
              .backgroundColor('#E9F2FF')
              .borderRadius(20)
              .onClick(() => {
                this.save();
              })
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          Column({ space: 8 }) {
            Text('高级')
              .fontSize(13)
              .fontColor(FEATURE_SECONDARY)
              .width('100%')
            Button('停止蓝牙保活')
              .width('100%')
              .height(38)
              .fontSize(12)
              .fontColor(FEATURE_RED)
              .backgroundColor('#FDE8E4')
              .borderRadius(19)
              .enabled(!this.busy)
              .onClick(() => {
                this.stopBle();
              })
            Text('停止后所有功能都不可用；通常只在调试或换设备时使用。')
              .fontSize(10.5)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(16)
              .width('100%')
          }
          .width('100%')
          .padding(14)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          if (this.message.length > 0) {
            Text(this.message)
              .fontSize(12)
              .fontColor(this.message.startsWith('扫码成功') || this.message.startsWith('局域网')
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
