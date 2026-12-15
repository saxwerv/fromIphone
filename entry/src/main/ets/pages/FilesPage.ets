import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { scanBarcode } from '@kit.ScanKit';
import { BleLinkService } from '../BleLinkService';
import { FeatureId, ModuleManager } from '../ModuleManager';
import { BridgeChangeFeed, FileChangeNotice } from '../fs/BridgeChangeFeed';
import { HuaweiFileServer } from '../fs/HuaweiFileServer';
import {
  FEATURE_FILES,
  PairInfo,
  parseFeaturePair
} from '../pairing/QrPairing';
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
struct FilesPage {
  @State connected: boolean = false;
  @State active: boolean = false;
  @State busy: boolean = false;
  @State message: string = '';
  @State fileChangeBadge: number = 0;
  @State fileChangeText: string = '';
  @StorageLink('xhbrHwServerRunning') hwServerRunning: boolean = false;
  @StorageLink('xhbrHwServerError') hwServerError: string = '';
  @StorageLink('xhbrHwServerAddress') hwServerAddress: string = '';
  @StorageLink('xhbrHwServerBaseUrl') hwServerBaseUrl: string = '';
  @StorageLink('xhbrHwServerHealthOk') hwServerHealthOk: boolean = false;
  @StorageLink('xhbrHwServerHealth') hwServerHealth: string = '';
  @StorageLink('xhbrHwServerCandidates') hwServerCandidates: string = '';
  @StorageLink('xhbrFilesConnectedV2') filesConnected: boolean = false;
  @StorageLink('xhbrFilesRootCountV2') filesRootCount: number = 0;
  @StorageLink('xhbrFilesAuthorizedRootCountV2') filesAuthorizedRootCount: number = 0;
  @StorageLink('xhbrFilesRootNameV2') filesRootName: string = '';
  @StorageLink('xhbrFilesCurrentPathV2') filesCurrentPath: string = '';
  @StorageLink('xhbrFilesEntryCountV2') filesEntryCount: number = 0;
  @StorageLink('xhbrFilesTotalV2') filesTotal: number = 0;
  private bleStateListener: ((connected: boolean, status: string) => void) | null = null;
  private fileChangeListener: ((notice: FileChangeNotice) => void) | null = null;
  private hwStatusTask: Promise<void> | null = null;

  aboutToAppear(): void {
    this.refresh();
    this.attachListeners();
    this.syncFileChangeState();
    this.refreshHwServerStatus();
  }

  onPageShow(): void {
    this.attachListeners();
    this.refresh();
    this.syncFileChangeState();
    this.refreshHwServerStatus();
  }

  aboutToDisappear(): void {
    if (this.bleStateListener !== null) {
      BleLinkService.shared.removeStateListener(this.bleStateListener);
      this.bleStateListener = null;
    }
    if (this.fileChangeListener !== null) {
      BridgeChangeFeed.shared().removeFileListener(this.fileChangeListener);
      this.fileChangeListener = null;
    }
  }

  private attachListeners(): void {
    if (this.bleStateListener === null) {
      this.bleStateListener = (connected: boolean, _status: string): void => {
        setTimeout(() => {
          this.connected = connected;
          this.active = ModuleManager.shared.active === FeatureId.FILES;
          this.busy = ModuleManager.shared.busy;
        }, 0);
      };
      BleLinkService.shared.addStateListener(this.bleStateListener);
    }
    if (this.fileChangeListener === null) {
      this.fileChangeListener = (notice: FileChangeNotice): void => {
        setTimeout(() => {
          this.fileChangeBadge = BridgeChangeFeed.shared().fileBadge;
          this.fileChangeText = '文件已变化：' + notice.op + ' · ' + notice.path;
        }, 0);
      };
      BridgeChangeFeed.shared().addFileListener(this.fileChangeListener);
    }
  }

  private syncFileChangeState(): void {
    this.fileChangeBadge = BridgeChangeFeed.shared().fileBadge;
    const last = BridgeChangeFeed.shared().lastFile;
    if (last !== null) {
      this.fileChangeText = '文件已变化：' + last.op + ' · ' + last.path;
    }
  }

  private refresh(): void {
    this.connected = BleLinkService.shared.isConnected();
    this.active = ModuleManager.shared.active === FeatureId.FILES;
    this.busy = ModuleManager.shared.busy;
  }

  private async refreshHwServerStatus(): Promise<void> {
    if (this.hwStatusTask !== null) {
      await this.hwStatusTask;
      return;
    }
    const task: Promise<void> = this.refreshHwServerStatusNow();
    this.hwStatusTask = task;
    try {
      await task;
    } finally {
      this.hwStatusTask = null;
    }
  }

  private async refreshHwServerStatusNow(): Promise<void> {
    try {
      const endpoint = BleLinkService.shared.lastEndpoint;
      const peerIP: string = endpoint !== null ? endpoint.ip : '';
      const status = await HuaweiFileServer.shared().refreshNetworkStatus(peerIP);
      this.hwServerRunning = status.running;
      this.hwServerAddress = status.address;
      this.hwServerBaseUrl = status.baseUrl;
      this.hwServerHealthOk = status.healthOk;
      this.hwServerHealth = status.healthText;
      this.hwServerCandidates = status.candidates;
    } catch (error) {
      AppStorage.setOrCreate('xhbrHwServerError', (error as Error).message);
    }
  }

  private async toggle(): Promise<void> {
    if (this.busy) return;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      if (this.active) {
        await ModuleManager.shared.deactivate(ctx);
        this.message = '分布式文管已停止';
      } else {
        const ok = await ModuleManager.shared.activate(FeatureId.FILES, ctx);
        this.message = ok ? '分布式文管已开启' : ModuleManager.shared.lastError;
      }
      this.refresh();
    } catch (error) {
      this.message = '操作失败：' + (error as Error).message;
    }
  }

  private async scanFiles(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const result = await scanBarcode.startScanForResult(ctx);
      if (!result || !result.originalValue) return;
      const info: PairInfo =
        parseFeaturePair(result.originalValue, FEATURE_FILES);
      if (!info.ok) {
        this.message = '这张码不是文管码。请扫 iPhone 上“文管二维码”（18083）。';
        return;
      }
      AppStorage.setOrCreate('xhbrFilesIpV2', info.ip);
      AppStorage.setOrCreate('xhbrFilesPortV2', info.port);
      AppStorage.setOrCreate('xhbrFilesTokenV2', info.token);
      this.message = `已连接文管 · ${info.ip}:${info.port}`;
    } catch (error) {
      this.message = '扫码已取消';
    }
  }

  private open(route: string): void {
    router.pushUrl({ url: route }).catch((error: Error) => {
      this.message = '打开页面失败：' + error.message;
    });
  }

  private filesScopeLabel(): string {
    if (!this.filesConnected || this.filesRootCount <= 0) {
      return this.connected ? '蓝牙已就绪，打开后自动读取' : '打开后自动读取';
    }
    let label: string = this.filesAuthorizedRootCount + ' 个授权目录';
    if (this.filesRootCount > this.filesAuthorizedRootCount) label += ' + 星河共享';
    return label;
  }

  private filesLocationLabel(): string {
    if (!this.filesConnected || this.filesRootCount <= 0) return '尚未打开';
    const root: string = this.filesRootName.length > 0 ? this.filesRootName : '当前目录';
    const path: string = this.filesCurrentPath.length > 0 ? '/' + this.filesCurrentPath : '/';
    const count: string = this.filesTotal > this.filesEntryCount
      ? this.filesEntryCount + ' / ' + this.filesTotal
      : String(this.filesEntryCount);
    return root + path + ' · ' + count + ' 项';
  }

  private hwServerStatusText(): string {
    if (!this.hwServerRunning) {
      return this.hwServerError.length > 0
        ? '18085 · ' + this.hwServerError
        : '18085 · 未启动';
    }
    const address: string = this.hwServerAddress.length > 0
      ? this.hwServerAddress
      : this.hwServerBaseUrl;
    const health: string = this.hwServerHealthOk ? '健康' : '不可达';
    return address.length > 0
      ? '18085 · ' + address + ' · ' + health
      : '18085 · 地址待确认 · ' + health;
  }

  private hwServerStatusTone(): string {
    if (this.hwServerError.length > 0 ||
      (this.hwServerRunning && !this.hwServerHealthOk)) {
      return 'red';
    }
    return this.hwServerRunning ? 'green' : 'gray';
  }

  private hwServerDetailText(): string {
    if (this.hwServerError.length > 0) return this.hwServerError;
    if (this.hwServerRunning && !this.hwServerHealthOk) {
      return this.hwServerHealth.length > 0
        ? this.hwServerHealth
        : '18085 已监听，但当前地址不可达';
    }
    return '';
  }

  private lastChangeLabel(): string {
    const last = BridgeChangeFeed.shared().lastFile;
    if (last === null) return '打开目录时从 18083 实时读取';
    const seconds: number = Math.max(0, Math.floor((Date.now() - last.receivedAt) / 1000));
    if (seconds < 60) return seconds + ' 秒前';
    return Math.floor(seconds / 60) + ' 分钟前';
  }

  build() {
    Column() {
      PageHeader({
        title: '分布式文管',
        subtitle: '浏览 iPhone 授权文件夹，或把华为文件发给 iPhone'
      })
      Scroll() {
        Column({ space: 14 }) {
          FeatureIntro({
            title: '分布式文管',
            status: this.active ? '运行中' : (this.connected ? '蓝牙已连接' : '等待蓝牙'),
            tone: this.active || this.connected ? 'green' : 'amber',
            connected: this.connected,
            steps: [
              'iPhone 打开“星河桥” → 分布式文管 → 添加共享文件夹。授权的是文件夹，不是单个文件。',
              '华为 BLELive 等到蓝牙已连接；同一 Wi-Fi/热点下会自动发现 iPhone 地址。',
              '点“打开 iPhone 文件”，只会看到 iPhone 授权的文件夹和“星河共享”收件箱。'
            ],
            note: 'iOS 不允许读取整个“文件”App；没有授权文件夹时，华为只能看到“星河共享”收件箱。',
            onConnect: () => {
              router.pushUrl({ url: 'pages/DevicePage' });
            }
          })

          if (this.fileChangeBadge > 0) {
            Column({ space: 8 }) {
              Row({ space: 8 }) {
                Text('文管有变更 · ' + this.fileChangeBadge)
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(FEATURE_INK)
                  .layoutWeight(1)
                Button('按需刷新')
                  .height(32)
                  .fontSize(12)
                  .fontColor(Color.White)
                  .backgroundColor(FEATURE_BLUE)
                  .borderRadius(16)
                  .enabled(this.active || this.connected)
                  .onClick(() => this.open('pages/FileManagerPage'))
              }
              .width('100%')
              Text(this.fileChangeText + '。事件只刷新角标/占位，文件内容在打开目录或点文件时才从 18083 拉取。')
                .fontSize(11)
                .fontColor(FEATURE_SECONDARY)
                .lineHeight(17)
                .width('100%')
            }
            .width('100%')
            .padding(14)
            .backgroundColor('#EAF7EF')
            .borderRadius(16)
            .border({ width: 1, color: '#CDEBD8' })
          }

          Column({ space: 7 }) {
            Row({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.eye'))
                .fontSize(17)
                .fontColor([FEATURE_BLUE])
              Text('华为能看到什么')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(FEATURE_INK)
            }
            .width('100%')
            Text('• 你在 iPhone 星河桥用系统文件夹选择器授权的根目录')
              .fontSize(12)
              .fontColor(FEATURE_INK)
              .width('100%')
            Text('• 星河共享 / 收件箱（始终可见）')
              .fontSize(12)
              .fontColor(FEATURE_INK)
              .width('100%')
            Text('• 当前文管范围：' + this.filesScopeLabel())
              .fontSize(12)
              .fontColor(FEATURE_INK)
              .width('100%')
            Text('• 当前目录：' + this.filesLocationLabel())
              .fontSize(12)
              .fontColor(FEATURE_INK)
              .width('100%')
            Text('• 目录内容：' + this.lastChangeLabel())
              .fontSize(12)
              .fontColor(FEATURE_SECONDARY)
              .width('100%')
            Text('iOS 沙箱不会向文管开放整个“文件”App；未授权的目录不会上传、列举，也不会出现在华为端。')
              .fontSize(11)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(17)
              .width('100%')
            Text('授权入口在 iPhone：分布式文管 → 添加授权文件夹（系统文件夹选择器）。')
              .fontSize(11)
              .fontColor(FEATURE_BLUE)
              .lineHeight(17)
              .width('100%')
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          Column({ space: 10 }) {
            Row() {
              Text('文管状态')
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
            if (!this.connected && !this.active) {
              Button('扫码连接文管')
                .width('100%')
                .height(42)
                .fontSize(14)
                .fontColor(FEATURE_BLUE)
                .backgroundColor('#E9F2FF')
                .borderRadius(21)
                .onClick(() => {
                  this.scanFiles();
                })
              Text('只接受 iPhone 上的“文管二维码”（端口 18083）。')
                .fontSize(10.5)
                .fontColor(FEATURE_SECONDARY)
                .lineHeight(16)
                .width('100%')
            }
            InfoRow({ label: '蓝牙', value: this.connected ? '已连接' : '等待连接', tone: this.connected ? 'green' : 'amber' })
            InfoRow({ label: 'iPhone 文件服务', value: '18083 · 浏览授权文件夹' })
            InfoRow({ label: 'iPhone 共享范围', value: '授权文件夹 + 星河共享收件箱' })
            InfoRow({
              label: '华为文件服务',
              value: this.hwServerStatusText(),
              tone: this.hwServerStatusTone()
            })
            if (this.hwServerDetailText().length > 0) {
              Text(this.hwServerDetailText())
                .fontSize(10.5)
                .fontColor(FEATURE_RED)
                .lineHeight(16)
                .width('100%')
            }
            if (this.hwServerCandidates.length > 0 &&
              this.hwServerRunning && !this.hwServerHealthOk) {
              Text('WLAN 候选：' + this.hwServerCandidates)
                .fontSize(10.5)
                .fontColor(FEATURE_SECONDARY)
                .lineHeight(16)
                .width('100%')
            }
            Button(this.active ? '停止分布式文管' : '开启分布式文管')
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
            Text('iPhone 文件')
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor(FEATURE_INK)
              .width('100%')
            Text('查看 iPhone 授权给华为的文件夹；可下载、上传、改名、删除（只读文件夹除外）。')
              .fontSize(12)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(18)
              .width('100%')
            Button('打开 iPhone 文件')
              .width('100%')
              .height(46)
              .fontSize(14)
              .fontColor(Color.White)
              .backgroundColor(FEATURE_BLUE)
              .borderRadius(23)
              .enabled(this.active || this.connected)
              .onClick(() => this.open('pages/FileManagerPage'))
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          Column({ space: 10 }) {
            Text('反向共享 · 华为文件给 iPhone 看')
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor(FEATURE_INK)
              .width('100%')
            Text('启动华为 18085，把华为“共享目录”镜像到 iPhone 的“星河共享/华为手机”。这个方向和上面相反，按需使用。')
              .fontSize(12)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(18)
              .width('100%')
            Button('打开华为文件')
              .width('100%')
              .height(46)
              .fontSize(14)
              .fontColor(FEATURE_BLUE)
              .backgroundColor('#E9F2FF')
              .borderRadius(23)
              .enabled(this.active)
              .onClick(() => this.open('pages/HuaweiFilesPage'))
          }
          .width('100%')
          .padding(16)
          .backgroundColor(FEATURE_CARD)
          .borderRadius(16)
          .border({ width: 1, color: FEATURE_LINE })

          Column({ space: 8 }) {
            Text('看不到文件？')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(FEATURE_INK)
              .width('100%')
            Text('在 iPhone 星河桥 → 分布式文管 → 添加共享文件夹。授权一个文件夹后，该文件夹内的文件都会出现在这里；不需要逐个文件选择。')
              .fontSize(12)
              .fontColor(FEATURE_SECONDARY)
              .lineHeight(18)
              .width('100%')
          }
          .width('100%')
          .padding(16)
          .backgroundColor('#FFF8E8')
          .borderRadius(16)
          .border({ width: 1, color: '#F3DFC0' })

          if (this.message.length > 0) {
            Text(this.message)
              .fontSize(12)
              .fontColor(this.message.startsWith('已') || this.message.startsWith('分布式')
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
