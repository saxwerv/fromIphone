import { http } from '@kit.NetworkKit';
import { buffer } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { scanBarcode } from '@kit.ScanKit';
import { BleLinkService, IphoneEndpointConfig } from '../BleLinkService';
import { ContinuityService } from '../ContinuityService';
import { FEATURE_FILES, PairInfo, parseFeaturePair } from '../pairing/QrPairing';
import { BridgeChangeFeed, FileChangeNotice } from '../fs/BridgeChangeFeed';
import { Tint } from '../theme/Tint';
import { Ui } from '../theme/Ui';

const DOMAIN: number = 0x0003;
const TAG: string = 'XHBR-FILES';
const PAGE_SIZE: number = 200;
const CHUNK_SIZE: number = 1024 * 1024;

interface RootItem {
  id: string;
  name: string;
  readOnly: boolean;
  builtin: boolean;
  fileCount?: number;
}

interface FsEntry {
  name: string;
  path: string;
  isDir: boolean;
  size: number;
  mtime: number;
  kind: string;
  ext: string;
  thumb: boolean;
  downloading?: boolean;
  cloud?: boolean;
  downloadStatus?: string;
  downloadPercent?: number;
}

interface FsCapabilities {
  read: boolean;
  write: boolean;
  range: boolean;
  thumb: boolean;
  upload: boolean;
  maxChunk: number;
}

interface PingResp {
  ok: boolean;
  app: string;
  version: number;
  roots: RootItem[];
  capabilities: FsCapabilities;
  changeToken?: string;
  etag?: string;
  changed?: boolean;
  code: string;
  error: string;
}

interface ListResp {
  ok: boolean;
  root: string;
  path: string;
  total: number;
  nextOffset: number;
  entries?: FsEntry[];
  changeToken?: string;
  etag?: string;
  changed?: boolean;
  code: string;
  error: string;
}

interface EntryResp {
  ok: boolean;
  entry: FsEntry;
  code: string;
  error: string;
}

interface SimpleResp {
  ok: boolean;
  code: string;
  error: string;
}

class FileSession {
  ip: string = '192.168.43.24';
  port: string = '18083';
  token: string = 'xhbr2026';
  connected: boolean = false;
  roots: RootItem[] = [];
  rootId: string = '';
  path: string = '';
  entries: FsEntry[] = [];
  total: number = 0;
  nextOffset: number = 0;
  statusText: string = '未连接';
  viewMode: string = 'list';
}

PersistentStorage.persistProp('xhbrFilesIpV2', '192.168.43.24');
PersistentStorage.persistProp('xhbrFilesPortV2', '18083');
PersistentStorage.persistProp('xhbrFilesTokenV2', 'xhbr2026');

const fileSession: FileSession = new FileSession();

@Entry
@Component
struct FileManagerPage {
  @State ip: string = '192.168.43.24';
  @State port: string = '18083';
  @State token: string = 'xhbr2026';

  @State statusText: string = '未连接';
  @State statusError: boolean = false;
  @State connected: boolean = false;
  @State loading: boolean = false;
  @State initializing: boolean = true;
  @State busy: boolean = false;

  @State roots: RootItem[] = [];
  @State rootId: string = '';
  @State currentPath: string = '';
  @State entries: FsEntry[] = [];
  @State total: number = 0;
  @State nextOffset: number = 0;
  @State loadingMore: boolean = false;
  @State viewMode: string = 'list';
  @State sortAsc: boolean = true;
  @State thumbVersion: number = 0;

  @State showPreview: boolean = false;
  @State previewEntry: FsEntry | null = null;
  @State previewPixmap: image.PixelMap | null = null;
  @State previewLoading: boolean = false;
  @State previewVideoPath: string = '';

  @State showActions: boolean = false;
  @State actionEntry: FsEntry | null = null;

  @State showInput: boolean = false;
  @State inputTitle: string = '';
  @State inputValue: string = '';
  @State inputMode: string = 'mkdir';
  @State inputEntry: FsEntry | null = null;

  @State uploading: boolean = false;
  @State uploadName: string = '';
  @State uploadProgress: number = 0;
  @State downloading: boolean = false;
  @State downloadMessage: string = '';
  @State fileChangeBadge: number = 0;
  @State fileChangeText: string = '';
  @State lastFileSyncAt: number = 0;
  @State lastFileETag: string = '';
  @State lastFileChangeToken: string = '';

  private thumbs: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  private loadingThumbs: Set<string> = new Set<string>();
  private thumbQueue: FsEntry[] = [];
  private thumbQueued: Set<string> = new Set<string>();
  private thumbActive: number = 0;
  private videoController: VideoController = new VideoController();
  private fileChangeListener: ((notice: FileChangeNotice) => void) | null = null;
  private bleStateListener: ((connected: boolean, status: string) => void) | null = null;
  private endpointListener: ((config: IphoneEndpointConfig) => void) | null = null;
  private lastEndpointRelayKey: string = '';
  private hasAppearedOnce: boolean = false;
  private autoConnecting: boolean = false;
  private listRequestId: number = 0;
  private reloadAfterRequest: boolean = false;

  aboutToAppear(): void {
    this.ip = fileSession.ip;
    this.port = fileSession.port;
    this.token = fileSession.token;
    const savedIp = AppStorage.get<string>('xhbrFilesIpV2');
    if (savedIp !== undefined && savedIp.length > 0) this.ip = savedIp;
    const savedPort = AppStorage.get<string>('xhbrFilesPortV2');
    if (savedPort !== undefined && savedPort.length > 0) this.port = savedPort;
    const savedToken = AppStorage.get<string>('xhbrFilesTokenV2');
    if (savedToken !== undefined && savedToken.length > 0) this.token = savedToken;
    this.attachFileChangeListener();
    this.attachBleStateListener();
    this.syncFileChangeState();
    if (fileSession.connected) {
      this.connected = true;
      this.roots = fileSession.roots;
      this.rootId = this.pickInitialRoot(fileSession.roots, fileSession.rootId);
      this.currentPath = fileSession.path;
      this.entries = fileSession.entries;
      this.total = fileSession.total;
      this.nextOffset = fileSession.nextOffset;
      this.viewMode = fileSession.viewMode;
      this.setStatus(fileSession.statusText, false);
    }
    this.bootstrapFromBle();
  }

  onPageShow(): void {
    this.attachBleStateListener();
    this.attachFileChangeListener();
    this.syncFileChangeState();
    if (this.hasAppearedOnce) {
      this.bootstrapFromBle();
    }
    if (this.hasAppearedOnce && this.fileChangeBadge > 0 && this.connected) {
      this.refreshQuietly();
    }
    this.hasAppearedOnce = true;
  }

  aboutToDisappear(): void {
    this.videoController.stop();
    this.listRequestId++;
    if (this.bleStateListener !== null) {
      BleLinkService.shared.removeStateListener(this.bleStateListener);
      this.bleStateListener = null;
    }
    if (this.fileChangeListener !== null) {
      BridgeChangeFeed.shared().removeFileListener(this.fileChangeListener);
      this.fileChangeListener = null;
    }
  }

  private attachBleStateListener(): void {
    if (this.bleStateListener !== null) return;
    this.bleStateListener = (connected: boolean, _status: string): void => {
      setTimeout(() => {
        if (connected && !this.connected && !this.autoConnecting) {
          this.bootstrapFromBle();
        }
      }, 0);
    };
    BleLinkService.shared.addStateListener(this.bleStateListener);
  }

  private attachFileChangeListener(): void {
    if (this.fileChangeListener !== null) return;
    this.fileChangeListener = (notice: FileChangeNotice): void => {
      setTimeout(() => {
        this.fileChangeBadge = BridgeChangeFeed.shared().fileBadge;
        this.fileChangeText = '文件已变化：' + notice.op + ' · ' + notice.path;
      }, 0);
    };
    BridgeChangeFeed.shared().addFileListener(this.fileChangeListener);
  }

  private syncFileChangeState(): void {
    this.fileChangeBadge = BridgeChangeFeed.shared().fileBadge;
    const last = BridgeChangeFeed.shared().lastFile;
    if (last !== null) {
      this.fileChangeText = '文件已变化：' + last.op + ' · ' + last.path;
    }
  }

  private setStatus(text: string, error: boolean): void {
    this.statusText = text;
    this.statusError = error;
  }

  private toast(text: string): void {
    this.getUIContext().getPromptAction().showToast({ message: text, duration: 2000 });
  }

  private async bootstrapFromBle(): Promise<void> {
    if (this.autoConnecting) return;
    this.autoConnecting = true;
    this.initializing = true;
    try {
      let endpoint: IphoneEndpointConfig | null = BleLinkService.shared.lastEndpoint;
      if (endpoint === null) {
        this.installEndpointListener();
        endpoint = BleLinkService.shared.lastEndpoint;
      }
      if (endpoint === null && BleLinkService.shared.isConnected()) {
        endpoint = await BleLinkService.shared.refreshIphoneEndpoint();
      }
      if (endpoint !== null && this.applyEndpoint(endpoint)) {
        this.setStatus('已从蓝牙读取文管地址，正在连接…', false);
        await this.connect(true);
        return;
      }
      if (BleLinkService.shared.isConnected() &&
        this.ip.trim().length > 0 &&
        this.port.trim().length > 0 &&
        this.token.trim().length > 0) {
        await this.connect(true);
        return;
      }
      if (this.connected) {
        await this.refreshQuietly();
        return;
      }
      this.setStatus('等待蓝牙连接，或在下方扫码/手动填写文管地址。', false);
    } catch (e) {
      this.setStatus('读取蓝牙文管地址失败：' + (e as Error).message, true);
    } finally {
      this.autoConnecting = false;
      this.initializing = false;
    }
  }

  private installEndpointListener(): void {
    if (this.endpointListener !== null) return;
    this.endpointListener = (config: IphoneEndpointConfig): void => {
      setTimeout(() => {
        const relayKey: string =
          config.ip + '|' + config.filesPort + '|' + config.continuityPort + '|' + config.token;
        const previous: string = this.ip.trim() + '|' + this.port.trim() + '|' + this.token.trim();
        if (!this.applyEndpoint(config)) return;
        if (relayKey !== this.lastEndpointRelayKey) {
          this.lastEndpointRelayKey = relayKey;
          ContinuityService.shared.refreshP2P().catch((error: Error) => {
            hilog.warn(DOMAIN, TAG, 'continuity endpoint relay failed: %{public}s', error.message);
          });
        }
        const current: string = this.ip.trim() + '|' + this.port.trim() + '|' + this.token.trim();
        if (this.connected && current !== previous && !this.autoConnecting) {
          this.connect(true);
          return;
        }
        if (!this.connected && !this.autoConnecting) {
          this.bootstrapFromBle();
        }
      }, 0);
    };
    BleLinkService.shared.setEndpointListener(this.endpointListener);
  }

  private applyEndpoint(endpoint: IphoneEndpointConfig): boolean {
    const ip: string = endpoint.ip.trim();
    const token: string = endpoint.token.trim();
    if (ip.length === 0 || token.length === 0) return false;
    const filesPort: number = endpoint.filesPort;
    this.ip = ip;
    this.port = filesPort > 0 && Number.isFinite(filesPort) ? String(filesPort) : '18083';
    this.token = token;
    AppStorage.setOrCreate('xhbrFilesIpV2', this.ip);
    AppStorage.setOrCreate('xhbrFilesPortV2', this.port);
    AppStorage.setOrCreate('xhbrFilesTokenV2', this.token);
    return true;
  }

  private async scanPair(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const result = await scanBarcode.startScanForResult(ctx);
      if (!result || !result.originalValue) return;
      const info: PairInfo = parseFeaturePair(result.originalValue, FEATURE_FILES);
      if (!info.ok) {
        this.setStatus('这张码不是文管码。请扫 iPhone 上的“文管二维码”（18083）。', true);
        return;
      }
      this.ip = info.ip;
      this.port = info.port;
      this.token = info.token;
      this.setStatus('已扫码：' + info.ip + ':' + info.port, false);
      await this.connect(false);
    } catch (e) {
      this.setStatus('扫码失败：' + (e as Error).message, true);
    }
  }

  private saveSession(): void {
    AppStorage.setOrCreate('xhbrFilesIpV2', this.ip.trim());
    AppStorage.setOrCreate('xhbrFilesPortV2', this.port.trim());
    AppStorage.setOrCreate('xhbrFilesTokenV2', this.token.trim());
    fileSession.ip = this.ip;
    fileSession.port = this.port;
    fileSession.token = this.token;
    fileSession.connected = this.connected;
    fileSession.roots = this.roots;
    fileSession.rootId = this.rootId;
    fileSession.path = this.currentPath;
    fileSession.entries = this.entries;
    fileSession.total = this.total;
    fileSession.nextOffset = this.nextOffset;
    fileSession.statusText = this.statusText;
    fileSession.viewMode = this.viewMode;
    this.syncFilesSummaryStorage();
  }

  private syncFilesSummaryStorage(): void {
    let authorizedRootCount: number = 0;
    for (let i = 0; i < this.roots.length; i++) {
      if (!this.roots[i].builtin) authorizedRootCount++;
    }
    const root: RootItem | null = this.currentRoot();
    AppStorage.setOrCreate('xhbrFilesConnectedV2', this.connected);
    AppStorage.setOrCreate('xhbrFilesRootCountV2', this.roots.length);
    AppStorage.setOrCreate('xhbrFilesAuthorizedRootCountV2', authorizedRootCount);
    AppStorage.setOrCreate('xhbrFilesRootNameV2', root !== null ? root.name : '');
    AppStorage.setOrCreate('xhbrFilesCurrentPathV2', this.currentPath);
    AppStorage.setOrCreate('xhbrFilesEntryCountV2', this.entries.length);
    AppStorage.setOrCreate('xhbrFilesTotalV2', this.total);
  }

  private baseUrl(): string {
    return 'http://' + this.ip.trim() + ':' + this.port.trim();
  }

  private enc(value: string): string {
    return encodeURIComponent(value);
  }

  private fsUrl(path: string): string {
    return this.baseUrl() + path + (path.indexOf('?') >= 0 ? '&' : '?')
      + 't=' + this.enc(this.token.trim());
  }

  private listUrl(): string {
    return this.baseUrl() + '/v1/fs/list?t=' + this.enc(this.token.trim())
      + '&root=' + this.enc(this.rootId)
      + '&path=' + this.enc(this.currentPath)
      + '&offset=' + this.nextOffset
      + '&limit=' + PAGE_SIZE;
  }

  private thumbUrl(entry: FsEntry): string {
    return this.baseUrl() + '/v1/fs/thumb?t=' + this.enc(this.token.trim())
      + '&root=' + this.enc(this.rootId)
      + '&path=' + this.enc(entry.path)
      + '&size=256';
  }

  private previewUrl(entry: FsEntry): string {
    return this.baseUrl() + '/v1/fs/preview?t=' + this.enc(this.token.trim())
      + '&root=' + this.enc(this.rootId)
      + '&path=' + this.enc(entry.path)
      + '&max=2048';
  }

  private contentUrl(entry: FsEntry): string {
    return this.baseUrl() + '/v1/fs/content?t=' + this.enc(this.token.trim())
      + '&root=' + this.enc(this.rootId)
      + '&path=' + this.enc(entry.path);
  }

  private async getText(path: string, etag: string = ''): Promise<string> {
    const client = http.createHttp();
    try {
      const header: Record<string, string> = {};
      if (etag.length > 0) {
        header['If-None-Match'] = etag;
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        connectTimeout: 6000,
        readTimeout: 20000,
        expectDataType: http.HttpDataType.STRING,
        header: header
      };
      const resp = await client.request(this.fsUrl(path), options);
      if (resp.responseCode === 304) return '';
      const result: string | Object | ArrayBuffer = resp.result;
      const text: string = typeof result === 'string' ? result : JSON.stringify(result);
      if (resp.responseCode !== 200) {
        throw new Error(this.errorFrom(text, resp.responseCode));
      }
      return text;
    } finally {
      client.destroy();
    }
  }

  private async getBytes(url: string): Promise<ArrayBuffer> {
    const client = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        connectTimeout: 6000,
        readTimeout: 30000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      const resp = await client.request(url, options);
      if (resp.responseCode !== 200) {
        let text: string = 'HTTP ' + resp.responseCode;
        if (resp.result instanceof ArrayBuffer) {
          try {
            text = buffer.from(resp.result).toString('utf8');
          } catch {
            text = 'HTTP ' + resp.responseCode;
          }
        } else if (typeof resp.result === 'string') {
          text = resp.result;
        }
        throw new Error(this.errorFrom(text, resp.responseCode));
      }
      if (resp.result instanceof ArrayBuffer) return resp.result;
      throw new Error('返回内容不是二进制');
    } finally {
      client.destroy();
    }
  }

  private async postText(path: string): Promise<string> {
    const client = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        connectTimeout: 6000,
        readTimeout: 20000,
        expectDataType: http.HttpDataType.STRING
      };
      const resp = await client.request(this.fsUrl(path), options);
      const result: string | Object | ArrayBuffer = resp.result;
      const text: string = typeof result === 'string' ? result : JSON.stringify(result);
      if (resp.responseCode !== 200) {
        throw new Error(this.errorFrom(text, resp.responseCode));
      }
      return text;
    } finally {
      client.destroy();
    }
  }

  private async putBytes(url: string, data: ArrayBuffer): Promise<string> {
    const client = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.PUT,
        connectTimeout: 8000,
        readTimeout: 60000,
        header: {
          'Content-Type': 'application/octet-stream',
          'Content-Length': String(data.byteLength)
        },
        extraData: data,
        expectDataType: http.HttpDataType.STRING
      };
      const resp = await client.request(url, options);
      const result: string | Object | ArrayBuffer = resp.result;
      const text: string = typeof result === 'string' ? result : JSON.stringify(result);
      if (resp.responseCode !== 200) {
        throw new Error(this.errorFrom(text, resp.responseCode));
      }
      return text;
    } finally {
      client.destroy();
    }
  }

  private errorFrom(text: string, code: number): string {
    try {
      const obj: Record<string, string> = JSON.parse(text) as Record<string, string>;
      const msg: string = obj['error'];
      const errorCode: string = obj['code'];
      if (errorCode === 'not_downloaded') {
        return '[not_downloaded] ' + (msg !== undefined && msg.length > 0 ? msg : 'iCloud 文件还没下载到本机');
      }
      if (msg !== undefined && msg.length > 0) {
        switch (code) {
          case 401: return '未授权，请检查 token';
          case 403: return '没有权限：' + msg;
          case 404: return '文件不存在';
          case 409: return '操作冲突：' + msg;
          case 415: return '该格式不支持预览';
          case 507: return 'iPhone 空间不足';
          default: return msg;
        }
      }
    } catch {
      // 不是 JSON，继续用 HTTP 状态
    }
    return 'HTTP ' + code;
  }

  private async connect(silent: boolean = false): Promise<void> {
    if (this.loading) return;
    if (this.ip.trim().length === 0) {
      this.setStatus('请填写 iPhone 的 IP 地址', true);
      return;
    }
    if (this.port.trim().length === 0) {
      this.setStatus('请填写端口', true);
      return;
    }
    const keepVisible: boolean = silent && this.connected;
    this.loading = true;
    if (!keepVisible) {
      this.connected = false;
      fileSession.connected = false;
    }
    this.listRequestId++;
    if (!silent) this.setStatus('正在连接文件服务…', false);
    try {
      const text: string = await this.getText('/v1/fs/ping');
      const resp: PingResp = JSON.parse(text) as PingResp;
      if (!resp.ok) throw new Error(resp.error.length > 0 ? resp.error : '服务返回 ok=false');
      this.roots = resp.roots !== undefined ? resp.roots : [];
      this.rootId = this.pickInitialRoot(this.roots);
      this.currentPath = '';
      this.entries = [];
      this.total = 0;
      this.nextOffset = 0;
      this.connected = true;
      this.setStatus('已连接 · ' + this.roots.length + ' 个共享目录', false);
      this.saveSession();
      hilog.info(DOMAIN, TAG, '[XHBR] file connect ok ip=%{public}s roots=%{public}d',
        this.ip, this.roots.length);
      if (this.rootId.length > 0) await this.loadList(true);
    } catch (e) {
      this.connected = false;
      fileSession.connected = false;
      this.roots = [];
      this.rootId = '';
      this.entries = [];
      this.lastFileETag = '';
      this.lastFileChangeToken = '';
      this.setStatus('连接失败：' + (e as Error).message, true);
      this.saveSession();
      hilog.warn(DOMAIN, TAG, '[XHBR] file connect failed: %{public}s', (e as Error).message);
    } finally {
      this.loading = false;
    }
  }

  private async refreshQuietly(): Promise<void> {
    if (!this.connected) return;
    try {
      const text: string = await this.getText('/v1/fs/ping');
      const resp: PingResp = JSON.parse(text) as PingResp;
      if (!resp.ok) throw new Error('服务返回 ok=false');
      this.roots = resp.roots !== undefined ? resp.roots : [];
      let rootStillExists: boolean = false;
      for (let i = 0; i < this.roots.length; i++) {
        if (this.roots[i].id === this.rootId) {
          rootStillExists = true;
          break;
        }
      }
      if ((!rootStillExists || this.rootId.length === 0) && this.roots.length > 0) {
        this.rootId = this.pickInitialRoot(this.roots);
      }
      await this.loadList(true);
    } catch (e) {
      this.connected = false;
      fileSession.connected = false;
      this.setStatus('连接已断开，请重新连接', true);
      this.saveSession();
      hilog.warn(DOMAIN, TAG, '[XHBR] file refresh failed: %{public}s', (e as Error).message);
    }
  }

  private async loadList(reset: boolean): Promise<void> {
    if (!this.connected || this.rootId.length === 0) return;
    if (this.loadingMore) {
      if (reset) {
        this.reloadAfterRequest = true;
        this.listRequestId++;
      }
      return;
    }
    const changeRevision: number = BridgeChangeFeed.shared().fileRevision;
    if (reset) {
      this.nextOffset = 0;
      this.lastFileETag = '';
      this.lastFileChangeToken = '';
    }
    const requestId: number = ++this.listRequestId;
    const rootId: string = this.rootId;
    const path: string = this.currentPath;
    const offset: number = reset ? 0 : this.nextOffset;
    this.loadingMore = true;
    try {
      let text: string = await this.fetchListText(rootId, path, offset, !reset);
      if (requestId !== this.listRequestId) return;
      if (text.length === 0 && reset) {
        // A stale change token / ETag must never turn the first page into an
        // empty directory. Retry the exact same page without validators.
        text = await this.fetchListText(rootId, path, offset, false);
        if (requestId !== this.listRequestId) return;
      }
      if (text.length === 0) {
        if (this.entries.length === 0) {
          throw new Error('服务返回了空列表响应');
        }
        this.lastFileSyncAt = Date.now();
        BridgeChangeFeed.shared().markFilesHandled(changeRevision);
        this.fileChangeBadge = BridgeChangeFeed.shared().fileBadge;
        this.saveSession();
        return;
      }
      const resp: ListResp = JSON.parse(text) as ListResp;
      if (!resp.ok) throw new Error(resp.error.length > 0 ? resp.error : '列目录失败');
      if (requestId !== this.listRequestId) return;
      if (resp.changeToken !== undefined && resp.changeToken.length > 0) {
        this.lastFileChangeToken = resp.changeToken;
      }
      if (resp.etag !== undefined && resp.etag.length > 0) {
        this.lastFileETag = resp.etag;
      }
      const fresh: FsEntry[] = resp.entries !== undefined && resp.entries !== null
        ? resp.entries : [];
      this.entries = reset ? fresh : this.entries.concat(fresh);
      this.total = Number.isFinite(resp.total) ? resp.total : fresh.length;
      this.nextOffset = Number.isFinite(resp.nextOffset) ? resp.nextOffset : fresh.length;
      this.lastFileSyncAt = Date.now();
      BridgeChangeFeed.shared().markFilesHandled(changeRevision);
      this.fileChangeBadge = BridgeChangeFeed.shared().fileBadge;
      this.saveSession();
      this.loadThumbs();
      hilog.info(DOMAIN, TAG, '[XHBR] file list root=%{public}s path=%{public}s count=%{public}d total=%{public}d',
        rootId, path, fresh.length, this.total);
    } catch (e) {
      if (requestId === this.listRequestId) {
        this.setStatus('读取目录失败：' + (e as Error).message, true);
      }
      hilog.warn(DOMAIN, TAG, '[XHBR] file list failed: %{public}s', (e as Error).message);
    } finally {
      this.loadingMore = false;
      if (this.reloadAfterRequest) {
        this.reloadAfterRequest = false;
        setTimeout(() => this.loadList(true), 0);
      }
    }
  }

  private async fetchListText(
    rootId: string,
    path: string,
    offset: number,
    conditional: boolean
  ): Promise<string> {
    let url: string = '/v1/fs/list?root=' + this.enc(rootId)
      + '&path=' + this.enc(path)
      + '&offset=' + offset
      + '&limit=' + PAGE_SIZE;
    if (conditional && this.lastFileChangeToken.length > 0) {
      url += '&changeToken=' + this.enc(this.lastFileChangeToken);
    }
    return await this.getText(url, conditional ? this.lastFileETag : '');
  }

  private loadMore(): void {
    if (this.loadingMore || this.entries.length >= this.total) return;
    this.loadList(false);
  }

  private switchRoot(rootId: string): void {
    if (rootId === this.rootId) return;
    this.rootId = rootId;
    this.currentPath = '';
    this.entries = [];
    this.total = 0;
    this.nextOffset = 0;
    this.lastFileETag = '';
    this.lastFileChangeToken = '';
    this.listRequestId++;
    this.thumbs.clear();
    this.thumbVersion++;
    this.clearThumbQueue();
    this.saveSession();
    this.loadList(true);
  }

  private enterDir(entry: FsEntry): void {
    this.currentPath = entry.path;
    this.entries = [];
    this.total = 0;
    this.nextOffset = 0;
    this.lastFileETag = '';
    this.lastFileChangeToken = '';
    this.listRequestId++;
    this.clearThumbQueue();
    this.syncFilesSummaryStorage();
    this.loadList(true);
  }

  private goUp(): void {
    if (this.currentPath.length === 0) return;
    const idx: number = this.currentPath.lastIndexOf('/');
    this.currentPath = idx < 0 ? '' : this.currentPath.substring(0, idx);
    this.entries = [];
    this.total = 0;
    this.nextOffset = 0;
    this.lastFileETag = '';
    this.lastFileChangeToken = '';
    this.listRequestId++;
    this.clearThumbQueue();
    this.syncFilesSummaryStorage();
    this.loadList(true);
  }

  private jumpTo(path: string): void {
    this.currentPath = path;
    this.entries = [];
    this.total = 0;
    this.nextOffset = 0;
    this.lastFileETag = '';
    this.lastFileChangeToken = '';
    this.listRequestId++;
    this.clearThumbQueue();
    this.syncFilesSummaryStorage();
    this.loadList(true);
  }

  private joinPath(base: string, name: string): string {
    const clean: string = name.trim();
    if (base.length === 0) return clean;
    return base + '/' + clean;
  }

  private pickInitialRoot(roots: RootItem[], preferred: string = ''): string {
    if (roots.length === 0) return '';
    if (preferred.length > 0) {
      for (let i = 0; i < roots.length; i++) {
        if (roots[i].id === preferred && !roots[i].builtin) return preferred;
      }
    }
    for (let i = 0; i < roots.length; i++) {
      if (!roots[i].builtin && (roots[i].fileCount ?? 0) > 0) return roots[i].id;
    }
    for (let i = 0; i < roots.length; i++) {
      if (!roots[i].builtin) return roots[i].id;
    }
    for (let i = 0; i < roots.length; i++) {
      if ((roots[i].fileCount ?? 0) > 0) return roots[i].id;
    }
    if (preferred.length > 0) {
      for (let i = 0; i < roots.length; i++) {
        if (roots[i].id === preferred) return preferred;
      }
    }
    return roots[0].id;
  }

  private currentRoot(): RootItem | null {
    const roots: RootItem[] = this.roots;
    const rootId: string = this.rootId;
    for (let i = 0; i < roots.length; i++) {
      if (roots[i].id === rootId) return roots[i];
    }
    return null;
  }

  private rootKnownCount(rootId: string): number {
    for (let i = 0; i < this.roots.length; i++) {
      if (this.roots[i].id === rootId && this.roots[i].fileCount !== undefined) {
        return this.roots[i].fileCount as number;
      }
    }
    const value: number | undefined =
      BridgeChangeFeed.shared().rootFileTotals.get(rootId);
    return value !== undefined ? value : 0;
  }

  private syncTimeLabel(): string {
    if (this.lastFileSyncAt <= 0) return '尚未同步';
    const seconds: number = Math.max(
      0,
      Math.floor((Date.now() - this.lastFileSyncAt) / 1000)
    );
    if (seconds < 5) return '刚刚';
    if (seconds < 60) return seconds + ' 秒前';
    return Math.floor(seconds / 60) + ' 分钟前';
  }

  private rootDisplayCount(root: RootItem): string {
    const known: number = this.rootKnownCount(root.id);
    if (known > 0) return known + ' 个文件';
    if (root.id === this.rootId && this.total > 0) return this.total + ' 项（当前目录已载入）';
    return '按需加载';
  }

  private onlyBuiltinSelected(): boolean {
    const root: RootItem | null = this.currentRoot();
    if (root === null || !root.builtin) return false;
    for (let i = 0; i < this.roots.length; i++) {
      if (!this.roots[i].builtin) return false;
    }
    return true;
  }

  private canWrite(): boolean {
    const root: RootItem | null = this.currentRoot();
    return root !== null && !root.readOnly && !this.busy;
  }

  private visibleEntries(): FsEntry[] {
    const list: FsEntry[] = this.entries.slice();
    list.sort((a: FsEntry, b: FsEntry): number => {
      if (a.isDir !== b.isDir) return a.isDir ? -1 : 1;
      const an: string = a.name.toLowerCase();
      const bn: string = b.name.toLowerCase();
      if (an < bn) return this.sortAsc ? -1 : 1;
      if (an > bn) return this.sortAsc ? 1 : -1;
      return 0;
    });
    return list;
  }

  private thumbKey(entry: FsEntry): string {
    return this.rootId + '|' + entry.path + '|' + entry.mtime;
  }

  private thumbOf(entry: FsEntry): image.PixelMap | null {
    const key: string = this.thumbKey(entry);
    const cached: image.PixelMap | undefined = this.thumbs.get(key);
    return cached === undefined ? null : cached;
  }

  private loadThumbs(): void {
    for (let i = 0; i < this.entries.length; i++) {
      const entry: FsEntry = this.entries[i];
      if (!entry.thumb || entry.isDir) continue;
      const key: string = this.thumbKey(entry);
      if (this.thumbs.has(key) || this.loadingThumbs.has(key) ||
        this.thumbQueued.has(key)) {
        continue;
      }
      this.thumbQueued.add(key);
      this.thumbQueue.push(entry);
    }
    this.pumpThumbQueue();
  }

  private pumpThumbQueue(): void {
    while (this.thumbActive < 4 && this.thumbQueue.length > 0) {
      const entry: FsEntry = this.thumbQueue.shift() as FsEntry;
      const key: string = this.thumbKey(entry);
      this.thumbQueued.delete(key);
      if (this.thumbs.has(key) || this.loadingThumbs.has(key)) continue;
      this.thumbActive++;
      this.loadThumb(entry).finally(() => {
        this.thumbActive = Math.max(0, this.thumbActive - 1);
        this.pumpThumbQueue();
      });
    }
  }

  private clearThumbQueue(): void {
    this.thumbQueue = [];
    this.thumbQueued.clear();
  }

  private async loadThumb(entry: FsEntry): Promise<void> {
    if (!entry.thumb || entry.isDir) return;
    const key: string = this.thumbKey(entry);
    if (this.thumbs.has(key) || this.loadingThumbs.has(key)) return;
    this.loadingThumbs.add(key);
    try {
      const data: ArrayBuffer = await this.getBytes(this.thumbUrl(entry));
      const source: image.ImageSource = image.createImageSource(data);
      const pixmap: image.PixelMap = await source.createPixelMap({
        desiredSize: { width: 160, height: 160 }
      });
      this.thumbs.set(key, pixmap);
      this.thumbVersion++;
    } catch (e) {
      hilog.debug(DOMAIN, TAG, '[XHBR] thumb failed %{public}s: %{public}s',
        entry.name, (e as Error).message);
    } finally {
      this.loadingThumbs.delete(key);
    }
  }

  private iconOf(entry: FsEntry): Resource {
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
    if (size < 1024 * 1024 * 1024) return (size / 1024 / 1024).toFixed(1) + ' MB';
    return (size / 1024 / 1024 / 1024).toFixed(2) + ' GB';
  }

  private formatTime(ms: number): string {
    if (ms <= 0) return '';
    const d: Date = new Date(ms);
    const y: number = d.getFullYear();
    const m: number = d.getMonth() + 1;
    const day: number = d.getDate();
    const hh: number = d.getHours();
    const mm: number = d.getMinutes();
    return y + '-' + (m < 10 ? '0' + m : m) + '-' + (day < 10 ? '0' + day : day)
      + ' ' + (hh < 10 ? '0' + hh : hh) + ':' + (mm < 10 ? '0' + mm : mm);
  }

  private entrySubtitle(entry: FsEntry): string {
    if (entry.isDir) return this.formatTime(entry.mtime);
    const date: string = this.formatTime(entry.mtime);
    const base: string = this.formatSize(entry.size) + (date.length > 0 ? ' · ' + date : '');
    const status: string = entry.downloadStatus !== undefined ? entry.downloadStatus : '';
    const percent: number = entry.downloadPercent !== undefined ? entry.downloadPercent : 0;
    if (entry.downloading === true || status === 'notDownloaded' || status === 'downloading') {
      const tag: string = status === 'downloading' && percent > 0
        ? 'iCloud 下载中 ' + percent + '%'
        : 'iCloud 占位 · 打开时下载';
      return base + ' · ' + tag;
    }
    return base;
  }

  private async openPreview(entry: FsEntry): Promise<void> {
    if (entry.kind === 'image') {
      this.previewEntry = entry;
      this.previewPixmap = null;
      this.previewVideoPath = '';
      this.previewLoading = true;
      this.showPreview = true;
      try {
        const data: ArrayBuffer = await this.getCloudAwareBytes(this.previewUrl(entry));
        const source: image.ImageSource = image.createImageSource(data);
        this.previewPixmap = await source.createPixelMap();
      } catch (e) {
        this.toast('预览失败：' + (e as Error).message);
        this.showPreview = false;
      } finally {
        this.previewLoading = false;
      }
      return;
    }
    if (entry.kind === 'video') {
      this.previewEntry = entry;
      this.previewPixmap = null;
      this.previewLoading = true;
      this.showPreview = true;
      try {
        this.previewVideoPath = await this.downloadWithCloudRetry(entry);
      } catch (e) {
        this.toast('视频加载失败：' + (e as Error).message);
        this.showPreview = false;
      } finally {
        this.previewLoading = false;
      }
      return;
    }
    this.openActions(entry);
  }

  private closePreview(): void {
    this.videoController.stop();
    this.showPreview = false;
    this.previewEntry = null;
    this.previewPixmap = null;
    this.previewVideoPath = '';
    this.previewLoading = false;
  }

  private openActions(entry: FsEntry): void {
    this.actionEntry = entry;
    this.showActions = true;
  }

  private closeActions(): void {
    this.showActions = false;
    this.actionEntry = null;
  }

  private openInput(mode: string, entry: FsEntry | null): void {
    this.inputMode = mode;
    this.inputEntry = entry;
    this.inputTitle = mode === 'mkdir' ? '新建文件夹' : '重命名';
    this.inputValue = entry === null ? '' : entry.name;
    this.showInput = true;
    this.showActions = false;
  }

  private closeInput(): void {
    this.showInput = false;
    this.inputEntry = null;
    this.inputValue = '';
  }

  private async submitInput(): Promise<void> {
    if (!this.canWrite()) {
      this.toast('当前目录只读');
      return;
    }
    const value: string = this.inputValue.trim();
    if (value.length === 0) {
      this.toast('名称不能为空');
      return;
    }
    if (value.indexOf('/') >= 0 || value.indexOf('\\') >= 0 || value === '.' || value === '..') {
      this.toast('名称包含非法字符');
      return;
    }
    this.busy = true;
    try {
      if (this.inputMode === 'mkdir') {
        const target: string = this.joinPath(this.currentPath, value);
        await this.postText('/v1/fs/mkdir?root=' + this.enc(this.rootId) + '&path=' + this.enc(target));
        this.toast('已新建文件夹');
      } else {
        const entry: FsEntry | null = this.inputEntry;
        if (entry === null) return;
        await this.postText('/v1/fs/rename?root=' + this.enc(this.rootId)
          + '&path=' + this.enc(entry.path) + '&name=' + this.enc(value));
        this.toast('已重命名');
      }
      this.closeInput();
      await this.loadList(true);
    } catch (e) {
      this.toast('操作失败：' + (e as Error).message);
    } finally {
      this.busy = false;
    }
  }

  private confirmDelete(entry: FsEntry): void {
    if (!this.canWrite()) {
      this.toast('当前目录只读');
      return;
    }
    this.showActions = false;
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

  private async deleteEntry(entry: FsEntry): Promise<void> {
    this.busy = true;
    try {
      await this.postText('/v1/fs/delete?root=' + this.enc(this.rootId)
        + '&path=' + this.enc(entry.path));
      this.toast('已删除');
      await this.loadList(true);
    } catch (e) {
      this.toast('删除失败：' + (e as Error).message);
    } finally {
      this.busy = false;
    }
  }

  private async downloadToCache(entry: FsEntry): Promise<string> {
    const data: ArrayBuffer = await this.getBytes(this.contentUrl(entry));
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const path: string = ctx.cacheDir + '/xhbr_file_' + Date.now() + '_' + this.safeName(entry.name);
    await this.writeFile(path, data);
    return path;
  }

  /**
   * iCloud 占位文件在 iPhone 侧会先触发下载，再返回 409 not_downloaded。
   * 这里最多再等两轮，让用户不用手动重试。
   */
  private async downloadWithCloudRetry(entry: FsEntry): Promise<string> {
    let attempt: number = 0;
    while (true) {
      try {
        return await this.downloadToCache(entry);
      } catch (e) {
        const message: string = (e as Error).message;
        const cloud: boolean = message.indexOf('[not_downloaded]') >= 0;
        if (!cloud) throw new Error(message);
        if (attempt >= 2) {
          throw new Error('已在 iPhone 上从 iCloud 下载，稍后再试');
        }
        attempt++;
        this.toast('正在从 iCloud 下载，稍等…（' + attempt + '/2）');
        await this.sleep(3000);
      }
    }
  }

  private sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  private async getCloudAwareBytes(url: string): Promise<ArrayBuffer> {
    let attempt: number = 0;
    while (true) {
      try {
        return await this.getBytes(url);
      } catch (e) {
        const message: string = (e as Error).message;
        if (message.indexOf('[not_downloaded]') < 0) throw new Error(message);
        if (attempt >= 2) {
          throw new Error('已在 iPhone 上从 iCloud 下载，稍后再试');
        }
        attempt++;
        this.toast('正在从 iCloud 下载，稍等…（' + attempt + '/2）');
        await this.sleep(3000);
      }
    }
  }

  private async downloadEntry(entry: FsEntry): Promise<void> {
    if (this.downloading) return;
    this.downloading = true;
    this.downloadMessage = '正在下载 ' + entry.name + '…';
    this.toast(this.downloadMessage);
    try {
      const tempPath: string = await this.downloadWithCloudRetry(entry);
      let saved: boolean = false;
      try {
        const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
        const documentPicker = new picker.DocumentViewPicker(ctx);
        const options = new picker.DocumentSaveOptions();
        options.newFileNames = [entry.name];
        const uris: string[] = await documentPicker.save(options);
        if (uris.length > 0 && uris[0].length > 0) {
          const src = await fs.open(tempPath, fs.OpenMode.READ_ONLY);
          const dst = await fs.open(uris[0], fs.OpenMode.READ_WRITE);
          try {
            await fs.copyFile(src.fd, dst.fd);
          } finally {
            await fs.close(src);
            await fs.close(dst);
          }
          saved = true;
        }
      } catch (e) {
        hilog.warn(DOMAIN, TAG, '[XHBR] save picker failed: %{public}s', (e as Error).message);
      }
      if (saved) {
        this.toast('已保存：' + entry.name);
      } else {
        this.toast('已下载到沙箱：' + tempPath);
      }
      this.downloadMessage = saved ? '已保存' : '已下载到沙箱';
    } catch (e) {
      this.downloadMessage = '下载失败：' + (e as Error).message;
      this.toast(this.downloadMessage);
    } finally {
      this.downloading = false;
    }
  }

  private async downloadAndOpen(entry: FsEntry): Promise<void> {
    try {
      const path: string = await this.downloadToCache(entry);
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await ctx.startAbility({
        action: 'ohos.want.action.viewData',
        uri: fileUri.getUriFromPath(path),
        type: this.mimeOf(entry)
      });
    } catch (e) {
      this.toast('打开失败：' + (e as Error).message);
    }
  }

  private mimeOf(entry: FsEntry): string {
    switch (entry.kind) {
      case 'image': return 'image/*';
      case 'video': return 'video/*';
      case 'audio': return 'audio/*';
      case 'pdf': return 'application/pdf';
      case 'text': return 'text/plain';
      case 'archive': return 'application/zip';
      default: return 'application/octet-stream';
    }
  }

  private safeName(name: string): string {
    let result: string = '';
    for (let i = 0; i < name.length; i++) {
      const ch: string = name.substring(i, i + 1);
      if (ch === '/' || ch === '\\' || ch === ':' || ch === '*' || ch === '?'
        || ch === '"' || ch === '<' || ch === '>' || ch === '|') {
        result += '_';
      } else {
        result += ch;
      }
    }
    return result.length > 0 ? result : 'file.bin';
  }

  private async writeFile(path: string, data: ArrayBuffer): Promise<void> {
    const file = await fs.open(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
    try {
      await fs.write(file.fd, data);
    } finally {
      await fs.close(file);
    }
  }

  private async pickAndUpload(): Promise<void> {
    if (!this.canWrite()) {
      this.toast('当前目录只读');
      return;
    }
    if (this.uploading) return;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const documentPicker = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      const uris: string[] = await documentPicker.select(options);
      if (uris.length === 0 || uris[0].length === 0) return;
      await this.uploadUri(uris[0]);
    } catch (e) {
      this.toast('选择文件失败：' + (e as Error).message);
    }
  }

  private async uploadUri(uri: string): Promise<void> {
    const name: string = this.fileNameOfUri(uri);
    const target: string = this.joinPath(this.currentPath, name);
    const stat: fs.Stat = await fs.stat(uri);
    const total: number = stat.size;
    this.uploading = true;
    this.uploadName = name;
    this.uploadProgress = 0;
    this.busy = true;
    this.toast('开始上传 ' + name);
    let fd: fs.File | null = null;
    try {
      if (total > 0 && total <= 4 * 1024 * 1024) {
        const source: fs.File = await fs.open(uri, fs.OpenMode.READ_ONLY);
        const wholeBuffer: ArrayBuffer = new ArrayBuffer(total);
        let whole: ArrayBuffer = wholeBuffer;
        try {
          const got: number = await fs.read(source.fd, wholeBuffer, { offset: 0, length: total });
          if (got <= 0) throw new Error('读取本地文件失败');
          if (got < total) whole = wholeBuffer.slice(0, got);
        } finally {
          await fs.close(source);
        }
        const url: string = this.baseUrl() + '/v1/fs/content?t=' + this.enc(this.token.trim())
          + '&root=' + this.enc(this.rootId)
          + '&path=' + this.enc(target)
          + '&offset=0&total=' + whole.byteLength
          + '&sha256=';
        const text: string = await this.putBytes(url, whole);
        const resp: SimpleResp = JSON.parse(text) as SimpleResp;
        if (!resp.ok) throw new Error(resp.error.length > 0 ? resp.error : '上传失败');
        this.uploadProgress = 100;
        this.toast('上传完成：' + name);
        await this.loadList(true);
        return;
      }
      fd = await fs.open(uri, fs.OpenMode.READ_ONLY);
      let offset: number = 0;
      if (total === 0) {
        const url: string = this.baseUrl() + '/v1/fs/content?t=' + this.enc(this.token.trim())
          + '&root=' + this.enc(this.rootId)
          + '&path=' + this.enc(target)
          + '&offset=0&total=0&sha256=';
        await this.putBytes(url, new ArrayBuffer(0));
      }
      while (offset < total) {
        const want: number = Math.min(CHUNK_SIZE, total - offset);
        const buffer: ArrayBuffer = new ArrayBuffer(want);
        const read: number = await fs.read(fd.fd, buffer);
        if (read <= 0) {
          throw new Error('读取本地文件提前结束');
        }
        const used: number = Math.min(read, want);
        const chunk: ArrayBuffer = used === want ? buffer : buffer.slice(0, used);
        const url: string = this.baseUrl() + '/v1/fs/content?t=' + this.enc(this.token.trim())
          + '&root=' + this.enc(this.rootId)
          + '&path=' + this.enc(target)
          + '&offset=' + offset
          + '&total=' + total
          + '&sha256=';
        const text: string = await this.putBytes(url, chunk);
        const resp: SimpleResp = JSON.parse(text) as SimpleResp;
        if (!resp.ok) throw new Error(resp.error.length > 0 ? resp.error : '上传失败');
        offset += used;
        // Progress must update while a large upload is running; throttling would
        // make the legacy file page look frozen.
        // eslint-disable-next-line @performance/hp-arkui-no-state-var-access-in-loop
        this.uploadProgress = total > 0 ? Math.floor(offset * 100 / total) : 100;
      }
      this.toast('上传完成：' + name);
      hilog.info(DOMAIN, TAG, '[XHBR] upload done name=%{public}s bytes=%{public}d', name, total);
      await this.loadList(true);
    } catch (e) {
      this.toast('上传失败：' + (e as Error).message);
      hilog.warn(DOMAIN, TAG, '[XHBR] upload failed: %{public}s', (e as Error).message);
    } finally {
      if (fd !== null) await fs.close(fd);
      this.uploading = false;
      this.busy = false;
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
    return value.length > 0 ? value : 'upload.bin';
  }

  private breadcrumb(): string[] {
    const parts: string[] = [];
    if (this.currentPath.length === 0) return parts;
    const raw: string[] = this.currentPath.split('/');
    let path: string = '';
    for (let i = 0; i < raw.length; i++) {
      if (raw[i].length === 0) continue;
      path = path.length === 0 ? raw[i] : path + '/' + raw[i];
      parts.push(path);
    }
    return parts;
  }

  @Builder
  headerMenu() {
    Menu() {
      MenuItem({ content: '断开连接' })
        .onClick(() => {
          this.connected = false;
          fileSession.connected = false;
          this.listRequestId++;
          this.lastFileETag = '';
          this.lastFileChangeToken = '';
          this.setStatus('已断开', false);
          this.saveSession();
          this.toast('已断开文件服务');
        })
      MenuItem({ content: '重新连接' })
        .onClick(() => this.bootstrapFromBle())
      MenuItem({ content: '文件服务信息' })
        .onClick(() => {
          const message: string = '状态：' + (this.connected ? '已连接' : '未连接')
            + '\n地址：' + this.ip + ':' + this.port
            + '\n根目录：' + this.roots.length
            + '\n当前：' + (this.currentPath.length > 0 ? this.currentPath : '/')
            + '\n条目：' + this.entries.length + ' / ' + this.total;
          this.getUIContext().showAlertDialog({
            title: '分布式文件服务',
            message: message,
            primaryButton: { value: '好', action: (): void => {} }
          });
        })
    }
  }

  @Builder
  headerBar() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.chevron_left'))
          .fontSize(21)
          .fontColor([Tint.ink])
      }
      .width(Ui.iconHit)
      .height(Ui.iconHit)
      .borderRadius(Ui.iconHit / 2)
      .backgroundColor(Tint.card)
      .border({ width: 1, color: Tint.line })
      .accessibilityText('返回')
      .onClick(() => this.getUIContext().getRouter().back())

      Column({ space: 3 }) {
        Text('iPhone 文件')
          .fontSize(Ui.displaySize)
          .fontWeight(FontWeight.Bold)
          .fontColor(Tint.ink)
        Row({ space: 6 }) {
          Circle()
            .width(7)
            .height(7)
            .fill(this.connected ? Tint.green : Tint.neutralDot)
          Text(this.connected ? 'iPhone · ' + this.ip : '连接 iPhone 星河桥')
            .fontSize(Ui.captionSize)
            .fontColor(this.connected ? Tint.greenInk : Tint.secondary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Stack() {
        SymbolGlyph($r('sys.symbol.more'))
          .fontSize(20)
          .fontColor([Tint.ink])
      }
      .width(Ui.iconHit)
      .height(Ui.iconHit)
      .borderRadius(Ui.iconHit / 2)
      .backgroundColor(Tint.card)
      .border({ width: 1, color: Tint.line })
      .accessibilityText('更多')
      .bindMenu(this.headerMenu)
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 8, bottom: 4 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  initializingView() {
    Column({ space: 14 }) {
      LoadingProgress()
        .width(32)
        .height(32)
        .color(Tint.blue)
      Text('正在连接 iPhone 文管…')
        .fontSize(Ui.bodySize)
        .fontWeight(FontWeight.Medium)
        .fontColor(Tint.ink)
      Text(this.statusText.length > 0
        ? this.statusText
        : '正在读取蓝牙连接里的文件服务地址')
        .fontSize(Ui.captionSize)
        .fontColor(this.statusError ? Tint.redInk : Tint.secondary)
        .textAlign(TextAlign.Center)
        .lineHeight(19)
        .padding({ left: 24, right: 24 })
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  connectView() {
    Scroll() {
      Column({ space: 20 }) {
        Column({ space: 8 }) {
          Stack() {
            SymbolGlyph($r('sys.symbol.externaldrive'))
              .fontSize(30)
              .fontColor([Tint.blue])
          }
          .width(64)
          .height(64)
          .borderRadius(20)
          .backgroundColor(Tint.blueSoft)
          Text('浏览 iPhone 文件')
            .fontSize(Ui.titleSize)
            .fontWeight(FontWeight.Bold)
            .fontColor(Tint.ink)
            .margin({ top: 4 })
          Text('iPhone 星河桥 → 分布式文管 → 添加共享文件夹。默认端口 18083。')
            .fontSize(Ui.captionSize)
            .fontColor(Tint.secondary)
            .textAlign(TextAlign.Center)
            .lineHeight(19)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)

        Row({ space: 10 }) {
          SymbolGlyph($r('sys.symbol.eye'))
            .fontSize(20)
            .fontColor([Tint.blue])
          Column({ space: 3 }) {
            Text('华为能看到什么')
              .fontSize(Ui.bodySize)
              .fontWeight(FontWeight.Medium)
              .fontColor(Tint.ink)
              .width('100%')
            Text('只看到 iPhone 授权的文件夹和“星河共享”收件箱；iOS 不允许读取整个“文件”App。')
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

        Column({ space: 12 }) {
          Button('扫码连接文管')
            .width('100%')
            .height(Ui.rowHeight)
            .fontSize(Ui.bodySize)
            .fontWeight(FontWeight.Medium)
            .backgroundColor(Tint.blueSoft)
            .fontColor(Tint.blue)
            .borderRadius(Ui.buttonRadius)
            .onClick(() => this.scanPair())
          Text('只接受 iPhone 上的“文管二维码”（端口 18083）；自动发现不可用时，再在下面手动填写。')
            .fontSize(Ui.smallSize)
            .fontColor(Tint.secondary)
            .lineHeight(17)
            .width('100%')

          Column({ space: 6 }) {
            Text('iPhone 地址（通常扫码/自动发现填入）')
              .fontSize(Ui.smallSize)
              .fontColor(Tint.secondary)
              .width('100%')
            TextInput({ text: $$this.ip, placeholder: '例如 192.168.43.24' })
              .width('100%')
              .height(Ui.rowHeight)
              .fontSize(Ui.bodySize)
              .backgroundColor(Tint.fill)
              .borderRadius(Ui.fieldRadius)
              .padding({ left: 12, right: 12 })
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')

          Row({ space: 10 }) {
            Column({ space: 6 }) {
              Text('端口')
                .fontSize(Ui.smallSize)
                .fontColor(Tint.secondary)
                .width('100%')
              TextInput({ text: $$this.port, placeholder: '18083' })
                .width('100%')
                .height(Ui.rowHeight)
                .fontSize(Ui.bodySize)
                .type(InputType.Number)
                .backgroundColor(Tint.fill)
                .borderRadius(Ui.fieldRadius)
                .padding({ left: 12, right: 12 })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Column({ space: 6 }) {
              Text('Token')
                .fontSize(Ui.smallSize)
                .fontColor(Tint.secondary)
                .width('100%')
              TextInput({ text: $$this.token, placeholder: 'token' })
                .width('100%')
                .height(Ui.rowHeight)
                .fontSize(Ui.bodySize)
                .backgroundColor(Tint.fill)
                .borderRadius(Ui.fieldRadius)
                .padding({ left: 12, right: 12 })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')

          Button(this.loading ? '连接中…' : '连接并浏览')
            .width('100%')
            .height(Ui.rowHeight)
            .fontSize(Ui.bodySize)
            .fontWeight(FontWeight.Medium)
            .backgroundColor(Tint.blue)
            .fontColor(Color.White)
            .borderRadius(Ui.buttonRadius)
            .margin({ top: 2 })
            .enabled(!this.loading)
            .onClick(() => this.connect(false))

          if (this.statusText.length > 0) {
            Row({ space: 6 }) {
              SymbolGlyph(this.statusError ? $r('sys.symbol.exclamationmark_circle')
                : (this.connected ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.info_circle')))
                .fontSize(15)
                .fontColor([this.statusError ? Tint.red : (this.connected ? Tint.green : Tint.faint)])
              Text(this.statusText)
                .fontSize(Ui.captionSize)
                .fontColor(this.statusError ? Tint.redInk
                  : (this.connected ? Tint.greenInk : Tint.secondary))
                .layoutWeight(1)
            }
            .width('100%')
            .padding(12)
            .backgroundColor(Tint.fill)
            .borderRadius(Ui.fieldRadius)
            .alignItems(VerticalAlign.Center)
          }
        }
        .width('100%')
        .padding(Ui.cardPadding)
        .backgroundColor(Tint.card)
        .borderRadius(Ui.cardRadius)
        .border({ width: 1, color: Tint.line })

        Text('如果这里没有文件，先在 iPhone 星河桥 → 分布式文管 → 添加共享文件夹；授权一个文件夹后，该文件夹内的文件都会出现在这里。')
          .fontSize(Ui.smallSize)
          .fontColor(Tint.faint)
          .textAlign(TextAlign.Center)
          .lineHeight(18)
          .width('100%')
      }
      .width('100%')
      .padding({ left: Ui.pagePadding, right: Ui.pagePadding, top: 12, bottom: 32 })
    }
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .align(Alignment.Top)
  }

  @Builder
  fileChangeNotice() {
    if (this.fileChangeBadge > 0) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.arrow_clockwise'))
          .fontSize(17)
          .fontColor([Tint.blue])
        Column({ space: 3 }) {
          Text('iPhone 文件有变更 · ' + this.fileChangeBadge)
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tint.ink)
          Text((this.fileChangeText.length > 0
            ? this.fileChangeText
            : 'BLE 只标记失效，不自动拉取文件内容。') +
            '；打开目录或点文件时才请求 18083。')
            .fontSize(11)
            .fontColor(Tint.secondary)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button('按需刷新')
          .height(32)
          .fontSize(12)
          .fontColor(Color.White)
          .backgroundColor(Tint.blue)
          .borderRadius(16)
          .onClick(() => this.refreshQuietly())
      }
      .width('100%')
      .padding({ left: 12, right: 10, top: 9, bottom: 9 })
      .backgroundColor(Tint.blueSoft)
      .borderRadius(Ui.fieldRadius)
      .alignItems(VerticalAlign.Center)
    }
  }

  @Builder
  visibilityScope() {
    Column({ space: 7 }) {
      Row({ space: 8 }) {
        SymbolGlyph($r('sys.symbol.eye'))
          .fontSize(16)
          .fontColor([Tint.blue])
        Text('华为能看到什么')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tint.ink)
          .layoutWeight(1)
        Text(this.syncTimeLabel())
          .fontSize(11)
          .fontColor(Tint.secondary)
      }
      .width('100%')

      ForEach(this.roots, (root: RootItem) => {
        Row({ space: 8 }) {
          SymbolGlyph(root.builtin
            ? $r('sys.symbol.externaldrive')
            : $r('sys.symbol.folder'))
            .fontSize(14)
            .fontColor([root.builtin ? Tint.green : Tint.blue])
          Text(root.builtin ? '星河共享 / 收件箱' : root.name)
            .fontSize(12)
            .fontColor(Tint.ink)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.rootDisplayCount(root))
            .fontSize(11)
            .fontColor(Tint.secondary)
        }
        .width('100%')
      }, (root: RootItem) => 'scope-' + root.id)

      Text('iOS 沙箱限制：只能读取 iPhone 上由用户用系统文件夹选择器授权的根目录和星河共享收件箱；不会递归扫描整个沙箱，也不会把未授权文件带过来。')
        .fontSize(11)
        .fontColor(Tint.secondary)
        .lineHeight(17)
        .width('100%')
      Text('授权/移除目录请在 iPhone 星河桥 → 分布式文管操作。')
        .fontSize(11)
        .fontColor(Tint.blueText)
        .width('100%')
    }
    .width('100%')
    .padding(12)
    .backgroundColor(Tint.card)
    .borderRadius(Ui.fieldRadius)
    .border({ width: 1, color: Tint.line })
  }

  @Builder
  rootChips() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.roots, (root: RootItem) => {
          Row({ space: 5 }) {
            SymbolGlyph(root.builtin ? $r('sys.symbol.externaldrive') : $r('sys.symbol.folder'))
              .fontSize(14)
              .fontColor([this.rootId === root.id ? Color.White : Tint.secondary])
            Text(root.builtin ? root.name + ' · 收件箱' : root.name)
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
        }, (root: RootItem) => root.id)
      }
      .padding({ left: 2, right: 2 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(40)
  }

  @Builder
  breadcrumbBar() {
    Scroll() {
      Row({ space: 6 }) {
        Text(this.currentRoot() !== null ? (this.currentRoot() as RootItem).name : '根目录')
          .fontSize(Ui.captionSize)
          .fontColor(Tint.blue)
          .onClick(() => this.jumpTo(''))
        ForEach(this.breadcrumb(), (part: string) => {
          SymbolGlyph($r('sys.symbol.chevron_right'))
            .fontSize(12)
            .fontColor([Tint.faint])
          Text(part.substring(part.lastIndexOf('/') + 1))
            .fontSize(Ui.captionSize)
            .fontColor(Tint.ink)
            .onClick(() => this.jumpTo(part))
        }, (part: string) => part)
      }
      .padding({ left: 2, right: 2, top: 2, bottom: 2 })
      .alignItems(VerticalAlign.Center)
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
  }

  @Builder
  browserToolbar() {
    Row({ space: 6 }) {
      this.toolButton($r('sys.symbol.arrow_up'), '上级', () => this.goUp())
      // Refresh must re-read /v1/fs/ping first. A folder newly authorized on
      // iPhone changes the roots list; loadList() alone only refreshes the
      // currently selected directory and cannot discover the new root.
      this.toolButton($r('sys.symbol.arrow_clockwise'), '刷新', () => this.refreshQuietly())
      this.toolButton(this.viewMode === 'list' ? $r('sys.symbol.square_grid_2x2') : $r('sys.symbol.list_bullet'),
        this.viewMode === 'list' ? '网格' : '列表', () => {
          this.viewMode = this.viewMode === 'list' ? 'grid' : 'list';
          fileSession.viewMode = this.viewMode;
        })
      this.toolButton(this.sortAsc ? $r('sys.symbol.arrow_down') : $r('sys.symbol.arrow_up'), '排序', () => {
        this.sortAsc = !this.sortAsc;
      })
      Blank()
      this.toolButton($r('sys.symbol.folder_badge_plus'), '新建', () => this.openInput('mkdir', null))
      this.toolButton($r('sys.symbol.arrow_up_to_line'), '上传', () => this.pickAndUpload())
    }
    .width('100%')
    .padding({ top: 2 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  toolButton(glyph: Resource, hint: string, action: () => void) {
    Stack() {
      SymbolGlyph(glyph)
        .fontSize(18)
        .fontColor([Tint.ink])
    }
      .width(40)
      .height(40)
      .borderRadius(12)
      .backgroundColor(Tint.card)
      .border({ width: 1, color: Tint.line })
      .accessibilityText(hint)
      .onClick(action)
  }

  @Builder
  thumbBox(entry: FsEntry, size: number) {
    Stack() {
      if (this.thumbOf(entry) !== null) {
        Image(this.thumbOf(entry) as image.PixelMap)
          .width(size)
          .height(size)
          .objectFit(ImageFit.Cover)
          .borderRadius(size > 60 ? 12 : 8)
      } else {
        SymbolGlyph(this.iconOf(entry))
          .fontSize(size * 0.4)
          .fontColor([entry.isDir ? Tint.blue : Tint.secondary])
      }
    }
    .width(size)
    .height(size)
    .backgroundColor(Tint.fill)
    .borderRadius(size > 60 ? 12 : 8)
    .alignContent(Alignment.Center)
  }

  @Builder
  entryRow(entry: FsEntry) {
    Row({ space: 12 }) {
      this.thumbBox(entry, 46)
      Column() {
        Text(entry.name)
          .fontSize(Ui.bodySize)
          .fontWeight(FontWeight.Medium)
          .fontColor(Tint.ink)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(this.entrySubtitle(entry))
          .fontSize(Ui.smallSize)
          .fontColor(Tint.secondary)
          .margin({ top: 3 })
          .maxLines(1)
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      if (entry.isDir) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize(15)
          .fontColor([Tint.faint])
      }
      Stack() {
        SymbolGlyph($r('sys.symbol.more'))
          .fontSize(17)
          .fontColor([Tint.secondary])
      }
      .width(32)
      .height(32)
      .borderRadius(16)
      .accessibilityText('更多操作')
      .onClick(() => this.openActions(entry))
    }
    .width('100%')
    .constraintSize({ minHeight: Ui.rowHeight })
    .padding({ left: 12, right: 8, top: 8, bottom: 8 })
    .onClick(() => {
      if (entry.isDir) {
        this.enterDir(entry);
      } else if (entry.kind === 'image' || entry.kind === 'video') {
        this.openPreview(entry);
      } else {
        this.openActions(entry);
      }
    })
    .gesture(
      LongPressGesture({ repeat: false })
        .onAction(() => this.openActions(entry))
    )
  }

  @Builder
  entryCard(entry: FsEntry) {
    Column({ space: 8 }) {
      this.thumbBox(entry, 96)
      Text(entry.name)
        .fontSize(Ui.smallSize)
        .fontColor(Tint.ink)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      Text(entry.isDir ? '文件夹' : this.formatSize(entry.size))
        .fontSize(Ui.smallSize)
        .fontColor(Tint.faint)
        .width('100%')
    }
    .width('100%')
    .padding(10)
    .backgroundColor(Tint.card)
    .borderRadius(Ui.cardRadius)
    .border({ width: 1, color: Tint.line })
    .onClick(() => {
      if (entry.isDir) {
        this.enterDir(entry);
      } else if (entry.kind === 'image' || entry.kind === 'video') {
        this.openPreview(entry);
      } else {
        this.openActions(entry);
      }
    })
    .gesture(
      LongPressGesture({ repeat: false })
        .onAction(() => this.openActions(entry))
    )
    .gesture(LongPressGesture().onAction(() => this.openActions(entry)))
  }

  @Builder
  browserView() {
    Column() {
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.eye'))
            .fontSize(16)
            .fontColor([Tint.blue])
          Text('正在浏览 iPhone 授权的文件夹；只读文件夹不能上传、改名或删除。')
            .fontSize(Ui.smallSize)
            .fontColor(Tint.secondary)
            .lineHeight(17)
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 9, bottom: 9 })
        .backgroundColor(Tint.blueSoft)
        .borderRadius(Ui.fieldRadius)
        this.fileChangeNotice()
        this.visibilityScope()
        this.rootChips()
        this.breadcrumbBar()
        this.browserToolbar()
        if (this.uploading) {
          Column({ space: 6 }) {
            Row() {
              SymbolGlyph($r('sys.symbol.arrow_up_to_line'))
                .fontSize(14)
                .fontColor([Tint.blue])
              Text('上传 ' + this.uploadName)
                .fontSize(Ui.smallSize)
                .fontColor(Tint.ink)
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .margin({ left: 6 })
              Text(this.uploadProgress + '%')
                .fontSize(Ui.smallSize)
                .fontColor(Tint.blueText)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            Progress({ value: this.uploadProgress, total: 100, type: ProgressType.Linear })
              .width('100%')
              .height(4)
              .color(Tint.blue)
              .backgroundColor(Tint.fill)
          }
          .width('100%')
          .padding(12)
          .backgroundColor(Tint.blueSoft)
          .borderRadius(Ui.fieldRadius)
        }
      }
      .width('100%')
      .padding({ left: Ui.pagePadding, right: Ui.pagePadding, top: 8, bottom: 10 })

      if (this.loadingMore && this.entries.length === 0) {
        Column({ space: 14 }) {
          ForEach([0, 1, 2, 3], (i: number) => {
            Row({ space: 12 }) {
              Column()
                .width(46)
                .height(46)
                .borderRadius(8)
                .backgroundColor(Tint.fill)
              Column({ space: 6 }) {
                Column()
                  .width(i % 2 === 0 ? '62%' : '48%')
                  .height(12)
                  .borderRadius(6)
                  .backgroundColor(Tint.fill)
                Column()
                  .width('32%')
                  .height(10)
                  .borderRadius(5)
                  .backgroundColor(Tint.fill)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
            }
            .width('100%')
            .constraintSize({ minHeight: Ui.rowHeight })
          }, (i: number) => String(i))
        }
        .width('100%')
        .padding(Ui.cardPadding)
        .margin({ left: Ui.pagePadding, right: Ui.pagePadding })
        .backgroundColor(Tint.card)
        .borderRadius(Ui.cardRadius)
        .border({ width: 1, color: Tint.line })
        .layoutWeight(1)
      } else if (this.entries.length === 0) {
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
          Text(this.statusError ? '读取失败'
            : (this.onlyBuiltinSelected() ? 'iPhone 还没有授权共享文件夹' : '这个目录是空的'))
            .fontSize(Ui.bodySize)
            .fontWeight(FontWeight.Medium)
            .fontColor(Tint.ink)
            .margin({ top: 4 })
          Text(this.statusError ? this.statusText
            : (this.onlyBuiltinSelected()
              ? '请先在 iPhone 星河桥 → 分布式文管 → 添加共享文件夹；当前只显示星河共享收件箱。'
              : (this.canWrite() ? '从本地选文件上传，或新建文件夹。' : '当前目录只读，只能浏览和下载。')))
            .fontSize(Ui.captionSize)
            .fontColor(this.statusError ? Tint.redInk : Tint.secondary)
            .textAlign(TextAlign.Center)
            .lineHeight(19)
            .padding({ left: 24, right: 24 })
          if (this.canWrite() && !this.statusError) {
            Button('上传文件')
              .height(Ui.controlHeight)
              .fontSize(Ui.bodySize)
              .fontColor(Color.White)
              .backgroundColor(Tint.blue)
              .borderRadius(Ui.buttonRadius)
              .padding({ left: 22, right: 22 })
              .margin({ top: 6 })
              .onClick(() => this.pickAndUpload())
          }
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.viewMode === 'grid') {
        Grid() {
          ForEach(this.visibleEntries(), (entry: FsEntry) => {
            GridItem() {
              this.entryCard(entry)
            }
          }, (entry: FsEntry) => entry.path + '|' + entry.mtime)
        }
        .columnsTemplate('1fr 1fr 1fr')
        .columnsGap(10)
        .rowsGap(10)
        .padding({ left: Ui.pagePadding, right: Ui.pagePadding, top: 2, bottom: 20 })
        .layoutWeight(1)
        .onReachEnd(() => this.loadMore())
      } else {
        List({ space: 0 }) {
          ForEach(this.visibleEntries(), (entry: FsEntry) => {
            ListItem() {
              this.entryRow(entry)
            }
          }, (entry: FsEntry) => entry.path + '|' + entry.mtime)
          if (this.entries.length < this.total) {
            ListItem() {
              Row({ space: 6 }) {
                if (this.loadingMore) {
                  LoadingProgress()
                    .width(16)
                    .height(16)
                    .color(Tint.blue)
                }
                Text(this.loadingMore ? '加载中…' : '加载更多')
                  .fontSize(Ui.captionSize)
                  .fontColor(Tint.blueText)
              }
              .width('100%')
              .justifyContent(FlexAlign.Center)
              .padding(16)
              .onClick(() => this.loadMore())
            }
          }
        }
        .width('100%')
        .layoutWeight(1)
        .margin({ left: Ui.pagePadding, right: Ui.pagePadding, bottom: 20 })
        .divider({ strokeWidth: 0.5, color: Tint.line, startMargin: 70, endMargin: 12 })
        .backgroundColor(Tint.card)
        .borderRadius(Ui.cardRadius)
        .border({ width: 1, color: Tint.line })
        .clip(true)
        .onReachEnd(() => this.loadMore())
      }
    }
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  actionsSheet() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#33000000')
        .onClick(() => this.closeActions())
      Column() {
        if (this.actionEntry !== null) {
          Text((this.actionEntry as FsEntry).name)
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(Tint.ink)
            .maxLines(2)
            .width('100%')
          Text(this.entrySubtitle(this.actionEntry as FsEntry))
            .fontSize(Ui.captionSize)
            .fontColor(Tint.secondary)
            .margin({ top: 4, bottom: 14 })
            .width('100%')
          if ((this.actionEntry as FsEntry).isDir) {
            Row({ space: 10 }) {
              Button('打开')
                .layoutWeight(1)
                .height(Ui.rowHeight)
                .fontSize(Ui.bodySize)
                .backgroundColor(Tint.blueSoft)
                .fontColor(Tint.blue)
                .borderRadius(Ui.buttonRadius)
                .onClick(() => {
                  const entry: FsEntry = this.actionEntry as FsEntry;
                  this.closeActions();
                  this.enterDir(entry);
                })
              Button('重命名')
                .layoutWeight(1)
                .height(Ui.rowHeight)
                .fontSize(Ui.bodySize)
                .backgroundColor(Tint.fill)
                .fontColor(Tint.ink)
                .borderRadius(Ui.buttonRadius)
                .enabled(this.canWrite())
                .onClick(() => {
                  const entry: FsEntry = this.actionEntry as FsEntry;
                  this.openInput('rename', entry);
                })
            }
            .width('100%')
          } else {
            Row({ space: 10 }) {
              Button('预览')
                .layoutWeight(1)
                .height(Ui.rowHeight)
                .fontSize(Ui.bodySize)
                .backgroundColor(Tint.blueSoft)
                .fontColor(Tint.blue)
                .borderRadius(Ui.buttonRadius)
                .onClick(() => {
                  const entry: FsEntry = this.actionEntry as FsEntry;
                  this.closeActions();
                  this.openPreview(entry);
                })
              Button('下载')
                .layoutWeight(1)
                .height(Ui.rowHeight)
                .fontSize(Ui.bodySize)
                .backgroundColor(Tint.blue)
                .fontColor(Color.White)
                .borderRadius(Ui.buttonRadius)
                .onClick(() => {
                  const entry: FsEntry = this.actionEntry as FsEntry;
                  this.closeActions();
                  this.downloadEntry(entry);
                })
            }
            .width('100%')
            Row({ space: 10 }) {
              Button('用其他应用打开')
                .layoutWeight(1)
                .height(Ui.rowHeight)
                .fontSize(Ui.bodySize)
                .backgroundColor(Tint.fill)
                .fontColor(Tint.ink)
                .borderRadius(Ui.buttonRadius)
                .onClick(() => {
                  const entry: FsEntry = this.actionEntry as FsEntry;
                  this.closeActions();
                  this.downloadAndOpen(entry);
                })
              Button('重命名')
                .layoutWeight(1)
                .height(Ui.rowHeight)
                .fontSize(Ui.bodySize)
                .backgroundColor(Tint.fill)
                .fontColor(Tint.ink)
                .borderRadius(Ui.buttonRadius)
                .enabled(this.canWrite())
                .onClick(() => {
                  const entry: FsEntry = this.actionEntry as FsEntry;
                  this.openInput('rename', entry);
                })
            }
            .width('100%')
            .margin({ top: 8 })
          }
          Button('删除')
            .width('100%')
            .height(Ui.rowHeight)
            .fontSize(Ui.bodySize)
            .backgroundColor(Tint.redSoft)
            .fontColor(Tint.red)
            .borderRadius(Ui.buttonRadius)
            .margin({ top: 8 })
            .enabled(this.canWrite())
            .onClick(() => {
              const entry: FsEntry = this.actionEntry as FsEntry;
              this.confirmDelete(entry);
            })
        }
        Button('取消')
          .width('100%')
          .height(Ui.controlHeight)
          .fontSize(Ui.captionSize)
          .backgroundColor(Color.Transparent)
          .fontColor(Tint.secondary)
          .margin({ top: 4 })
          .onClick(() => this.closeActions())
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 22, bottom: 18 })
      .backgroundColor(Tint.card)
      .borderRadius({ topLeft: Ui.sheetRadius, topRight: Ui.sheetRadius })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  inputSheet() {
    Stack({ alignContent: Alignment.Center }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#33000000')
        .onClick(() => this.closeInput())
      Column() {
        Text(this.inputTitle)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(Tint.ink)
          .width('100%')
        TextInput({ text: $$this.inputValue, placeholder: '输入名称' })
          .width('100%')
          .height(Ui.rowHeight)
          .fontSize(Ui.bodySize)
          .backgroundColor(Tint.fill)
          .borderRadius(Ui.fieldRadius)
          .margin({ top: 14 })
          .onSubmit(() => this.submitInput())
        Row({ space: 10 }) {
          Button('取消')
            .layoutWeight(1)
            .height(Ui.rowHeight)
            .fontSize(Ui.bodySize)
            .backgroundColor(Tint.fill)
            .fontColor(Tint.ink)
            .borderRadius(Ui.buttonRadius)
            .onClick(() => this.closeInput())
          Button(this.busy ? '处理中…' : '确定')
            .layoutWeight(1)
            .height(Ui.rowHeight)
            .fontSize(Ui.bodySize)
            .backgroundColor(Tint.blue)
            .fontColor(Color.White)
            .borderRadius(Ui.buttonRadius)
            .enabled(!this.busy)
            .onClick(() => this.submitInput())
        }
        .width('100%')
        .margin({ top: 14 })
      }
      .width('88%')
      .padding(22)
      .backgroundColor(Tint.card)
      .borderRadius(24)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  previewOverlay() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#000000')
      Column() {
        Row({ space: 10 }) {
          Text(this.previewEntry !== null ? (this.previewEntry as FsEntry).name : '预览')
            .fontSize(14)
            .fontColor(Color.White)
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Stack() {
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize(20)
              .fontColor([Color.White])
          }
            .width(Ui.iconHit)
            .height(Ui.iconHit)
            .borderRadius(Ui.iconHit / 2)
            .backgroundColor('#33FFFFFF')
            .accessibilityText('关闭预览')
            .onClick(() => this.closePreview())
        }
        .width('100%')
        .padding({ left: 20, right: 12, top: 10, bottom: 10 })
        .alignItems(VerticalAlign.Center)
        if (this.previewLoading) {
          Column() {
            LoadingProgress().width(32).height(32).color('#FFFFFF')
          }
          .layoutWeight(1)
          .width('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.previewVideoPath.length > 0) {
          Video({
            src: fileUri.getUriFromPath(this.previewVideoPath),
            controller: this.videoController
          })
            .width('100%')
            .layoutWeight(1)
            .controls(true)
            .autoPlay(true)
            .objectFit(ImageFit.Contain)
        } else if (this.previewPixmap !== null) {
          Image(this.previewPixmap as image.PixelMap)
            .width('100%')
            .layoutWeight(1)
            .objectFit(ImageFit.Contain)
        }
        Row({ space: 10 }) {
          Button('下载 / 保存')
            .layoutWeight(1)
            .height(Ui.rowHeight)
            .fontSize(Ui.bodySize)
            .backgroundColor(Tint.blue)
            .fontColor(Color.White)
            .borderRadius(Ui.buttonRadius)
            .onClick(() => {
              if (this.previewEntry !== null) this.downloadEntry(this.previewEntry as FsEntry);
            })
          Button('关闭')
            .width(104)
            .height(Ui.rowHeight)
            .fontSize(Ui.bodySize)
            .backgroundColor('#33FFFFFF')
            .fontColor(Color.White)
            .borderRadius(Ui.buttonRadius)
            .onClick(() => this.closePreview())
        }
        .width('100%')
        .padding({ left: 20, right: 20, bottom: 28, top: 10 })
      }
      .width('100%')
      .height('100%')
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        this.headerBar()
        if (this.connected) {
          this.browserView()
        } else if (this.initializing) {
          this.initializingView()
        } else {
          this.connectView()
        }
      }
      .width('100%')
      .height('100%')

      if (this.showActions) {
        this.actionsSheet()
      }
      if (this.showInput) {
        this.inputSheet()
      }
      if (this.showPreview) {
        this.previewOverlay()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Tint.page)
  }
}
