import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { common, abilityAccessCtrl, Permissions, PermissionRequestResult } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { BleLinkService } from '../BleLinkService';
import { HuaweiFileServer, HsRoot } from '../fs/HuaweiFileServer';
import { HuaweiMirror, MirrorResult } from '../fs/HuaweiMirror';
import { Tint } from '../theme/Tint';
import { Ui } from '../theme/Ui';

const DOMAIN: number = 0x0003;
const TAG: string = 'XHBR-FILES';

class PageEntry {
  name: string = '';
  path: string = '';
  isDir: boolean = false;
  size: number = 0;
  mtime: number = 0;
  kind: string = 'file';
}

PersistentStorage.persistProp('xhbrHwFilesIp', '192.168.43.24');

@Entry
@Component
struct HuaweiFilesPage {
  @StorageLink('xhbrHwServerRunning') running: boolean = false;
  @StorageLink('xhbrHwServerError') serverError: string = '';
  @StorageLink('xhbrHwServerAddress') localAddress: string = '';
  @StorageLink('xhbrHwServerBaseUrl') baseUrl: string = '';
  @StorageLink('xhbrHwServerHealthOk') healthOk: boolean = false;
  @StorageLink('xhbrHwServerHealth') healthText: string = '';
  @StorageLink('xhbrHwServerCandidates') candidatesText: string = '';
  @State busy: boolean = false;
  @State operationText: string = '';
  @State browserMessage: string = '';

  @State roots: HsRoot[] = [];
  @State rootId: string = 'shared';
  @State currentPath: string = '';
  @State entries: PageEntry[] = [];
  @State entryCount: number = 0;

  @State pushIp: string = '192.168.43.24';
  @State pushToken: string = 'xhbr2026';
  @State pushForce: boolean = false;
  @State pushing: boolean = false;
  @State pushProgress: number = 0;
  @State pushTotal: string = '';
  @State pushSummary: string = '';

  private mirror: HuaweiMirror = new HuaweiMirror();
  private statusTask: Promise<void> | null = null;

  aboutToAppear(): void {
    const server = HuaweiFileServer.shared();
    this.refreshServerStatus();
    const savedIp = AppStorage.get<string>('xhbrFilesIpV2');
    if (savedIp !== undefined && savedIp.length > 0) {
      this.pushIp = savedIp;
    }
    const savedToken = AppStorage.get<string>('xhbrFilesTokenV2');
    if (savedToken !== undefined && savedToken.length > 0) {
      this.pushToken = savedToken;
    }
    this.roots = server.rootList();
    this.refreshList();
    this.ensurePermissions(true);
  }

  aboutToDisappear(): void {
    this.mirror.cancel();
  }

  onPageShow(): void {
    this.refreshServerStatus();
    const savedIp = AppStorage.get<string>('xhbrFilesIpV2');
    if (savedIp !== undefined && savedIp.length > 0) {
      this.pushIp = savedIp;
    }
    const savedToken = AppStorage.get<string>('xhbrFilesTokenV2');
    if (savedToken !== undefined && savedToken.length > 0) {
      this.pushToken = savedToken;
    }
  }

  private toast(text: string): void {
    this.getUIContext().getPromptAction().showToast({ message: text, duration: 2000 });
  }

  private async refreshServerStatus(): Promise<void> {
    if (this.statusTask !== null) {
      await this.statusTask;
      return;
    }
    const task: Promise<void> = this.refreshServerStatusNow();
    this.statusTask = task;
    try {
      await task;
    } finally {
      this.statusTask = null;
    }
  }

  private async refreshServerStatusNow(): Promise<void> {
    try {
      const endpoint = BleLinkService.shared.lastEndpoint;
      const peerIP: string = endpoint !== null ? endpoint.ip : '';
      const status = await HuaweiFileServer.shared().refreshNetworkStatus(peerIP);
      this.running = status.running;
      this.localAddress = status.address;
      this.baseUrl = status.baseUrl;
      this.healthOk = status.healthOk;
      this.healthText = status.healthText;
      this.candidatesText = status.candidates;
      hilog.info(DOMAIN, TAG,
        '[XHBR] hw page status running=%{public}s address=%{public}s health=%{public}s peer=%{public}s',
        String(status.running), status.address, String(status.healthOk), peerIP);
    } catch (e) {
      const message: string = (e as Error).message;
      AppStorage.setOrCreate('xhbrHwServerError', message);
      this.healthOk = false;
      this.healthText = '状态检查失败：' + message;
      this.baseUrl = '';
      this.localAddress = '';
      hilog.error(DOMAIN, TAG, '[XHBR] hw page status failed: %{public}s', message);
    }
  }

  private serviceStatusText(): string {
    if (this.busy && this.operationText.length > 0) {
      return this.operationText;
    }
    if (this.serverError.length > 0) {
      return (this.running ? '已监听但操作失败：' : '未启动：') + this.serverError;
    }
    if (!this.running) {
      return '未启动';
    }
    if (!this.healthOk) {
      return this.healthText.length > 0
        ? this.healthText
        : '已监听，正在检查地址…';
    }
    return this.healthText.length > 0
      ? '运行中 · ' + this.healthText
      : '运行中';
  }

  private serviceStatusError(): boolean {
    if (this.busy) return false;
    return this.serverError.length > 0 || (this.running && !this.healthOk);
  }

  private async ensurePermissions(silent: boolean): Promise<void> {
    const perms: Permissions[] = [
      'ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY',
      'ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY'
    ];
    try {
      const mgr = abilityAccessCtrl.createAtManager();
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const res: PermissionRequestResult = await mgr.requestPermissionsFromUser(ctx, perms);
      const granted: boolean = res.authResults.length > 0
        && res.authResults.every((v: number) => v === 0);
      if (!granted && !silent) {
        this.toast('未授权下载/文档目录，只共享「华为共享」');
      }
      hilog.info(DOMAIN, TAG, '[XHBR] hw dir perms granted=%{public}s', String(granted));
    } catch (e) {
      hilog.info(DOMAIN, TAG, '[XHBR] hw dir perms failed: %{public}s', (e as Error).message);
    }
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    HuaweiFileServer.shared().prepareRoots(ctx);
    this.roots = HuaweiFileServer.shared().rootList();
    if (this.findRoot(this.rootId) === null && this.roots.length > 0) {
      this.rootId = this.roots[0].id;
    }
    this.refreshList();
  }

  private findRoot(id: string): HsRoot | null {
    for (let i = 0; i < this.roots.length; i++) {
      if (this.roots[i].id === id) return this.roots[i];
    }
    return null;
  }

  private currentRoot(): HsRoot | null {
    return this.findRoot(this.rootId);
  }

  private fullPath(): string {
    const root = this.currentRoot();
    if (root === null) return '';
    return this.currentPath.length === 0 ? root.path : root.path + '/' + this.currentPath;
  }

  private refreshList(): void {
    this.entries = [];
    this.entryCount = 0;
    this.browserMessage = '';
    const dir = this.fullPath();
    if (dir.length === 0) return;
    let names: string[] = [];
    try {
      names = fs.listFileSync(dir);
    } catch (e) {
      this.browserMessage = '读取目录失败：' + (e as Error).message;
      hilog.warn(DOMAIN, TAG, '[XHBR] hw list failed path=%{public}s error=%{public}s',
        dir, (e as Error).message);
      return;
    }
    const list: PageEntry[] = [];
    const currentPath: string = this.currentPath;
    for (let i = 0; i < names.length; i++) {
      const name: string = names[i];
      if (name.startsWith('.') || name.endsWith('.xhbr-part')) continue;
      const full = dir + '/' + name;
      let stat: fs.Stat;
      try {
        stat = fs.statSync(full);
      } catch {
        continue;
      }
      const entry = new PageEntry();
      entry.name = name;
      entry.path = currentPath.length === 0 ? name : currentPath + '/' + name;
      entry.isDir = stat.isDirectory();
      entry.size = entry.isDir ? 0 : stat.size;
      entry.mtime = Math.floor(stat.mtime * 1000);
      entry.kind = this.kindOf(name, entry.isDir);
      list.push(entry);
    }
    list.sort((a: PageEntry, b: PageEntry): number => {
      if (a.isDir !== b.isDir) return a.isDir ? -1 : 1;
      return a.name.localeCompare(b.name);
    });
    this.entries = list;
    this.entryCount = list.length;
  }

  private kindOf(name: string, isDir: boolean): string {
    if (isDir) return 'dir';
    const dot = name.lastIndexOf('.');
    const ext = dot <= 0 ? '' : name.substring(dot + 1).toLowerCase();
    if (' jpg jpeg png gif heic heif webp bmp '.indexOf(' ' + ext + ' ') >= 0) return 'image';
    if (' mp4 mov m4v avi mkv webm 3gp '.indexOf(' ' + ext + ' ') >= 0) return 'video';
    if (' mp3 m4a wav aac flac ogg amr '.indexOf(' ' + ext + ' ') >= 0) return 'audio';
    if (ext === 'pdf') return 'pdf';
    if (' txt md csv json log xml html htm '.indexOf(' ' + ext + ' ') >= 0) return 'text';
    if (' zip rar 7z tar gz '.indexOf(' ' + ext + ' ') >= 0) return 'archive';
    return 'file';
  }

  private iconOf(entry: PageEntry): Resource {
    if (entry.isDir) return $r('sys.symbol.folder');
    switch (entry.kind) {
      case 'image': return $r('sys.symbol.picture');
      case 'video': return $r('sys.symbol.film');
      case 'audio': return $r('sys.symbol.music_note_circle');
      case 'pdf': return $r('sys.symbol.doc_text');
      case 'text': return $r('sys.symbol.doc_plaintext');
      case 'archive': return $r('sys.symbol.archivebox');
      default: return $r('sys.symbol.doc');
    }
  }

  private formatSize(size: number): string {
    if (size < 1024) return size + ' B';
    if (size < 1024 * 1024) return (size / 1024).toFixed(1) + ' KB';
    if (size < 1024 * 1024 * 1024) return (size / (1024 * 1024)).toFixed(1) + ' MB';
    return (size / (1024 * 1024 * 1024)).toFixed(2) + ' GB';
  }

  private formatTime(ms: number): string {
    if (ms <= 0) return '';
    const d = new Date(ms);
    const month: number = d.getMonth() + 1;
    const day: number = d.getDate();
    const hour: string = d.getHours() < 10 ? '0' + d.getHours() : String(d.getHours());
    const minute: string = d.getMinutes() < 10 ? '0' + d.getMinutes() : String(d.getMinutes());
    return month + '/' + day + ' ' + hour + ':' + minute;
  }

  private subtitleOf(entry: PageEntry): string {
    if (entry.isDir) return '文件夹';
    const when: string = this.formatTime(entry.mtime);
    return when.length > 0 ? this.formatSize(entry.size) + ' · ' + when : this.formatSize(entry.size);
  }

  private switchRoot(id: string): void {
    if (id === this.rootId) return;
    this.rootId = id;
    this.currentPath = '';
    this.refreshList();
  }

  private enter(entry: PageEntry): void {
    if (!entry.isDir) {
      this.toast(entry.name + ' · ' + this.formatSize(entry.size));
      return;
    }
    this.currentPath = entry.path;
    this.refreshList();
  }

  private goUp(): void {
    if (this.currentPath.length === 0) return;
    const idx = this.currentPath.lastIndexOf('/');
    this.currentPath = idx < 0 ? '' : this.currentPath.substring(0, idx);
    this.refreshList();
  }

  private async toggleService(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    const server = HuaweiFileServer.shared();
    const wasRunning: boolean = server.isRunning();
    this.operationText = wasRunning ? '正在停止…' : '正在启动…';
    try {
      if (wasRunning) {
        await server.stop();
      } else {
        const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
        await this.ensurePermissions(false);
        await server.start(ctx);
      }
      this.operationText = '正在检查服务…';
      await this.refreshServerStatus();
      this.toast(wasRunning ? '华为文件服务已停止' : '华为文件服务已启动');
    } catch (e) {
      const message: string = (e as Error).message;
      AppStorage.setOrCreate('xhbrHwServerRunning', server.isRunning());
      AppStorage.setOrCreate('xhbrHwServerError', message);
      hilog.error(DOMAIN, TAG, '[XHBR] hw toggle failed running=%{public}s error=%{public}s',
        String(wasRunning), message);
      this.toast((wasRunning ? '停止失败：' : '启动失败：') + message);
    } finally {
      this.busy = false;
      this.operationText = '';
    }
  }

  private async importFiles(): Promise<void> {
    const root = this.currentRoot();
    if (root === null) return;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const documentPicker = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 20;
      const uris: string[] = await documentPicker.select(options);
      if (uris.length === 0) return;
      let copied: number = 0;
      for (let i = 0; i < uris.length; i++) {
        const uri: string = uris[i];
        const name: string = this.fileNameOfUri(uri);
        const target: string = this.fullPath() + '/' + name;
        try {
          const src = await fs.open(uri, fs.OpenMode.READ_ONLY);
          const dst = await fs.open(target, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
          try {
            await fs.copyFile(src.fd, dst.fd);
          } finally {
            await fs.close(src);
            await fs.close(dst);
          }
          copied++;
        } catch (e) {
          hilog.warn(DOMAIN, TAG, '[XHBR] hw import failed %{public}s: %{public}s',
            name, (e as Error).message);
        }
      }
      this.refreshList();
      this.toast(copied > 0 ? '已导入 ' + copied + ' 个文件' : '导入失败');
    } catch (e) {
      this.toast('选择文件失败：' + (e as Error).message);
    }
  }

  private fileNameOfUri(uri: string): string {
    let value: string = uri;
    const q: number = value.indexOf('?');
    if (q >= 0) value = value.substring(0, q);
    const idx: number = value.lastIndexOf('/');
    if (idx >= 0) value = value.substring(idx + 1);
    try {
      value = decodeURIComponent(value);
    } catch {
      // 保留原值
    }
    return value.length > 0 ? value : 'file.bin';
  }

  private confirmDelete(entry: PageEntry): void {
    const primary: AlertDialogButtonBaseOptions = {
      value: '删除',
      fontColor: Tint.red,
      action: (): void => {
        this.deleteEntry(entry);
      }
    };
    const secondary: AlertDialogButtonBaseOptions = {
      value: '取消',
      action: (): void => {}
    };
    this.getUIContext().showAlertDialog({
      title: '删除',
      message: '确定删除“' + entry.name + '”？目录必须为空。',
      primaryButton: primary,
      secondaryButton: secondary
    });
  }

  private deleteEntry(entry: PageEntry): void {
    const dir = this.fullPath();
    const full = dir + '/' + entry.name;
    try {
      if (entry.isDir) {
        const children = fs.listFileSync(full);
        if (children.length > 0) {
          this.toast('目录不为空，先清空再删');
          return;
        }
        fs.rmdirSync(full);
      } else {
        fs.unlinkSync(full);
      }
      this.refreshList();
      this.toast('已删除');
    } catch (e) {
      this.toast('删除失败：' + (e as Error).message);
    }
  }

  private async startMirror(): Promise<void> {
    if (this.pushing) {
      this.mirror.cancel();
      this.toast('正在停止推送…');
      return;
    }
    const root = this.currentRoot();
    if (root === null) {
      this.toast('请先选择要推送的目录');
      return;
    }
    if (this.pushIp.trim().length === 0) {
      this.toast('请填写 iPhone 的 IP');
      return;
    }
    this.pushing = true;
    this.pushProgress = 0;
    this.pushSummary = '准备中…';
    this.pushTotal = '';
    AppStorage.setOrCreate('xhbrFilesIpV2', this.pushIp.trim());
    AppStorage.setOrCreate('xhbrFilesTokenV2', this.pushToken.trim());
    try {
      const result: MirrorResult = await this.mirror.run(
        root.path,
        this.pushIp,
        this.pushToken,
        this.pushForce,
        (done: number, total: number, name: string): void => {
          this.pushProgress = total > 0 ? Math.floor(done * 100 / total) : 0;
          this.pushTotal = this.formatSize(done) + ' / ' + this.formatSize(total);
          this.pushSummary = name;
        }
      );
      const head: string = '推送 ' + result.pushed + ' · 跳过 ' + result.skipped + ' · 失败 ' + result.failed;
      this.pushSummary = result.errors.length > 0 ? head + '\n' + result.errors[0] : head;
      this.toast(result.failed === 0 ? '已同步到 iPhone' : '部分失败，见下方说明');
      hilog.info(DOMAIN, TAG,
        '[XHBR] hw mirror pushed=%{public}d skipped=%{public}d failed=%{public}d',
        result.pushed, result.skipped, result.failed);
    } catch (e) {
      this.pushSummary = '推送失败：' + (e as Error).message;
      this.toast(this.pushSummary);
    } finally {
      this.pushing = false;
    }
  }

  private copyAddress(): void {
    if (this.baseUrl.length === 0) {
      this.toast('尚未找到可用 WLAN 地址');
      return;
    }
    const text: string = this.baseUrl;
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        this.toast('地址已复制');
      }).catch(() => {
        this.toast(text);
      });
    } catch (e) {
      this.toast(text);
    }
  }

  @Builder
  iconButton(glyph: Resource, hint: string, action: () => void) {
    Stack() {
      SymbolGlyph(glyph)
        .fontSize(21)
        .fontColor([Tint.ink])
    }
    .width(Ui.iconHit)
    .height(Ui.iconHit)
    .borderRadius(Ui.iconHit / 2)
    .backgroundColor(Tint.card)
    .border({ width: 1, color: Tint.line })
    .accessibilityText(hint)
    .onClick(action)
  }

  @Builder
  headerBar() {
    Row({ space: 12 }) {
      this.iconButton($r('sys.symbol.chevron_left'), '返回',
        () => this.getUIContext().getRouter().back())
      Column({ space: 3 }) {
        Text('华为文件 · 给 iPhone 看')
          .fontSize(Ui.displaySize)
          .fontWeight(FontWeight.Bold)
          .fontColor(Tint.ink)
        Row({ space: 6 }) {
          Circle()
            .width(7)
            .height(7)
            .fill(this.serverError.length > 0 ? Tint.red
              : (this.running
                ? (this.healthOk ? Tint.green : (this.baseUrl.length === 0 ? Tint.red : Tint.amber))
                : Tint.neutralDot))
          Text(this.serverError.length > 0
            ? (this.running ? '服务异常 · 查看详情' : '未启动 · 查看详情')
            : (this.running
              ? (this.healthOk ? '在线 · iPhone 可访问'
                : (this.baseUrl.length === 0
                  ? '未就绪 · iPhone 不可访问'
                  : '已监听 · 健康检查未通过'))
              : '未启动 · 仅本机可见'))
            .fontSize(Ui.captionSize)
            .fontColor(this.serverError.length > 0 ? Tint.redInk
              : (this.running
                ? (this.healthOk ? Tint.greenInk
                  : (this.baseUrl.length === 0 ? Tint.redInk : Tint.amberInk))
                : Tint.secondary))
        }
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      this.iconButton($r('sys.symbol.arrow_clockwise'), '刷新目录', () => {
        this.refreshServerStatus();
        this.roots = HuaweiFileServer.shared().rootList();
        this.refreshList();
      })
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 4 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  sectionCard() {
    Column({ space: 14 }) {
      Row() {
        Column({ space: 4 }) {
          Text('华为文件服务（18085）')
            .fontSize(Ui.bodySize)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tint.ink)
          Row({ space: 6 }) {
            SymbolGlyph(this.serviceStatusError() ? $r('sys.symbol.exclamationmark_circle')
              : (this.running ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.xmark_circle')))
              .fontSize(15)
              .fontColor([this.serviceStatusError() ? Tint.red
                : (this.running ? Tint.green : Tint.faint)])
            Text(this.serviceStatusText())
              .fontSize(Ui.captionSize)
              .fontColor(this.serviceStatusError() ? Tint.redInk
                : (this.running ? Tint.greenInk : Tint.secondary))
              .maxLines(3)
          }
          .alignItems(VerticalAlign.Center)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.running })
          .selectedColor(Tint.blue)
          .enabled(!this.busy)
          .onChange((on: boolean) => {
            if (on !== this.running) this.toggleService();
          })
      }
      .width('100%')

      if (this.running) {
        Column({ space: 7 }) {
          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.wifi'))
              .fontSize(17)
              .fontColor([Tint.blue])
            Text(this.baseUrl.length > 0
              ? this.baseUrl
              : (this.healthText.length > 0
                ? this.healthText
                : '未找到可用 WLAN 地址'))
              .fontSize(Ui.captionSize)
              .fontColor(this.baseUrl.length > 0 ? Tint.ink : Tint.redInk)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Button({ type: ButtonType.Capsule, stateEffect: true }) {
              Row({ space: 4 }) {
                SymbolGlyph($r('sys.symbol.rectangle_on_rectangle'))
                  .fontSize(14)
                  .fontColor([Tint.blue])
                Text('复制')
                  .fontSize(Ui.smallSize)
                  .fontColor(Tint.blue)
              }
            }
            .height(32)
            .padding({ left: 10, right: 12 })
            .backgroundColor(Tint.blueSoft)
            .enabled(this.baseUrl.length > 0)
            .onClick(() => this.copyAddress())
          }
          .width('100%')
          if (this.candidatesText.length > 0) {
            Text('网卡：' + this.candidatesText)
              .fontSize(Ui.smallSize)
              .fontColor(Tint.secondary)
              .maxLines(2)
              .width('100%')
          }
          if (!this.healthOk && this.healthText.length > 0 &&
            this.baseUrl.length > 0) {
            Text(this.healthText)
              .fontSize(Ui.smallSize)
              .fontColor(Tint.redInk)
              .lineHeight(18)
              .width('100%')
          }
        }
        .width('100%')
        .padding(12)
        .backgroundColor(Tint.fill)
        .borderRadius(Ui.fieldRadius)
      }

      Text('保持 App 在前台；切到后台后服务会被系统挂起。只提供与 iPhone 同网段的地址；VPN/CGNAT 地址会排除，且必须通过该地址的局域网健康检查。')
        .fontSize(Ui.smallSize)
        .fontColor(Tint.faint)
        .lineHeight(18)
        .width('100%')
    }
    .width('100%')
    .padding(Ui.cardPadding)
    .backgroundColor(Tint.card)
    .borderRadius(Ui.cardRadius)
    .border({ width: 1, color: Tint.line })
  }

  @Builder
  rootChips() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.roots, (root: HsRoot) => {
          Row({ space: 5 }) {
            SymbolGlyph($r('sys.symbol.folder'))
              .fontSize(14)
              .fontColor([this.rootId === root.id ? Color.White : Tint.secondary])
            Text(root.name)
              .fontSize(Ui.smallSize)
              .fontColor(this.rootId === root.id ? Color.White : Tint.ink)
            if (root.readOnly) {
              Text('只读')
                .fontSize(Ui.smallSize)
                .fontColor(this.rootId === root.id ? Tint.blueSoft : Tint.faint)
            }
          }
          .height(36)
          .padding({ left: 12, right: 12 })
          .backgroundColor(this.rootId === root.id ? Tint.blue : Tint.card)
          .borderRadius(Ui.chipRadius)
          .border({ width: 1, color: this.rootId === root.id ? Tint.blue : Tint.line })
          .onClick(() => this.switchRoot(root.id))
        }, (root: HsRoot) => root.id)
      }
      .padding({ left: 2, right: 2 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(40)
  }

  @Builder
  fileRow(entry: PageEntry) {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph(this.iconOf(entry))
          .fontSize(19)
          .fontColor([entry.isDir ? Tint.blue : Tint.secondary])
      }
      .width(38)
      .height(38)
      .borderRadius(10)
      .backgroundColor(Tint.fill)

      Column({ space: 3 }) {
        Text(entry.name)
          .fontSize(Ui.bodySize)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tint.ink)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(this.subtitleOf(entry))
          .fontSize(Ui.smallSize)
          .fontColor(Tint.secondary)
          .maxLines(1)
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (entry.isDir) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(15)
          .fontColor([Tint.faint])
      }
      Stack() {
        SymbolGlyph($r('sys.symbol.trash'))
          .fontSize(16)
          .fontColor([Tint.faint])
      }
      .width(32)
      .height(32)
      .borderRadius(16)
      .accessibilityText('删除 ' + entry.name)
      .onClick(() => this.confirmDelete(entry))
    }
    .width('100%')
    .constraintSize({ minHeight: Ui.rowHeight })
    .padding({ left: 12, right: 8, top: 8, bottom: 8 })
    .onClick(() => this.enter(entry))
  }

  @Builder
  browserCard() {
    Column() {
      Row({ space: 8 }) {
        Column({ space: 3 }) {
          Text(this.currentPath.length === 0 ? '根目录' : '/' + this.currentPath)
            .fontSize(Ui.bodySize)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tint.ink)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          Text(this.entryCount + ' 项')
            .fontSize(Ui.smallSize)
            .fontColor(Tint.secondary)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.currentPath.length > 0) {
          Button({ type: ButtonType.Capsule, stateEffect: true }) {
            Row({ space: 4 }) {
              SymbolGlyph($r('sys.symbol.arrow_up'))
                .fontSize(13)
                .fontColor([Tint.blue])
              Text('上级')
                .fontSize(Ui.smallSize)
                .fontColor(Tint.blue)
            }
          }
          .height(32)
          .padding({ left: 10, right: 12 })
          .backgroundColor(Tint.blueSoft)
          .onClick(() => this.goUp())
        }
        Button({ type: ButtonType.Capsule, stateEffect: true }) {
          Row({ space: 4 }) {
            SymbolGlyph($r('sys.symbol.plus'))
              .fontSize(13)
              .fontColor([Tint.blue])
            Text('导入')
              .fontSize(Ui.smallSize)
              .fontColor(Tint.blue)
          }
        }
        .height(32)
        .padding({ left: 10, right: 12 })
        .backgroundColor(Tint.blueSoft)
        .onClick(() => this.importFiles())
      }
      .width('100%')
      .padding({ left: Ui.cardPadding, right: Ui.cardPadding, top: 14, bottom: 10 })

      Divider().color(Tint.line)

      if (this.browserMessage.length > 0) {
        Row({ space: 7 }) {
          SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
            .fontSize(14)
            .fontColor([Tint.red])
          Text(this.browserMessage)
            .fontSize(Ui.smallSize)
            .fontColor(Tint.redInk)
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: Ui.cardPadding, right: Ui.cardPadding, top: 10, bottom: 10 })
      }

      if (this.entries.length === 0) {
        Column({ space: 8 }) {
          Stack() {
            SymbolGlyph($r('sys.symbol.folder'))
              .fontSize(30)
              .fontColor([Tint.faint])
          }
          .width(64)
          .height(64)
          .borderRadius(20)
          .backgroundColor(Tint.fill)
          Text('华为共享目录还是空的')
            .fontSize(Ui.bodySize)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tint.ink)
          Text('把要分享给 iPhone 的文件导入到「华为共享」；这是华为 → iPhone 的反向共享。')
            .fontSize(Ui.captionSize)
            .fontColor(Tint.secondary)
            .textAlign(TextAlign.Center)
            .lineHeight(19)
          Button('导入文件')
            .height(Ui.controlHeight)
            .fontSize(Ui.bodySize)
            .fontColor(Color.White)
            .backgroundColor(Tint.blue)
            .borderRadius(Ui.buttonRadius)
            .padding({ left: 22, right: 22 })
            .margin({ top: 4 })
            .onClick(() => this.importFiles())
        }
        .width('100%')
        .padding({ left: 28, right: 28, top: 30, bottom: 32 })
        .alignItems(HorizontalAlign.Center)
      } else {
        Column() {
          ForEach(this.entries, (entry: PageEntry) => {
            Column() {
              this.fileRow(entry)
              Divider()
                .color(Tint.line)
                .margin({ left: 62, right: 12 })
            }
          }, (entry: PageEntry) => entry.path)
        }
        .width('100%')
      }
    }
    .width('100%')
    .backgroundColor(Tint.card)
    .borderRadius(Ui.cardRadius)
    .border({ width: 1, color: Tint.line })
    .clip(true)
  }

  @Builder
  mirrorCard() {
    Column({ space: 12 }) {
      Column({ space: 4 }) {
        Text('镜像到 iPhone 的“星河共享/华为手机”')
          .fontSize(Ui.bodySize)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tint.ink)
        Text('把当前目录整棵同步到 iPhone 星河桥的「华为手机」目录，推完后在 iPhone「文件」App 里直接可见。')
          .fontSize(Ui.smallSize)
          .fontColor(Tint.secondary)
          .lineHeight(18)
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')

      Row({ space: 10 }) {
        TextInput({ text: $$this.pushIp, placeholder: 'iPhone IP' })
          .layoutWeight(1)
          .height(Ui.controlHeight)
          .fontSize(Ui.captionSize)
          .backgroundColor(Tint.fill)
          .borderRadius(Ui.fieldRadius)
          .padding({ left: 12, right: 12 })
        TextInput({ text: $$this.pushToken, placeholder: 'token' })
          .layoutWeight(1)
          .height(Ui.controlHeight)
          .fontSize(Ui.captionSize)
          .backgroundColor(Tint.fill)
          .borderRadius(Ui.fieldRadius)
          .padding({ left: 12, right: 12 })
      }
      .width('100%')

      Row() {
        Text('全量重推')
          .fontSize(Ui.captionSize)
          .fontColor(Tint.ink)
          .layoutWeight(1)
        Text('忽略大小相同的文件')
          .fontSize(Ui.smallSize)
          .fontColor(Tint.faint)
          .margin({ right: 8 })
        Toggle({ type: ToggleType.Switch, isOn: this.pushForce })
          .selectedColor(Tint.blue)
          .onChange((on: boolean) => {
            this.pushForce = on;
          })
      }
      .width('100%')
      .constraintSize({ minHeight: Ui.rowHeight })
      .alignItems(VerticalAlign.Center)

      if (this.pushing || this.pushProgress > 0) {
        Column({ space: 6 }) {
          Progress({ value: this.pushProgress, total: 100, type: ProgressType.Linear })
            .width('100%')
            .height(6)
            .color(Tint.blue)
            .backgroundColor(Tint.fill)
          Row() {
            Text(this.pushTotal.length > 0 ? this.pushTotal : '准备中…')
              .fontSize(Ui.smallSize)
              .fontColor(Tint.secondary)
              .layoutWeight(1)
            Text(this.pushProgress + '%')
              .fontSize(Ui.smallSize)
              .fontColor(Tint.blueText)
          }
          .width('100%')
        }
        .width('100%')
      }

      if (this.pushSummary.length > 0) {
        Text(this.pushSummary)
          .fontSize(Ui.smallSize)
          .fontColor(Tint.secondary)
          .lineHeight(18)
          .width('100%')
      }

      Button(this.pushing ? '停止推送' : '推送当前目录')
        .width('100%')
        .height(Ui.rowHeight)
        .fontSize(Ui.bodySize)
        .fontWeight(FontWeight.Medium)
        .backgroundColor(this.pushing ? Tint.red : Tint.blue)
        .fontColor(Color.White)
        .borderRadius(Ui.buttonRadius)
        .onClick(() => this.startMirror())
    }
    .width('100%')
    .padding(Ui.cardPadding)
    .backgroundColor(Tint.card)
    .borderRadius(Ui.cardRadius)
    .border({ width: 1, color: Tint.line })
  }

  build() {
    Column() {
      this.headerBar()
      Scroll() {
        Column({ space: Ui.sectionGap }) {
          Row({ space: 10 }) {
            SymbolGlyph($r('sys.symbol.info_circle'))
              .fontSize(20)
              .fontColor([Tint.blue])
            Column({ space: 3 }) {
              Text('这个页面是反向共享')
                .fontSize(Ui.bodySize)
                .fontWeight(FontWeight.Medium)
                .fontColor(Tint.ink)
                .width('100%')
              Text('把华为本机文件共享给 iPhone 看，不是浏览 iPhone 文件。要浏览 iPhone，请回上一页点“打开 iPhone 文件”。')
                .fontSize(Ui.smallSize)
                .fontColor(Tint.secondary)
                .lineHeight(18)
                .width('100%')
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .padding(Ui.cardPadding)
          .backgroundColor(Tint.blueSoft)
          .borderRadius(Ui.cardRadius)
          this.sectionCard()
          this.rootChips()
          this.browserCard()
          this.mirrorCard()
        }
        .width('100%')
        .padding({ left: Ui.pagePadding, right: Ui.pagePadding, top: 8, bottom: 32 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Tint.page)
  }
}
