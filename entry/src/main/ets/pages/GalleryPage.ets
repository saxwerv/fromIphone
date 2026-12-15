import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { scanBarcode } from '@kit.ScanKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { router, SymbolGlyphModifier } from '@kit.ArkUI';
import {
  DualEdgeFlowLightWithMaskParam,
  HdsSceneController,
  HdsSceneType,
  HdsVisualComponent,
  HdsTabs,
  HdsTabsController,
  hdsMaterial
} from '@kit.UIDesignKit';
import { announceServiceStatus } from '../gallery/AccessibilityAnnouncer';
import { showMediaSharePanel, SystemShareResult } from '../gallery/SystemShare';
import { UploadClient, UploadResult } from '../gallery/UploadClient';
import { BridgeChangeFeed, GalleryChangeNotice } from '../fs/BridgeChangeFeed';
import {
  AppThemePalette,
  resolveAppTheme,
  resolveOnAccent,
  resolvePageGradient,
  resolveServiceAccent
} from '../gallery/AppTheme';
import { BleLinkService } from '../BleLinkService';
import { FeatureId, ModuleManager } from '../ModuleManager';
import {
  FEATURE_GALLERY,
  PairInfo,
  parseFeaturePair
} from '../pairing/QrPairing';

const DOMAIN: number = 0x0003;
const TAG: string = 'XHBR-GALLERY';
const WAKE_DELAY_MS: number = 150;
const PAGE_SIZE: number = 60;
const SEARCH_LIMIT: number = 120;
const SWIPE_CLOSE: number = 80;
const EDGE_WIDTH: number = 40;

const COLOR_PAGE: string = '#EEF2F4';
const COLOR_CARD: string = '#FFFFFF';
const COLOR_BLUE: string = '#2F6BFF';
const COLOR_BLUE_SOFT: string = '#E8EEFF';
const COLOR_INK: string = '#10212B';
const COLOR_SECONDARY: string = '#5B6B77';
const COLOR_LINE: string = '#DEE5E9';
const COLOR_FILL: string = '#E4EBF0';
const COLOR_RED: string = '#E84026';
const COLOR_GREEN: string = '#1F9D55';
const COLOR_CLEAR: string = '#00000000';

interface PingResp {
  ok: boolean;
  app: string;
  version: number;
  photos: number;
  albums: number;
  changeToken?: string;
  changed?: boolean;
}

interface AlbumItem {
  id: string;
  name: string;
  count: number;
  cover: string;
}

interface AlbumsResp {
  ok: boolean;
  albums: AlbumItem[];
  changeToken?: string;
  changed?: boolean;
}

interface AssetItem {
  id: string;
  w: number;
  h: number;
  video: boolean;
  dur: number;
  date: number;
  name: string;
}

interface AssetsResp {
  ok: boolean;
  total: number;
  offset: number;
  assets: AssetItem[];
  changeToken?: string;
  changed?: boolean;
}

interface SearchResp {
  ok: boolean;
  total: number;
  keyword: string;
  assets: AssetItem[];
}

interface MonthGroup {
  key: string;
  label: string;
  items: AssetItem[];
}

// 跨页面会话缓存：从图库页返回后再进来，直接渲染上次的相册与照片，不再要求重新扫码
class GallerySession {
  ip: string = '172.20.10.1';
  port: string = '18080';
  token: string = 'xhbr2026';
  connected: boolean = false;
  photoCount: number = 0;
  albumCount: number = 0;
  albums: AlbumItem[] = [];
  activeAlbum: string = '__all__';
  assets: AssetItem[] = [];
  total: number = 0;
  nextOffset: number = 0;
  statusText: string = '未连接';
  tab: string = 'albums';
  enteredFromAlbum: boolean = false;
}

PersistentStorage.persistProp('xhbrGalleryIp', '172.20.10.1');
PersistentStorage.persistProp('xhbrGalleryPort', '18080');
PersistentStorage.persistProp('xhbrGalleryToken', 'xhbr2026');
PersistentStorage.persistProp('xhbrGalleryPaired', false);
PersistentStorage.persistProp('xhbrGalleryTab', 'albums');
PersistentStorage.persistProp('xhbrGallerySearchHistory', '');

const gallerySession: GallerySession = new GallerySession();

@Entry
@Component
struct GalleryPage {
  @State ip: string = '172.20.10.1';
  @State port: string = '18080';
  @State token: string = 'xhbr2026';

  @State statusText: string = '未连接';
  @State statusError: boolean = false;
  @State connected: boolean = false;
  @State demoMode: boolean = false;
  @State connecting: boolean = false;
  @State hasHistory: boolean = false;

  @State photoCount: number = 0;
  @State albumCount: number = 0;
  @State albums: AlbumItem[] = [];
  @State activeAlbum: string = '__all__';
  @State brokenCovers: string[] = [];

  @State assets: AssetItem[] = [];
  @State total: number = 0;
  @State nextOffset: number = 0;
  @State loadingMore: boolean = false;

  @StorageLink('xhbrGalleryTab') @Watch('onActiveTabChanged') activeTab: string = 'albums';
  @State smartExpanded: boolean = true;
  @State appExpanded: boolean = true;
  @State showManual: boolean = false;
  @State enteredFromAlbum: boolean = false;

  @State showPreview: boolean = false;
  @State previewId: string = '';
  @State previewVideo: boolean = false;
  @State previewDur: number = 0;
  @State previewName: string = '';
  @State previewW: number = 0;
  @State previewH: number = 0;
  @State previewScale: number = 1;
  @State saving: boolean = false;
  @State saveMessage: string = '';
  @State sharing: boolean = false;
  @State uploading: boolean = false;
  @State uploadProgress: string = '';
  @State previewSwipeX: number = 0;
  @State videoLocalUri: string = '';
  @State videoLoading: boolean = false;
  @State bleConnected: boolean = false;
  @State bleStatus: string = '';
  @State featureEnabled: boolean = false;
  private uploadClient: UploadClient = new UploadClient();
  @State previewLoading: boolean = false;
  @State previewTookLong: boolean = false;
  private previewSlowTimer: number = -1;
  private previewGuardTimer: number = -1;

  @State photoSwipeX: number = 0;
  @State photoColumnsTemplate: string = '1fr 1fr 1fr';
  @State momentColumnCount: number = 3;
  @State albumColumnCount: number = 3;

  @State showSearch: boolean = false;
  @State searchQuery: string = '';
  @State searchResults: AssetItem[] = [];
  @State searchTotal: number = 0;
  @State searchKeyword: string = '';
  @State searchLoading: boolean = false;
  @State searchDone: boolean = false;
  @State searchSwipeX: number = 0;
  @State galleryChangeBadge: number = 0;
  @State galleryChangeRevision: number = 0;
  @State galleryChangeText: string = '';
  @StorageLink('xhbrGallerySearchHistory') searchHistoryRaw: string = '';
  @StorageProp('reduceMotionEnabled') reduceMotion: boolean = false;
  @StorageProp('colorModeDark') darkMode: boolean = false;

  private videoController: VideoController = new VideoController();
  private previewFocusKey: string = '';
  private welcomeGlow: HdsSceneController = new HdsSceneController();
  private bleStateListener: ((connected: boolean, status: string) => void) | null = null;
  private galleryChangeListener: ((notice: GalleryChangeNotice) => void) | null = null;
  private onDemandRefreshing: boolean = false;
  private hasAppearedOnce: boolean = false;
  private lastLoadedChangeToken: string = '';

  private palette(): AppThemePalette {
    return resolveAppTheme(this.darkMode);
  }
  private headerMaterialTint(): string {
    return this.darkMode ? '#1A0E151B' : '#26FFFFFF';
  }
  private tabBarMaskTint(): string {
    return this.darkMode ? '#660E151B' : '#66EEF2F4';
  }
  private galleryTabBar(normalIcon: Resource, selectedIcon: Resource, label: string): BottomTabBarStyle {
    const normal = new SymbolGlyphModifier(normalIcon);
    normal.fontColor([this.palette().secondary]);
    normal.fontSize(20);
    const selected = new SymbolGlyphModifier(selectedIcon);
    selected.fontColor([this.palette().primary]);
    selected.fontSize(20);
    const symbol: TabBarSymbol = {
      normal: normal,
      selected: selected
    };
    return new BottomTabBarStyle(symbol, label);
  }
  private connectionLabel(): string {
    if (this.connecting) return '正在连接 iPhone…';
    if (this.connected) {
      return this.bleConnected ? 'iPhone 星河桥 · 已连接' : 'iPhone 星河桥 · 蓝牙已断开';
    }
    if (this.demoMode) return '未连接 · 演示内容';
    return this.hasHistory ? '连接已断开' : '未连接';
  }
  private connectionTone(): string {
    if (this.connected) {
      return this.bleConnected
        ? resolveServiceAccent(COLOR_GREEN, this.darkMode)
        : this.palette().warning;
    }
    if (this.connecting) return resolveServiceAccent(COLOR_BLUE, this.darkMode);
    return this.palette().muted;
  }
  private demoImage(id: string): Resource {
    switch (id) {
      case 'demo-01': return $rawfile('gallery-demo/photo01.jpg');
      case 'demo-02': return $rawfile('gallery-demo/photo02.jpg');
      case 'demo-03': return $rawfile('gallery-demo/photo03.jpg');
      case 'demo-04': return $rawfile('gallery-demo/photo04.jpg');
      case 'demo-05': return $rawfile('gallery-demo/photo05.jpg');
      case 'demo-06': return $rawfile('gallery-demo/photo06.jpg');
      case 'demo-07': return $rawfile('gallery-demo/photo07.jpg');
      case 'demo-08': return $rawfile('gallery-demo/photo08.jpg');
      case 'demo-09': return $rawfile('gallery-demo/photo09.jpg');
      case 'demo-10': return $rawfile('gallery-demo/photo10.jpg');
      case 'demo-11': return $rawfile('gallery-demo/photo11.jpg');
      case 'demo-12': return $rawfile('gallery-demo/photo12.jpg');
      default: return $rawfile('gallery-demo/photo01.jpg');
    }
  }
  private demoAlbums(): AlbumItem[] {
    return [
      { id: 'recent', name: '最近项目', count: 8, cover: 'demo-02' },
      { id: 'videos', name: '视频', count: 3, cover: 'demo-04' },
      { id: 'screenshots', name: '截图', count: 2, cover: 'demo-07' },
      { id: 'screenrecordings', name: '屏幕录制', count: 1, cover: 'demo-08' },
      { id: 'selfies', name: '自拍', count: 2, cover: 'demo-09' },
      { id: 'deleted', name: '最近删除', count: 2, cover: 'demo-12' }
    ];
  }
  private buildDemoAssets(): AssetItem[] {
    const now: number = Date.now();
    const list: AssetItem[] = [];
    for (let i: number = 0; i < 12; i++) {
      const n: number = i + 1;
      const isVideo: boolean = i === 3 || i === 7 || i === 11;
      list.push({
        id: 'demo-' + (n < 10 ? '0' : '') + n,
        w: 900,
        h: 900,
        video: isVideo,
        dur: isVideo ? (i === 3 ? 14 : (i === 7 ? 28 : 9)) : 0,
        date: now - i * 86400000,
        name: 'DEMO_IMG_' + (1000 + i) + '.HEIC'
      });
    }
    return list;
  }
  private demoAssetsForAlbum(album: string): AssetItem[] {
    const all: AssetItem[] = this.buildDemoAssets();
    if (album === 'recent') return all.slice(0, 8);
    if (album === 'videos') return [all[3], all[7], all[11]];
    if (album === 'screenshots') return [all[4], all[5]];
    if (album === 'screenrecordings') return [all[7]];
    if (album === 'selfies') return [all[8], all[9]];
    if (album === 'deleted') return [all[10], all[11]];
    return all;
  }
  private loadDemoGallery(): void {
    if (this.connected) return;
    const list: AssetItem[] = this.buildDemoAssets();
    this.demoMode = true;
    this.connecting = false;
    this.albums = this.demoAlbums();
    this.activeAlbum = '__all__';
    this.assets = list;
    this.total = list.length;
    this.photoCount = list.length;
    this.albumCount = this.albums.length;
    this.nextOffset = list.length;
    this.loadingMore = false;
    this.setStatus('未连接 · 演示内容', false);
  }
  private photoMonthLabel(): string {
    if (this.assets.length === 0) return '全部照片';
    const d: Date = new Date(this.assets[0].date);
    return d.getFullYear() + '年' + (d.getMonth() + 1) + '月';
  }
  private recentHeroSubtitle(): string {
    const count: number = this.total > 0 ? this.total : this.assets.length;
    return '最近 · 共 ' + count + ' 张';
  }
  private previewDimensions(): string {
    if (this.previewW > 0 && this.previewH > 0) {
      return this.previewW + ' × ' + this.previewH;
    }
    return '原图';
  }
  private connectionTileColor(dark: boolean, index: number): string {
    if (dark) {
      return index % 2 === 0 ? '#20303A' : '#2A3B45';
    }
    return index % 2 === 0 ? '#E9F0F4' : '#DDE8ED';
  }
  private connectionSceneGradient(): Array<[string, number]> {
    if (this.darkMode) {
      return resolvePageGradient(true, '#2F6BFF', '#111C23');
    }
    return [['#E5EEFF', 0], ['#F7FAFF', 0.48], ['#EEF2F4', 1]];
  }
  private headerGradient(): Array<[string, number]> {
    if (this.darkMode) {
      return [['#35141F29', 0], ['#E61A242C', 0.56], ['#E60E151B', 1]];
    }
    return [['#F7FBFF', 0], ['#EAF2FF', 0.52], ['#F3F6F8', 1]];
  }
  private primaryButtonGradient(): Array<[string, number]> {
    if (this.darkMode) {
      return [['#B8CBFF', 0], ['#6E93FF', 0.42], ['#365ACB', 1]];
    }
    return [['#8DB3FF', 0], ['#4A78FF', 0.4], ['#1D43C6', 1]];
  }
  private secondaryButtonGradient(): Array<[string, number]> {
    if (this.darkMode) {
      return [['#344754', 0], ['#22333D', 0.6], ['#18252D', 1]];
    }
    return [['#FFFFFF', 0], ['#F4F8FF', 0.55], ['#E7EEFF', 1]];
  }
  private welcomeGlowParams: DualEdgeFlowLightWithMaskParam = {
    backgroundMaskColors: ['#00000000', '#142F6BFF', '#00000000'],
    firstEdgeFlowLight: {
      startPos: 0.08,
      endPos: 0.44,
      color: '#A7D4FF'
    },
    secondEdgeFlowLight: {
      startPos: 0.56,
      endPos: 0.92,
      color: '#C4B7FF'
    }
  };
  private searchTimer: number = -1;
  private searchSeq: number = 0;
  private assetSeq: number = 0;
  private photoSwipeEdge: boolean = false;
  private previewPinchStart: number = 1;
  private galleryTabsController: HdsTabsController = new HdsTabsController();

  aboutToAppear(): void {
    try {
      this.welcomeGlow.setSceneParams(this.welcomeGlowParams);
    } catch (e) {
      // The welcome light is decorative; the gradient remains as fallback.
    }
    this.ip = gallerySession.ip;
    this.port = gallerySession.port;
    this.token = gallerySession.token;
    const savedIp: string | undefined = AppStorage.get<string>('xhbrGalleryIp');
    if (savedIp !== undefined && savedIp.length > 0) this.ip = savedIp;
    const savedPort: string | undefined = AppStorage.get<string>('xhbrGalleryPort');
    if (savedPort !== undefined && savedPort.length > 0) this.port = savedPort;
    const savedToken: string | undefined = AppStorage.get<string>('xhbrGalleryToken');
    if (savedToken !== undefined && savedToken.length > 0) this.token = savedToken;
    const paired: boolean | undefined = AppStorage.get<boolean>('xhbrGalleryPaired');
    this.hasHistory = gallerySession.connected || (paired !== undefined && paired);
    // BLE 是全局底座，由 ModuleManager/BleLinkService 持有；页面只读取状态。
    this.refreshBleState();
    this.featureEnabled = ModuleManager.shared.active === FeatureId.GALLERY;
    this.attachBleListener();
    this.attachGalleryChangeListener();
    this.syncGalleryChangeState();
    this.smartExpanded = true;
    this.appExpanded = true;

    if (gallerySession.connected || gallerySession.albums.length > 0 || gallerySession.assets.length > 0) {
      // 先把上次缓存直接渲染出来，避免闪空，再后台静默校验连接
      this.restoreFromSession();
      hilog.info(DOMAIN, TAG, '[XHBR] restore cache albums=%{public}d assets=%{public}d tab=%{public}s',
        this.albums.length, this.assets.length, this.activeTab);
      this.refreshQuietly();
      return;
    }
    if (this.hasHistory) {
      hilog.info(DOMAIN, TAG, '[XHBR] auto connect with saved address');
      this.autoConnect();
      return;
    }
    this.loadDemoGallery();
    hilog.info(DOMAIN, TAG, '[XHBR] no history, show connect card');
  }

  onPageShow(): void {
    this.refreshBleState();
    this.featureEnabled = ModuleManager.shared.active === FeatureId.GALLERY;
    this.attachBleListener();
    this.attachGalleryChangeListener();
    this.syncGalleryChangeState();
    if (this.hasAppearedOnce && this.galleryChangeBadge > 0 && this.connected) {
      this.refreshPendingGalleryChange();
    }
    this.hasAppearedOnce = true;
  }

  aboutToDisappear(): void {
    if (this.bleStateListener !== null) {
      BleLinkService.shared.removeStateListener(this.bleStateListener);
      this.bleStateListener = null;
    }
    if (this.galleryChangeListener !== null) {
      BridgeChangeFeed.shared().removeGalleryListener(this.galleryChangeListener);
      this.galleryChangeListener = null;
    }
  }

  private attachBleListener(): void {
    if (this.bleStateListener !== null) return;
    this.bleStateListener = (connected: boolean, status: string): void => {
      setTimeout(() => {
        this.bleConnected = connected;
        this.bleStatus = status;
      }, 0);
    };
    BleLinkService.shared.addStateListener(this.bleStateListener);
  }

  private attachGalleryChangeListener(): void {
    if (this.galleryChangeListener !== null) return;
    this.galleryChangeListener = (notice: GalleryChangeNotice): void => {
      setTimeout(() => {
        this.galleryChangeBadge = BridgeChangeFeed.shared().galleryBadge;
        this.galleryChangeRevision = BridgeChangeFeed.shared().galleryRevision;
        const added: number = notice.added;
        const removed: number = notice.removed;
        this.galleryChangeText = '相册有变更：新增 ' + added + '，删除 ' + removed +
          '。只在打开/按需刷新时获取内容。';
      }, 0);
    };
    BridgeChangeFeed.shared().addGalleryListener(this.galleryChangeListener);
  }

  private syncGalleryChangeState(): void {
    this.galleryChangeBadge = BridgeChangeFeed.shared().galleryBadge;
    this.galleryChangeRevision = BridgeChangeFeed.shared().galleryRevision;
    const last = BridgeChangeFeed.shared().lastGallery;
    if (last !== null) {
      this.galleryChangeText = '相册有变更：新增 ' + last.added + '，删除 ' + last.removed +
        '。只在打开/按需刷新时获取内容。';
    }
  }

  private noteLoadedChangeToken(token: string | undefined): void {
    if (token === undefined || token.length === 0) return;
    this.lastLoadedChangeToken = token;
    BridgeChangeFeed.shared().markGalleryHandled(token);
    this.galleryChangeBadge = BridgeChangeFeed.shared().galleryBadge;
  }

  private async refreshPendingGalleryChange(): Promise<void> {
    if (!this.connected || this.onDemandRefreshing) return;
    this.onDemandRefreshing = true;
    this.setStatus('发现相册变更，正在按需刷新…', false);
    try {
      await this.loadAlbums(true);
      await this.loadAssets(true);
      const currentToken: string = BridgeChangeFeed.shared().galleryToken;
      if (currentToken.length > 0 && currentToken === this.lastLoadedChangeToken) {
        BridgeChangeFeed.shared().markGalleryHandled(currentToken);
      }
      this.galleryChangeBadge = BridgeChangeFeed.shared().galleryBadge;
    } finally {
      this.onDemandRefreshing = false;
    }
  }

  private restoreFromSession(): void {
    this.connected = gallerySession.connected;
    this.photoCount = gallerySession.photoCount;
    this.albumCount = gallerySession.albumCount;
    this.albums = gallerySession.albums;
    this.activeAlbum = gallerySession.activeAlbum;
    this.assets = gallerySession.assets;
    this.total = gallerySession.total;
    this.nextOffset = gallerySession.nextOffset;
    const savedTab: string | undefined = AppStorage.get<string>('xhbrGalleryTab');
    if (savedTab === 'photos' || savedTab === 'albums' || savedTab === 'times') {
      this.activeTab = savedTab;
    } else {
      this.activeTab = gallerySession.tab.length > 0 ? gallerySession.tab : 'albums';
    }
    this.enteredFromAlbum = gallerySession.enteredFromAlbum;
    this.setStatus(gallerySession.statusText, false);
    if (this.assets.length === 0) this.loadDemoGallery();
  }

  private saveSession(): void {
    AppStorage.setOrCreate('xhbrGalleryIp', this.ip.trim());
    AppStorage.setOrCreate('xhbrGalleryPort', this.port.trim());
    AppStorage.setOrCreate('xhbrGalleryToken', this.token.trim());
    gallerySession.ip = this.ip;
    gallerySession.port = this.port;
    gallerySession.token = this.token;
    gallerySession.connected = this.connected;
    gallerySession.photoCount = this.photoCount;
    gallerySession.albumCount = this.albumCount;
    gallerySession.albums = this.albums;
    gallerySession.activeAlbum = this.activeAlbum;
    gallerySession.assets = this.assets;
    gallerySession.total = this.total;
    gallerySession.nextOffset = this.nextOffset;
    gallerySession.statusText = this.statusText;
    gallerySession.tab = this.activeTab;
    gallerySession.enteredFromAlbum = this.enteredFromAlbum;
  }

  // 回到页面时静默 ping：成功就刷新计数与相册，失败也不清空已缓存内容
  private async refreshQuietly(): Promise<void> {
    try {
      const text: string = await this.getText('/v1/ping?t=' + encodeURIComponent(this.token.trim()));
      const resp: PingResp = JSON.parse(text) as PingResp;
      if (!resp.ok) throw new Error('服务返回 ok=false');
      this.connected = true;
      this.demoMode = false;
      this.photoCount = resp.photos;
      this.albumCount = resp.albums;
      this.noteLoadedChangeToken(resp.changeToken);
      this.setStatus('已连接 · ' + resp.photos + ' 张照片 · ' + resp.albums + ' 个相册', false);
      this.saveSession();
      hilog.info(DOMAIN, TAG, '[XHBR] quiet ping ok photos=%{public}d', resp.photos);
      await this.loadAlbums(true);
      if (this.demoMode) await this.loadAssets(true);
    } catch (e) {
      this.connected = false;
      this.setStatus('连接已断开，点右上角 ＋ 重新连接', true);
      if (this.assets.length === 0) this.loadDemoGallery();
      this.saveSession();
      hilog.warn(DOMAIN, TAG, '[XHBR] quiet ping failed: %{public}s', (e as Error).message);
    }
  }

  private async autoConnect(): Promise<void> {
    if (this.connecting) return;
    await this.connect(true, false);
  }

  private baseUrl(): string {
    return 'http://' + this.ip.trim() + ':' + this.port.trim();
  }

  private thumbUrl(id: string): ResourceStr {
    if (id.startsWith('demo-')) return this.demoImage(id);
    return this.baseUrl() + '/v1/thumb?t=' + encodeURIComponent(this.token.trim())
      + '&id=' + encodeURIComponent(id) + '&size=256';
  }

  private origUrl(id: string): string {
    return this.baseUrl() + '/v1/orig?t=' + encodeURIComponent(this.token.trim())
      + '&id=' + encodeURIComponent(id);
  }

  // 预览用：服务端已把 EXIF 方向烘焙进像素，避免放大后图片倒转
  private previewUrl(id: string): ResourceStr {
    if (id.startsWith('demo-')) return this.demoImage(id);
    return this.baseUrl() + '/v1/preview?t=' + encodeURIComponent(this.token.trim())
      + '&id=' + encodeURIComponent(id) + '&max=2048';
  }

  private setStatus(text: string, error: boolean): void {
    this.statusText = text;
    this.statusError = error;
  }

  private toast(text: string): void {
    this.getUIContext().getPromptAction().showToast({ message: text, duration: 2000 });
  }

  // 发送到 iPhone：系统相册选图 → 逐张 POST 到星河桥 /v1/upload
  private async sendToIphone(): Promise<void> {
    if (this.uploading) return;
    if (!this.connected) {
      this.toast('请先连接 iPhone');
      return;
    }
    let uris: Array<string> = [];
    try {
      const picker = new photoAccessHelper.PhotoViewPicker();
      const res = await picker.select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
        maxSelectNumber: 9
      });
      if (res.photoUris !== undefined) uris = res.photoUris;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[XHBR] upload pick cancelled: %{public}s', (e as Error).message);
      return;
    }
    if (uris.length === 0) return;

    this.uploading = true;
    this.uploadProgress = '正在发送 1/' + uris.length + '…';
    hilog.info(DOMAIN, TAG, '[XHBR] upload start count=%{public}d', uris.length);
    let okCount: number = 0;
    let failCount: number = 0;
    try {
      for (let i = 0; i < uris.length; i++) {
        this.uploadProgress = '正在发送 ' + (i + 1) + '/' + uris.length + '…';
        const uri: string = uris[i];
        const path: string = uri.replace('file://', '');
        const name: string = this.uploadFileName(uri);
        // BLE 心跳把 iOS 进程叫醒，随后这张 HTTP 上传才有机会被处理
        await this.wake();
        const result: UploadResult = await this.uploadClient.upload(
          this.baseUrl(), this.token.trim(), path, name);
        if (result.ok) {
          okCount++;
          hilog.info(DOMAIN, TAG, '[XHBR] upload ok i=%{public}d/%{public}d id=%{public}s',
            i + 1, uris.length, result.assetId);
        } else {
          failCount++;
          hilog.warn(DOMAIN, TAG, '[XHBR] upload failed i=%{public}d/%{public}d code=%{public}d err=%{public}s',
            i + 1, uris.length, result.statusCode, result.error);
        }
      }
    } finally {
      this.uploading = false;
      this.uploadProgress = '';
    }
    hilog.info(DOMAIN, TAG, '[XHBR] upload done ok=%{public}d fail=%{public}d', okCount, failCount);
    if (failCount === 0) {
      this.toast('已发送 ' + okCount + ' 张到 iPhone');
    } else {
      this.toast(okCount + ' 张成功 / ' + failCount + ' 张失败');
    }
  }

  private uploadFileName(uri: string): string {
    const clean: string = uri.split('?')[0];
    const parts: Array<string> = clean.split('/');
    let name: string = parts.length > 0 ? parts[parts.length - 1] : '';
    try {
      name = decodeURIComponent(name);
    } catch (e) {
      // 文件名不是合法 URL 编码时保留原样
    }
    if (name.length === 0) {
      name = 'IMG_' + Date.now() + '.jpg';
    } else if (!name.includes('.')) {
      name = name + '.jpg';
    }
    return name;
  }

  private formatDur(dur: number): string {
    const total: number = dur > 0 ? Math.floor(dur) : 0;
    const m: number = Math.floor(total / 60);
    const s: number = total % 60;
    return m + ':' + (s < 10 ? '0' + s : '' + s);
  }

  private canLoadMore(): boolean {
    return this.connected && !this.connecting && !this.loadingMore
      && this.assets.length > 0 && this.assets.length < this.total;
  }

  private saveExt(): string {
    const lower: string = this.previewName.toLowerCase();
    if (this.previewVideo) {
      if (lower.endsWith('.mov')) return 'mov';
      return 'mp4';
    }
    if (lower.endsWith('.png')) return 'png';
    if (lower.endsWith('.heic')) return 'heic';
    if (lower.endsWith('.heif')) return 'heif';
    if (lower.endsWith('.webp')) return 'webp';
    return 'jpg';
  }

  // MARK: - BLE 状态

  /** BLE 链路由全局 BleLinkService 持有；这里只同步展示状态。 */
  private refreshBleState(): void {
    try {
      this.bleConnected = BleLinkService.shared.isConnected();
      this.bleStatus = BleLinkService.shared.status;
    } catch (e) {
      this.bleConnected = false;
      this.bleStatus = '蓝牙底座未就绪';
      hilog.warn(DOMAIN, TAG, '[XHBR] ble state read failed: %{public}s', (e as Error).message);
    }
  }

  /** 写一帧心跳并等一小段：把 iPhone 进程唤醒，再发真正的请求 */
  private async wake(): Promise<void> {
    if (!BleLinkService.shared.isConnected()) return;
    await BleLinkService.shared.heartbeat();
    await new Promise<void>((resolve: () => void) => setTimeout(resolve, WAKE_DELAY_MS));
  }

  private async getText(path: string): Promise<string> {
    let lastError: Error = new Error('请求失败');
    for (let attempt = 0; attempt < 3; attempt++) {
      await this.wake();
      try {
        return await this.getTextOnce(path);
      } catch (e) {
        lastError = e as Error;
        hilog.warn(DOMAIN, TAG, '[XHBR] getText attempt=%{public}d failed: %{public}s',
          attempt + 1, lastError.message);
      }
    }
    throw lastError;
  }

  private async getTextOnce(path: string): Promise<string> {
    const client = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        connectTimeout: 5000,
        readTimeout: 15000,
        expectDataType: http.HttpDataType.STRING
      };
      const resp = await client.request(this.baseUrl() + path, options);
      const result: string | Object | ArrayBuffer = resp.result;
      if (resp.responseCode !== 200) {
        throw new Error('HTTP ' + resp.responseCode);
      }
      if (typeof result !== 'string') {
        throw new Error('返回内容不是文本');
      }
      return result;
    } finally {
      client.destroy();
    }
  }

  private async fetchBytes(url: string): Promise<ArrayBuffer> {
    let lastError: Error = new Error('请求失败');
    for (let attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) await this.wake();
      try {
        return await this.fetchBytesOnce(url);
      } catch (e) {
        lastError = e as Error;
        hilog.warn(DOMAIN, TAG, '[XHBR] fetchBytes attempt=%{public}d failed: %{public}s',
          attempt + 1, lastError.message);
      }
    }
    throw lastError;
  }

  private async fetchBytesOnce(url: string): Promise<ArrayBuffer> {
    const client = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        connectTimeout: 5000,
        readTimeout: 20000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      const resp = await client.request(url, options);
      if (resp.responseCode !== 200) {
        throw new Error('HTTP ' + resp.responseCode);
      }
      if (resp.result instanceof ArrayBuffer) {
        return resp.result;
      }
      throw new Error('返回内容不是二进制');
    } finally {
      client.destroy();
    }
  }

  private async writeFile(path: string, data: ArrayBuffer): Promise<void> {
    const file = await fs.open(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
    try {
      await fs.write(file.fd, data);
    } finally {
      await fs.close(file);
    }
  }

  // 扫码连接：xhbr://connect?ip=..&port=..&t=.. 或 http://ip:port/v1/ping?t=..
  private async scanPair(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const res = await scanBarcode.startScanForResult(ctx);
      if (res && res.originalValue && res.originalValue.length > 0) {
        const info: PairInfo =
          parseFeaturePair(res.originalValue, FEATURE_GALLERY);
        if (!info.ok) {
          this.toast('这张码不是图库码，请扫“图库二维码”（18080）');
          hilog.warn(DOMAIN, TAG, '[XHBR] scan parse failed len=%{public}d',
            res.originalValue.length);
          return;
        }
        this.ip = info.ip;
        this.port = info.port;
        this.token = info.token;
        hilog.info(DOMAIN, TAG, '[XHBR] scan pair ip=%{public}s port=%{public}s',
          info.ip, info.port);
        await this.connect(false, true);
      }
    } catch (e) {
      this.toast('扫码已取消');
      hilog.warn(DOMAIN, TAG, '[XHBR] scan cancelled: %{public}s', (e as Error).message);
    }
  }

  private parsePair(raw: string): PairInfo {
    const text: string = raw.trim();
    const fail: PairInfo = {
      ok: false, ip: '', port: '', token: '', feature: ''
    };
    if (text.length === 0) return fail;

    if (text.startsWith('xhbr://connect')) {
      const q: number = text.indexOf('?');
      if (q < 0) return fail;
      const query: string = text.substring(q + 1);
      const ip: string = this.queryValue(query, 'ip');
      const token: string = this.queryValue(query, 't');
      const feature: string = this.queryValue(query, 'feature');
      // v3 图库码用 feature=gallery&port=18080；其他功能的 v3 码不是图库码。
      // 旧 v2 多合一码没有 feature，同时带 fs=18081 与 gallery=18080，只取 gallery。
      if (feature.length > 0 && feature !== 'gallery' &&
        this.queryValue(query, 'gallery').length === 0) {
        return fail;
      }
      let portText: string = feature === 'gallery'
        ? this.queryValue(query, 'port')
        : this.queryValue(query, 'gallery');
      if (portText.length === 0) portText = this.queryValue(query, 'port');
      if (ip.length === 0 || token.length === 0) return fail;
      const port: string = portText.length > 0 ? portText : '18080';
      const info: PairInfo = {
        ok: true, ip: ip, port: port, token: token, feature: FEATURE_GALLERY
      };
      return info;
    }

    const lower: string = text.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      const schemeEnd: number = text.indexOf('://');
      let rest: string = text.substring(schemeEnd + 3);
      let query: string = '';
      const q: number = rest.indexOf('?');
      if (q >= 0) {
        query = rest.substring(q + 1);
        rest = rest.substring(0, q);
      }
      const slash: number = rest.indexOf('/');
      if (slash >= 0) rest = rest.substring(0, slash);
      if (rest.length === 0) return fail;
      let host: string = rest;
      let port: string = this.queryValue(query, 'gallery');
      if (port.length === 0) port = this.queryValue(query, 'port');
      const colon: number = rest.lastIndexOf(':');
      if (colon > 0) {
        host = rest.substring(0, colon);
        const p: string = rest.substring(colon + 1);
        if (p.length > 0 && port.length === 0) port = p;
      }
      if (port.length === 0) port = '18080';
      let token: string = this.queryValue(query, 't');
      if (token.length === 0) token = this.queryValue(query, 'token');
      if (host.length === 0 || token.length === 0) return fail;
      const info: PairInfo = {
        ok: true, ip: host, port: port, token: token, feature: ''
      };
      return info;
    }
    return fail;
  }

  private queryValue(query: string, key: string): string {
    if (query.length === 0) return '';
    const parts: string[] = query.split('&');
    for (let i = 0; i < parts.length; i++) {
      const part: string = parts[i];
      const eq: number = part.indexOf('=');
      if (eq < 0) continue;
      if (part.substring(0, eq) !== key) continue;
      const value: string = part.substring(eq + 1);
      try {
        return decodeURIComponent(value);
      } catch {
        return value;
      }
    }
    return '';
  }

  private async connect(silent: boolean, switchToAlbums: boolean): Promise<void> {
    if (!this.featureEnabled) {
      if (!silent) this.setStatus('请先在功能中心开启「分布式图库」', true);
      return;
    }
    // 18081 是文件/剪贴板/接续服务；图库固定走 18080。
    if (this.port.trim() === '18081') this.port = '18080';
    const ip: string = this.ip.trim();
    const port: string = this.port.trim();
    const token: string = this.token.trim();
    if (ip.length === 0 || port.length === 0 || token.length === 0) {
      if (!silent) this.setStatus('请先填写 IP、端口和 token', true);
      return;
    }
    if (this.connecting) return;

    this.connecting = true;
    if (!silent) {
      this.showManual = false;
      this.setStatus('正在连接…', false);
      if (switchToAlbums) {
        this.activeTab = 'albums';
        this.activeAlbum = '__all__';
        this.assets = [];
        this.total = 0;
        this.nextOffset = 0;
        this.assetSeq = this.assetSeq + 1;
        this.enteredFromAlbum = false;
      }
    }
    hilog.info(DOMAIN, TAG, '[XHBR] connect silent=%{public}s ip=%{public}s port=%{public}s',
      silent ? 'true' : 'false', ip, port);
    try {
      const text: string = await this.getText('/v1/ping?t=' + encodeURIComponent(token));
      const resp: PingResp = JSON.parse(text) as PingResp;
      if (!resp.ok) throw new Error('服务返回 ok=false');
      this.connected = true;
      this.hasHistory = true;
      this.photoCount = resp.photos;
      this.albumCount = resp.albums;
      this.noteLoadedChangeToken(resp.changeToken);
      AppStorage.setOrCreate('xhbrGalleryPaired', true);
      this.setStatus('已连接 · ' + resp.photos + ' 张照片 · ' + resp.albums + ' 个相册', false);
      this.saveSession();
      // 连接成功后刷新 BLE 底座状态（链路由 ModuleManager 持有）
      this.refreshBleState();
      hilog.info(DOMAIN, TAG, '[XHBR] ping ok photos=%{public}d albums=%{public}d',
        resp.photos, resp.albums);
      await this.loadAlbums(false);
      if (switchToAlbums || this.assets.length === 0) {
        await this.loadAssets(true);
      }
      if (switchToAlbums) this.activeTab = 'albums';
      this.saveSession();
    } catch (e) {
      this.connected = false;
      this.loadDemoGallery();
      if (!silent) {
        this.setStatus('连接失败：' + (e as Error).message, true);
        this.toast('连接失败');
      }
      hilog.error(DOMAIN, TAG, '[XHBR] connect failed: %{public}s', (e as Error).message);
    } finally {
      this.connecting = false;
      this.saveSession();
    }
  }

  private async activateGallery(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const ok: boolean = await ModuleManager.shared.activate(FeatureId.GALLERY, ctx);
      this.featureEnabled = ok;
      if (!ok) {
        this.setStatus(ModuleManager.shared.lastError, true);
        return;
      }
      this.setStatus('分布式图库已开启，正在连接 iPhone…', false);
      this.refreshBleState();
    } catch (error) {
      this.setStatus('开启失败：' + (error as Error).message, true);
    }
  }

  private async loadAlbums(quiet: boolean): Promise<void> {
    try {
      const text: string = await this.getText('/v1/albums?t=' + encodeURIComponent(this.token.trim()));
      const resp: AlbumsResp = JSON.parse(text) as AlbumsResp;
      if (!resp.ok) throw new Error('服务返回 ok=false');
      const raw: AlbumItem[] = [];
      if (resp.albums !== undefined && resp.albums !== null) {
        for (let i = 0; i < resp.albums.length; i++) {
          raw.push(resp.albums[i]);
        }
      }
      this.albums = this.normalizeAlbums(raw);
      this.noteLoadedChangeToken(resp.changeToken);
      this.brokenCovers = [];
      if (!this.albumExists(this.activeAlbum)) {
        this.activeAlbum = '__all__';
      }
      hilog.info(DOMAIN, TAG, '[XHBR] albums ok count=%{public}d', this.albums.length);
      this.saveSession();
    } catch (e) {
      if (!quiet) this.setStatus('相册列表读取失败：' + (e as Error).message, true);
      hilog.error(DOMAIN, TAG, '[XHBR] albums failed: %{public}s', (e as Error).message);
    }
  }

  private async loadAssets(reset: boolean): Promise<void> {
    if (!this.connected) {
      this.setStatus('请先连接 iPhone', true);
      return;
    }
    if (this.loadingMore && !reset) return;
    if (!reset && this.total > 0 && this.nextOffset >= this.total) return;

    this.assetSeq = this.assetSeq + 1;
    const seq: number = this.assetSeq;
    const album: string = this.activeAlbum;
    const start: number = reset ? 0 : this.nextOffset;
    this.loadingMore = true;
    if (reset) {
      this.assets = [];
      this.total = 0;
      this.nextOffset = 0;
    }
    try {
      const path: string = '/v1/assets?t=' + encodeURIComponent(this.token.trim())
        + '&album=' + encodeURIComponent(album)
        + '&offset=' + start + '&limit=' + PAGE_SIZE;
      const text: string = await this.getText(path);
      if (seq !== this.assetSeq || album !== this.activeAlbum) return;
      const resp: AssetsResp = JSON.parse(text) as AssetsResp;
      if (!resp.ok) throw new Error('服务返回 ok=false');
      const page: AssetItem[] = [];
      if (resp.assets !== undefined && resp.assets !== null) {
        for (let i = 0; i < resp.assets.length; i++) {
          page.push(resp.assets[i]);
        }
      }
      if (seq !== this.assetSeq || album !== this.activeAlbum) return;
      this.assets = reset ? page : this.assets.concat(page);
      this.total = resp.total;
      this.noteLoadedChangeToken(resp.changeToken);
      this.nextOffset = start + page.length;
      this.demoMode = false;
      hilog.info(DOMAIN, TAG, '[XHBR] assets ok offset=%{public}d count=%{public}d total=%{public}d',
        start, page.length, resp.total);
    } catch (e) {
      if (seq === this.assetSeq) {
        this.setStatus('读取照片失败：' + (e as Error).message, true);
        if (this.assets.length === 0) this.loadDemoGallery();
      }
      hilog.error(DOMAIN, TAG, '[XHBR] assets failed: %{public}s', (e as Error).message);
    } finally {
      if (seq === this.assetSeq) {
        this.loadingMore = false;
        this.saveSession();
      }
    }
  }

  private maybeLoadMore(): void {
    if (this.demoMode) return;
    if (!this.connected || this.connecting || this.loadingMore) return;
    if (this.assets.length === 0) return;
    if (this.assets.length >= this.total) return;
    this.loadAssets(false);
  }

  private albumExists(id: string): boolean {
    for (let i = 0; i < this.albums.length; i++) {
      if (this.albums[i].id === id) return true;
    }
    return false;
  }

  private openAlbum(id: string): void {
    if (!this.connected && !this.demoMode) {
      this.toast('连接已断开，点右上角 ＋ 重新连接');
      return;
    }
    this.enteredFromAlbum = true;
    this.activeTab = 'photos';
    this.photoSwipeX = 0;
    this.activeAlbum = id;
    if (this.demoMode) {
      const list: AssetItem[] = this.demoAssetsForAlbum(id);
      this.assets = list;
      this.total = list.length;
      this.nextOffset = list.length;
      this.loadingMore = false;
      return;
    }
    this.assets = [];
    this.total = 0;
    this.nextOffset = 0;
    this.assetSeq = this.assetSeq + 1;
    this.loadingMore = false;
    hilog.info(DOMAIN, TAG, '[XHBR] album select id=%{public}s', id);
    this.loadAssets(true);
    this.saveSession();
  }

  private backToAlbums(): void {
    this.activeTab = 'albums';
    this.enteredFromAlbum = false;
    this.photoSwipeX = 0;
    this.saveSession();
  }

  private switchTab(tab: string): void {
    if (this.activeTab === tab) return;
    if (tab === 'photos') {
      this.enteredFromAlbum = false;
      this.resetToAllIfNeeded();
      this.activeTab = 'photos';
      if (this.connected && this.assets.length === 0) this.loadAssets(true);
    } else if (tab === 'times') {
      this.enteredFromAlbum = false;
      this.resetToAllIfNeeded();
      this.activeTab = 'times';
      if (this.connected && this.assets.length === 0) this.loadAssets(true);
    } else {
      this.activeTab = 'albums';
    }
    this.searchSwipeX = 0;
    this.saveSession();
    hilog.info(DOMAIN, TAG, '[XHBR] tab switch code=%{public}s', tab);
    announceServiceStatus('已切换到' + this.tabLabel(tab));
  }

  private activeTabIndex(): number {
    if (this.activeTab === 'photos') {
      return 0;
    }
    return this.activeTab === 'times' ? 2 : 1;
  }

  private applyTabIndex(index: number): void {
    this.switchTab(index === 0 ? 'photos' : (index === 2 ? 'times' : 'albums'));
  }

  private tabLabel(tab: string): string {
    if (tab === 'photos') {
      return '照片';
    }
    return tab === 'times' ? '时刻' : '相册';
  }

  private onActiveTabChanged(): void {
    this.syncGalleryTabIndex();
  }

  private syncGalleryTabIndex(): void {
    try {
      this.galleryTabsController.changeIndex(this.activeTabIndex());
    } catch (e) {
      // The controller may not be attached until HdsTabs has rendered.
    }
  }

  private resetToAllIfNeeded(): void {
    if (this.activeAlbum === '__all__') return;
    this.activeAlbum = '__all__';
    this.assets = [];
    this.total = 0;
    this.nextOffset = 0;
    this.assetSeq = this.assetSeq + 1;
    this.loadingMore = false;
  }

  private disconnect(): void {
    this.connected = false;
    this.connecting = false;
    this.loadingMore = false;
    this.hasHistory = false;
    this.photoCount = 0;
    this.albumCount = 0;
    this.albums = [];
    this.assets = [];
    this.total = 0;
    this.nextOffset = 0;
    this.activeAlbum = '__all__';
    this.activeTab = 'albums';
    this.enteredFromAlbum = false;
    this.smartExpanded = true;
    this.appExpanded = true;
    this.showManual = false;
    this.brokenCovers = [];
    this.assetSeq = this.assetSeq + 1;
    this.closePreview();
    this.setStatus('未连接', false);
    AppStorage.setOrCreate('xhbrGalleryPaired', false);
    gallerySession.connected = false;
    gallerySession.albums = [];
    gallerySession.assets = [];
    gallerySession.total = 0;
    gallerySession.nextOffset = 0;
    gallerySession.photoCount = 0;
    gallerySession.albumCount = 0;
    gallerySession.activeAlbum = '__all__';
    gallerySession.statusText = '未连接';
    gallerySession.tab = 'albums';
    gallerySession.enteredFromAlbum = false;
    this.toast('已断开连接');
    hilog.info(DOMAIN, TAG, '[XHBR] disconnected by user');
  }

  private async copyServiceUrl(): Promise<void> {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.baseUrl());
      await pasteboard.getSystemPasteboard().setData(data);
      this.toast('服务地址已复制');
      hilog.info(DOMAIN, TAG, '[XHBR] service url copied');
    } catch (e) {
      this.toast('复制失败');
      hilog.warn(DOMAIN, TAG, '[XHBR] copy failed: %{public}s', (e as Error).message);
    }
  }

  private markCoverBroken(cover: string): void {
    if (cover.length === 0) return;
    if (this.brokenCovers.indexOf(cover) >= 0) return;
    this.brokenCovers = this.brokenCovers.concat([cover]);
  }

  private mapEnglishName(name: string): string {
    switch (name) {
      case 'Screenshots': return '截图';
      case 'Recents': return '最近项目';
      case 'Recently Saved': return '最近保存';
      case 'Live Photos': return '实况照片';
      case 'Favorites': return '个人收藏';
      case 'Videos': return '视频';
      case 'Selfies': return '自拍';
      case 'Panoramas': return '全景照片';
      case 'Hidden': return '隐藏';
      case 'Captured by Me': return '我的拍摄';
      case 'Bursts': return '连拍';
      default: return name;
    }
  }

  private displayName(album: AlbumItem): string {
    if (album.id === '__all__') return '全部照片';
    if (album.id === '__images__') return '图片';
    if (album.id === '__videos__') return '视频';
    const byName: string = this.mapEnglishName(album.name);
    if (byName.length > 0 && byName !== album.name) return byName;
    const byId: string = this.mapEnglishName(album.id);
    if (byId.length > 0 && byId !== album.id) return byId;
    return album.name;
  }

  private isSmartName(value: string): boolean {
    switch (value) {
      case 'Screenshots':
      case 'Recents':
      case 'Recently Saved':
      case 'Live Photos':
      case 'Favorites':
      case 'Videos':
      case 'Selfies':
      case 'Panoramas':
      case 'Hidden':
      case 'Captured by Me':
      case 'Bursts':
      case '截图':
      case '最近项目':
      case '最近保存':
      case '实况照片':
      case '个人收藏':
      case '视频':
      case '自拍':
      case '全景照片':
      case '隐藏':
      case '我的拍摄':
      case '连拍':
      case '图片':
        return true;
      default:
        return false;
    }
  }

  private isSmartAlbum(album: AlbumItem): boolean {
    if (album.id === '__all__' || album.id === '__images__' || album.id === '__videos__') {
      return true;
    }
    if (this.isSmartName(album.name) || this.isSmartName(album.id)) return true;
    return this.isSmartName(this.displayName(album));
  }

  // 名称去重；“最近项目”数量与“全部照片”一致时跳过
  private normalizeAlbums(raw: AlbumItem[]): AlbumItem[] {
    let allCount: number = this.photoCount;
    let rawHasAll: boolean = false;
    for (let i = 0; i < raw.length; i++) {
      if (raw[i].id === '__all__') {
        allCount = raw[i].count;
        rawHasAll = true;
      }
    }
    const out: AlbumItem[] = [];
    for (let i = 0; i < raw.length; i++) {
      const album: AlbumItem = raw[i];
      const name: string = this.displayName(album);
      if (name === '最近项目' && allCount > 0 && album.count === allCount) continue;
      let dup: boolean = false;
      for (let j = 0; j < out.length; j++) {
        if (this.displayName(out[j]) === name) {
          dup = true;
          break;
        }
      }
      if (dup) continue;
      out.push(album);
    }
    if (!rawHasAll) {
      const all: AlbumItem = { id: '__all__', name: '全部照片', count: allCount, cover: '' };
      out.unshift(all);
    }
    return out;
  }

  private topAlbums(): AlbumItem[] {
    return this.albums;
  }

  private smartAlbums(): AlbumItem[] {
    const list: AlbumItem[] = [];
    for (let i = 0; i < this.albums.length; i++) {
      if (this.isSmartAlbum(this.albums[i])) list.push(this.albums[i]);
    }
    return list;
  }

  private appAlbums(): AlbumItem[] {
    const list: AlbumItem[] = [];
    for (let i = 0; i < this.albums.length; i++) {
      if (!this.isSmartAlbum(this.albums[i])) list.push(this.albums[i]);
    }
    return list;
  }

  private albumName(): string {
    if (this.activeAlbum === '__all__') return '全部照片';
    if (this.activeAlbum === '__images__') return '图片';
    if (this.activeAlbum === '__videos__') return '视频';
    for (let i = 0; i < this.albums.length; i++) {
      if (this.albums[i].id === this.activeAlbum) return this.displayName(this.albums[i]);
    }
    return '照片';
  }

  private albumCountLabel(album: AlbumItem): string {
    const name: string = this.displayName(album);
    if (name.indexOf('视频') >= 0 || name.indexOf('录制') >= 0) {
      return album.count + ' 个';
    }
    return album.count + ' 张';
  }

  private rowStarts(count: number, columns: number): number[] {
    const rows: number[] = [];
    for (let i = 0; i < count; i += columns) {
      rows.push(i);
    }
    return rows;
  }

  private columnOffsets(count: number): number[] {
    const offsets: number[] = [];
    for (let i = 0; i < count; i++) {
      offsets.push(i);
    }
    return offsets;
  }

  private albumRowKey(list: AlbumItem[], base: number, columns: number): string {
    let key: string = 'row-' + columns + '-' + base;
    for (let i = base; i < base + columns && i < list.length; i++) {
      key = key + '-' + list[i].id;
    }
    return key;
  }

  private monthGroups(): MonthGroup[] {
    const groups: MonthGroup[] = [];
    for (let i = 0; i < this.assets.length; i++) {
      const item: AssetItem = this.assets[i];
      const d: Date = new Date(item.date);
      const year: number = d.getFullYear();
      const month: number = d.getMonth() + 1;
      const key: string = year + '-' + month;
      let found: number = -1;
      for (let j = 0; j < groups.length; j++) {
        if (groups[j].key === key) {
          found = j;
          break;
        }
      }
      if (found < 0) {
        const group: MonthGroup = { key: key, label: year + '年' + month + '月', items: [item] };
        groups.push(group);
      } else {
        groups[found].items.push(item);
      }
    }
    return groups;
  }

  private albumGridHint(): string {
    if (this.connecting) return '正在连接…';
    if (this.demoMode) return '演示内容 · 连接 iPhone 后自动切换真实照片';
    if (!this.connected) return '连接已断开，点右上角 ＋ 重新连接';
    return '暂无相册';
  }

  private updatePhotoColumns(width: number): void {
    const next: string = width >= 900
      ? '1fr 1fr 1fr 1fr 1fr'
      : (width >= 640 ? '1fr 1fr 1fr 1fr' : '1fr 1fr 1fr');
    if (next !== this.photoColumnsTemplate) {
      this.photoColumnsTemplate = next;
    }
    this.momentColumnCount = width >= 900 ? 5 : (width >= 640 ? 4 : 3);
    this.albumColumnCount = width >= 640 ? 4 : 3;
  }

  private photoHint(): string {
    if (this.connecting) return '正在连接…';
    if (this.demoMode) return '演示内容 · 连接 iPhone 后自动切换真实照片';
    if (!this.connected) return '连接已断开，返回相册后点 ＋ 重新连接';
    return '这个相册没有照片';
  }

  private openPreview(item: AssetItem, focusPrefix: string): void {
    this.previewFocusKey = focusPrefix + '-' + item.id;
    this.previewId = item.id;
    this.previewVideo = item.video;
    this.previewDur = item.dur;
    this.previewName = item.name;
    this.previewW = item.w;
    this.previewH = item.h;
    this.saveMessage = '';
    this.previewSwipeX = 0;
    this.previewScale = 1;
    this.videoLocalUri = '';
    this.videoLoading = false;
    this.previewLoading = !item.video;
    this.previewTookLong = false;
    this.startPreviewSlowTimer();
    this.showPreview = true;
    hilog.info(DOMAIN, TAG, '[XHBR] preview open id=%{public}s video=%{public}s',
      item.id, item.video ? 'true' : 'false');
    // 图片大图是通过 Image 组件内部发起的，拿不到请求钩子，
    // 所以在打开瞬间先写一次心跳，让 iPhone 进程醒着，紧接着的那次请求更容易命中。
    if (!item.video) {
      this.wake();
    }
    if (item.video) {
      this.prepareVideo(item.id);
    }
  }

  // 超过 1.2 秒还没出来，说明大概率在等 iCloud 下载，把文案切过去
  private startPreviewSlowTimer(): void {
    this.stopPreviewSlowTimer();
    this.previewSlowTimer = setTimeout(() => {
      if (this.previewLoading) {
        this.previewTookLong = true;
        hilog.info(DOMAIN, TAG, '[XHBR] preview still loading after 1.2s, likely iCloud');
      }
    }, 1200);
    // 兜底：onComplete 万一没触发也不能一直挡着图
    this.previewGuardTimer = setTimeout(() => {
      if (this.previewLoading) {
        hilog.warn(DOMAIN, TAG, '[XHBR] preview guard fired, force hide placeholder');
        this.finishPreviewLoading();
      }
    }, 20000);
  }

  private stopPreviewSlowTimer(): void {
    if (this.previewSlowTimer >= 0) {
      clearTimeout(this.previewSlowTimer);
      this.previewSlowTimer = -1;
    }
    if (this.previewGuardTimer >= 0) {
      clearTimeout(this.previewGuardTimer);
      this.previewGuardTimer = -1;
    }
  }

  private finishPreviewLoading(): void {
    this.previewLoading = false;
    this.stopPreviewSlowTimer();
  }

  // 视频先落到本地再播：鸿蒙 Video 组件对带查询参数的 http 流兼容性差，
  // 而"保存到图库"能成功说明下载链路本身没问题，所以本地播放最稳。
  private async prepareVideo(id: string): Promise<void> {
    this.videoLoading = true;
    try {
      const data: ArrayBuffer = await this.fetchBytes(this.origUrl(id));
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const path: string = ctx.cacheDir + '/play_' + Date.now() + '.' + this.saveExt();
      await this.writeFile(path, data);
      if (this.previewId !== id) return;
      this.videoLocalUri = 'file://' + path;
      hilog.info(DOMAIN, TAG, '[XHBR] video ready local=%{public}s bytes=%{public}d',
        this.videoLocalUri, data.byteLength);
    } catch (e) {
      hilog.error(DOMAIN, TAG, '[XHBR] video prepare failed: %{public}s', (e as Error).message);
      if (this.previewId === id) this.toast('视频加载失败：' + (e as Error).message);
    } finally {
      this.videoLoading = false;
    }
  }

  private closePreview(): void {
    this.videoController.stop();
    const returnFocusKey: string = this.previewFocusKey;
    this.showPreview = false;
    this.videoLocalUri = '';
    this.videoLoading = false;
    this.previewId = '';
    this.previewVideo = false;
    this.previewDur = 0;
    this.previewName = '';
    this.previewW = 0;
    this.previewH = 0;
    this.saveMessage = '';
    this.previewSwipeX = 0;
    this.previewScale = 1;
    this.sharing = false;
    this.previewFocusKey = '';
    this.previewLoading = false;
    this.previewTookLong = false;
    this.stopPreviewSlowTimer();
    if (returnFocusKey.length > 0) {
      try {
        this.getUIContext().getFocusController().requestFocus(returnFocusKey);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, '[XHBR] preview focus restore failed: %{public}s',
          (e as Error).message);
      }
    }
    hilog.info(DOMAIN, TAG, '[XHBR] preview close');
  }

  private finishPreviewSwipe(): void {
    if (this.previewSwipeX > SWIPE_CLOSE) {
      this.closePreview();
      return;
    }
    this.getUIContext().animateTo({
      duration: this.reduceMotion ? 0 : 180,
      curve: Curve.EaseOut
    }, () => {
      this.previewSwipeX = 0;
    });
  }

  private async saveCurrent(): Promise<void> {
    if (this.demoMode) {
      this.toast('演示内容不可保存');
      return;
    }
    if (this.saving || this.previewId.length === 0) return;
    this.saving = true;
    this.saveMessage = '正在保存…';
    try {
      const data: ArrayBuffer = await this.fetchBytes(this.origUrl(this.previewId));
      hilog.info(DOMAIN, TAG, '[XHBR] save fetched id=%{public}s bytes=%{public}d',
        this.previewId, data.byteLength);
      const ext: string = this.saveExt();
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const tempPath: string = ctx.cacheDir + '/xhbr_' + Date.now() + '.' + ext;
      await this.writeFile(tempPath, data);
      let saved: boolean = false;
      try {
        const helper = photoAccessHelper.getPhotoAccessHelper(ctx);
        const srcUri: string = fileUri.getUriFromPath(tempPath);
        const config: photoAccessHelper.PhotoCreationConfig = {
          title: 'XHBR_' + Date.now(),
          fileNameExtension: ext,
          photoType: this.previewVideo
            ? photoAccessHelper.PhotoType.VIDEO
            : photoAccessHelper.PhotoType.IMAGE,
          subtype: photoAccessHelper.PhotoSubtype.DEFAULT
        };
        // 普通应用拿不到 WRITE_IMAGEVIDEO，改用系统授权弹窗：用户确认后返回目标 uri，再把文件写进去
        const targets: Array<string> = await helper.showAssetsCreationDialog([srcUri], [config]);
        if (targets.length > 0 && targets[0].length > 0) {
          const src = await fs.open(tempPath, fs.OpenMode.READ_ONLY);
          const dst = await fs.open(targets[0], fs.OpenMode.WRITE_ONLY);
          try {
            await fs.copyFile(src.fd, dst.fd);
          } finally {
            await fs.close(src);
            await fs.close(dst);
          }
          saved = true;
          this.saveMessage = '已保存到系统相册';
          hilog.info(DOMAIN, TAG, '[XHBR] save to gallery uri=%{public}s', targets[0]);
        } else {
          this.saveMessage = '已取消保存';
          hilog.info(DOMAIN, TAG, '[XHBR] save dialog cancelled');
        }
      } catch (inner) {
        hilog.warn(DOMAIN, TAG, '[XHBR] save to gallery failed: %{public}s',
          (inner as Error).message);
      }
      if (!saved) {
        if (this.saveMessage !== '已取消保存') {
          this.saveMessage = '保存失败，文件已下载到 ' + tempPath;
        }
        hilog.info(DOMAIN, TAG, '[XHBR] save to sandbox path=%{public}s', tempPath);
      }
    } catch (e) {
      this.saveMessage = '保存失败：' + (e as Error).message;
      hilog.error(DOMAIN, TAG, '[XHBR] save failed: %{public}s', (e as Error).message);
    } finally {
      this.saving = false;
    }
  }

  private async shareCurrent(): Promise<void> {
    if (this.demoMode) {
      this.toast('演示内容不可分享');
      return;
    }
    if (this.sharing || this.previewId.length === 0) {
      return;
    }
    const id: string = this.previewId;
    const video: boolean = this.previewVideo;
    this.sharing = true;
    this.saveMessage = '正在准备分享…';
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      let uri: string = video ? this.videoLocalUri : '';
      if (uri.length === 0) {
        const data: ArrayBuffer = await this.fetchBytes(this.origUrl(id));
        const tempPath: string = ctx.cacheDir + '/xhbr_share_' + Date.now() + '.' + this.saveExt();
        await this.writeFile(tempPath, data);
        uri = fileUri.getUriFromPath(tempPath);
      }
      if (this.previewId !== id) {
        return;
      }
      const result: SystemShareResult = await showMediaSharePanel(
        ctx,
        this.previewName,
        uri,
        video
      );
      this.saveMessage = result.message;
      announceServiceStatus(result.message);
    } catch (e) {
      this.saveMessage = '分享准备失败，请稍后重试';
      announceServiceStatus('分享准备失败，请稍后重试');
      hilog.error(DOMAIN, TAG, '[XHBR] share prepare failed: %{public}s', (e as Error).message);
    } finally {
      this.sharing = false;
    }
  }

  private openSearch(): void {
    this.showSearch = true;
    this.searchQuery = '';
    this.searchResults = [];
    this.searchTotal = 0;
    this.searchKeyword = '';
    this.searchLoading = false;
    this.searchDone = false;
    this.searchSwipeX = 0;
    setTimeout(() => {
      try {
        this.getUIContext().getFocusController().requestFocus('gallerySearchField');
      } catch (e) {
        hilog.warn(DOMAIN, TAG, '[XHBR] search focus failed: %{public}s', (e as Error).message);
      }
    }, 120);
    hilog.info(DOMAIN, TAG, '[XHBR] search open');
  }

  private closeSearch(): void {
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    this.searchSeq = this.searchSeq + 1;
    this.showSearch = false;
    this.searchSwipeX = 0;
    this.searchQuery = '';
    this.searchResults = [];
    this.searchKeyword = '';
    this.searchLoading = false;
    this.searchDone = false;
    try {
      this.getUIContext().getFocusController().requestFocus('gallery-search-trigger');
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[XHBR] search focus restore failed: %{public}s',
        (e as Error).message);
    }
    hilog.info(DOMAIN, TAG, '[XHBR] search close');
  }

  private hasBackLayer(): boolean {
    return this.showPreview || this.showSearch || this.showManual || this.enteredFromAlbum;
  }

  private back(): void {
    if (this.showPreview) {
      this.closePreview();
      return;
    }
    if (this.showSearch) {
      this.closeSearch();
      return;
    }
    if (this.showManual) {
      this.showManual = false;
      return;
    }
    if (this.enteredFromAlbum) {
      this.backToAlbums();
    }
  }

  onBackPress(): boolean {
    if (!this.hasBackLayer()) {
      return false;
    }
    this.back();
    return true;
  }

  private onSearchChange(value: string): void {
    this.searchQuery = value;
    if (this.searchTimer >= 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = -1;
    }
    const q: string = value.trim();
    if (q.length === 0) {
      this.searchSeq = this.searchSeq + 1;
      this.searchResults = [];
      this.searchKeyword = '';
      this.searchLoading = false;
      this.searchDone = false;
      return;
    }
    this.searchTimer = setTimeout(() => {
      this.searchTimer = -1;
      this.runSearch(this.searchQuery);
    }, 300);
  }

  private recentSearches(): string[] {
    const result: string[] = [];
    if (this.searchHistoryRaw.length === 0) {
      return result;
    }
    const parts: string[] = this.searchHistoryRaw.split('|');
    for (let i: number = 0; i < parts.length && result.length < 6; i++) {
      const value: string = parts[i].trim();
      if (value.length > 0) {
        result.push(value);
      }
    }
    return result;
  }

  private recordSearch(query: string): void {
    const q: string = query.trim().split('|').join(' ');
    if (q.length === 0) {
      return;
    }
    const current: string[] = this.recentSearches();
    const next: string[] = [q];
    for (let i: number = 0; i < current.length && next.length < 6; i++) {
      if (current[i].toLowerCase() !== q.toLowerCase()) {
        next.push(current[i]);
      }
    }
    this.searchHistoryRaw = next.join('|');
  }

  private clearSearchHistory(): void {
    this.searchHistoryRaw = '';
  }

  private async runSearch(query: string): Promise<void> {
    const q: string = query.trim();
    if (q.length === 0) return;
    this.searchSeq = this.searchSeq + 1;
    const seq: number = this.searchSeq;
    this.searchLoading = true;
    this.searchDone = false;
    try {
      const text: string = await this.getText('/v1/search?t=' + encodeURIComponent(this.token.trim())
        + '&q=' + encodeURIComponent(q) + '&limit=' + SEARCH_LIMIT);
      if (seq !== this.searchSeq) return;
      const resp: SearchResp = JSON.parse(text) as SearchResp;
      if (!resp.ok) throw new Error('服务返回 ok=false');
      this.recordSearch(q);
      const list: AssetItem[] = [];
      if (resp.assets !== undefined && resp.assets !== null) {
        for (let i = 0; i < resp.assets.length; i++) {
          list.push(resp.assets[i]);
        }
      }
      this.searchResults = list;
      this.searchTotal = resp.total;
      this.searchKeyword = resp.keyword !== undefined && resp.keyword.length > 0 ? resp.keyword : q;
      hilog.info(DOMAIN, TAG, '[XHBR] search ok q=%{public}s count=%{public}d', q, list.length);
    } catch (e) {
      if (seq !== this.searchSeq) return;
      this.searchResults = [];
      this.searchKeyword = q;
      this.toast('搜索失败：' + (e as Error).message);
      hilog.error(DOMAIN, TAG, '[XHBR] search failed: %{public}s', (e as Error).message);
    } finally {
      if (seq === this.searchSeq) {
        this.searchLoading = false;
        this.searchDone = true;
      }
    }
  }

  private finishSearchSwipe(): void {
    if (this.searchSwipeX > SWIPE_CLOSE) {
      this.closeSearch();
      return;
    }
    this.getUIContext().animateTo({
      duration: this.reduceMotion ? 0 : 180,
      curve: Curve.EaseOut
    }, () => {
      this.searchSwipeX = 0;
    });
  }

  private finishPhotoSwipe(): void {
    if (this.photoSwipeX > SWIPE_CLOSE) {
      this.backToAlbums();
      return;
    }
    this.getUIContext().animateTo({
      duration: this.reduceMotion ? 0 : 180,
      curve: Curve.EaseOut
    }, () => {
      this.photoSwipeX = 0;
    });
  }

  @Builder
  headerMenu() {
    Menu() {
      MenuItem({ content: '使用说明' })
        .onClick(() => {
          AlertDialog.show({
            title: '分布式图库怎么用',
            message: '1. iPhone 打开星河桥，开启「分布式图库」并保持前台\n' +
              '2. 华为先在功能中心连接蓝牙保活\n' +
      '3. 两台设备连同一 Wi-Fi，点“扫码连接图库”扫 18080\n' +
              '4. 连接后可以浏览相册、预览、保存，也能把华为照片上传到 iPhone',
            confirm: { value: '知道了', action: () => {} }
          });
        })
      MenuItem({ content: '断开连接' })
        .onClick(() => this.disconnect())
      MenuItem({ content: '手动连接' })
        .onClick(() => { this.showManual = true; })
      MenuItem({ content: '复制服务地址' })
        .onClick(() => { this.copyServiceUrl(); })
    }
  }

  @Builder
  iCloudEntry(compact: boolean) {
    Row({ space: 6 }) {
      Image($rawfile('gallery-icons/back.svg'))
        .width(18)
        .height(18)
        .fillColor(this.palette().primary)
      if (!compact) {
        Text('返回')
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.palette().primary)
      }
    }
    .width(compact ? 40 : 66)
    .height(40)
    .justifyContent(FlexAlign.Center)
    .borderRadius(20)
    .linearGradient({ angle: 135, colors: this.secondaryButtonGradient() })
    .border({ width: 1, color: this.darkMode ? '#33FFFFFF' : '#99B7CCFF' })
    .shadow({ radius: 12, color: this.darkMode ? '#33000000' : '#1A2F6BFF', offsetY: 4 })
    .backdropBlur(10)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
    .accessibilityRole(AccessibilityRoleType.BUTTON)
    .accessibilityText('返回功能中心')
    .onClick(() => {
      this.getUIContext().getRouter().back();
    })
  }

  @Builder
  mainHeader() {
    Row() {
      Column({ space: 4 }) {
        Text(!this.connected && !this.hasHistory
          ? '分布式图库'
          : (this.activeTab === 'times' ? '时刻' : '相册'))
          .fontSize(32)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.palette().ink)
          .lineHeight(39)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Row({ space: 6 }) {
          Circle()
            .width(6)
            .height(6)
            .fill(this.connectionTone())
          Text(this.connectionLabel())
            .fontSize(12)
            .fontColor(this.palette().secondary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.galleryChangeBadge > 0) {
            Text('· ' + this.galleryChangeBadge + ' 项变更')
              .fontSize(11)
              .fontColor(resolveServiceAccent(COLOR_RED, this.darkMode))
              .maxLines(1)
          }
        }
        .alignItems(VerticalAlign.Center)
        .accessibilityText(this.connectionLabel())
      }
        .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Row({ space: 8 }) {
        this.iCloudEntry(false)
        Stack() {
          Image($rawfile('gallery-icons/search.svg'))
            .width(20)
            .height(20)
            .fillColor(this.palette().ink)
        }
        .width(40)
        .height(40)
        .borderRadius(20)
        .linearGradient({ angle: 135, colors: this.secondaryButtonGradient() })
        .border({ width: 1, color: this.darkMode ? '#33FFFFFF' : '#BFFFFFFF' })
        .shadow({ radius: 12, color: this.darkMode ? '#33000000' : '#1A2F6BFF', offsetY: 4 })
        .backdropBlur(10)
        .id('gallery-search-trigger')
        .focusable(true)
        .focusOnTouch(true)
        .accessibilityText('搜索')
        .onClick(() => this.openSearch())

        Stack() {
          Image($rawfile('gallery-icons/more.svg'))
            .width(20)
            .height(20)
            .fillColor(this.palette().ink)
        }
        .width(40)
        .height(40)
        .borderRadius(20)
        .linearGradient({ angle: 135, colors: this.secondaryButtonGradient() })
        .border({ width: 1, color: this.darkMode ? '#33FFFFFF' : '#BFFFFFFF' })
        .shadow({ radius: 12, color: this.darkMode ? '#33000000' : '#1A2F6BFF', offsetY: 4 })
        .backdropBlur(10)
        .accessibilityText('更多')
        .bindMenu(this.headerMenu)
      }
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
    .linearGradient({ angle: 135, colors: this.headerGradient() })
    .backdropBlur(18)
    .border({ width: { bottom: 1 }, color: this.darkMode ? '#26FFFFFF' : '#BFFFFFFF' })
    .shadow({ radius: 16, color: this.darkMode ? '#33000000' : '#120E2230', offsetY: 4 })
  }

  @Builder
  photoHeader() {
    Row({ space: 8 }) {
      if (this.enteredFromAlbum) {
        Stack() {
          Image($rawfile('gallery-icons/back.svg'))
            .width(18)
            .height(18)
            .fillColor(this.palette().ink)
        }
        .width(36)
        .height(36)
        .responseRegion({ x: -4, y: -4, width: 44, height: 44 })
        .borderRadius(18)
        .accessibilityRole(AccessibilityRoleType.BUTTON)
        .accessibilityText('返回相册')
        .onClick(() => this.backToAlbums())
      }
      Column({ space: 3 }) {
        Text(this.albumName())
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.palette().ink)
          .lineHeight(32)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.uploading
          ? (this.uploadProgress.length > 0 ? this.uploadProgress : '正在发送…')
          : ((this.total > 0 ? this.total : this.assets.length) +
            (this.demoMode ? ' 张 · 演示内容' : ' 张 · iPhone 星河桥')))
          .fontSize(12)
          .fontColor(this.palette().secondary)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      Row({ space: 8 }) {
        this.iCloudEntry(true)
        Text(this.uploading ? '发送中…' : '发送')
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.uploading ? this.palette().muted : this.palette().primary)
          .height(36)
          .padding({ left: 12, right: 12 })
          .textAlign(TextAlign.Center)
          .linearGradient({
            angle: 135,
            colors: [['#EFF5FF', 0], ['#DCE9FF', 0.58], ['#E8EEFF', 1]]
          })
          .border({ width: 1, color: this.darkMode ? '#33FFFFFF' : '#99B7CCFF' })
          .borderRadius(18)
          .shadow({ radius: 12, color: '#162F6BFF', offsetY: 3 })
          .opacity(this.uploading ? 0.55 : 1)
          .enabled(!this.uploading)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
          .accessibilityRole(AccessibilityRoleType.BUTTON)
          .accessibilityText(this.uploading ? '正在发送照片到 iPhone' : '发送照片到 iPhone')
          .onClick(() => {
            this.sendToIphone();
          })
        Stack() {
          Image($rawfile('gallery-icons/search.svg'))
            .width(18)
            .height(18)
            .fillColor(this.palette().ink)
        }
        .width(36)
        .height(36)
        .borderRadius(18)
        .linearGradient({ angle: 135, colors: this.secondaryButtonGradient() })
        .border({ width: 1, color: this.darkMode ? '#33FFFFFF' : '#BFFFFFFF' })
        .shadow({ radius: 12, color: this.darkMode ? '#33000000' : '#1A2F6BFF', offsetY: 3 })
        .backdropBlur(10)
        .id('gallery-photo-search-trigger')
        .accessibilityText('搜索')
        .onClick(() => this.openSearch())
      }
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height(72)
    .padding({ left: 20, right: 20, top: 8, bottom: 8 })
    .alignItems(VerticalAlign.Center)
    .linearGradient({ angle: 135, colors: this.headerGradient() })
    .backdropBlur(18)
    .border({ width: { bottom: 1 }, color: this.darkMode ? '#26FFFFFF' : '#BFFFFFFF' })
    .shadow({ radius: 16, color: this.darkMode ? '#33000000' : '#120E2230', offsetY: 4 })
  }

  @Builder
  manualFields() {
    Column({ space: 10 }) {
      TextInput({ text: $$this.ip, placeholder: 'iPhone IP，例如 192.168.43.24' })
        .width('100%')
        .height(46)
        .fontSize(14)
        .backgroundColor(this.palette().page)
        .borderRadius(12)
        .padding({ left: 12, right: 12 })
      Row({ space: 10 }) {
        TextInput({ text: $$this.port, placeholder: '端口 18080' })
          .layoutWeight(1)
          .height(46)
          .fontSize(14)
          .type(InputType.Number)
          .backgroundColor(this.palette().page)
          .borderRadius(12)
          .padding({ left: 12, right: 12 })
        TextInput({ text: $$this.token, placeholder: 'token' })
          .layoutWeight(2)
          .height(46)
          .fontSize(14)
          .backgroundColor(this.palette().page)
          .borderRadius(12)
          .padding({ left: 12, right: 12 })
      }
      .width('100%')
      Button(this.connecting ? '连接中…' : '连接')
        .width('100%')
        .height(46)
        .fontSize(15)
        .linearGradient({ angle: 135, colors: this.primaryButtonGradient() })
        .fontColor(resolveOnAccent(resolveServiceAccent(COLOR_BLUE, this.darkMode)))
        .border({ width: 1, color: this.darkMode ? '#66FFFFFF' : '#A6D6E4FF' })
        .borderRadius(23)
        .shadow({ radius: 20, color: '#442F6BFF', offsetY: 6 })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
        .enabled(!this.connecting)
        .onClick(() => this.connect(false, false))
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  connectionTile(dark: boolean, index: number) {
    Stack() {
      Image($rawfile('gallery-icons/tab-photos.svg'))
        .width(16)
        .height(16)
        .fillColor(dark ? '#B9C5CE' : this.palette().muted)
        .opacity(0.72)
    }
    .width(34)
    .height(34)
    .borderRadius(9)
    .backgroundColor(this.connectionTileColor(dark, index))
  }

  @Builder
  connectionDeviceCard(dark: boolean) {
    Column({ space: 6 }) {
      Row({ space: 3 }) {
        this.connectionTile(dark, 0)
        this.connectionTile(dark, 1)
      }
      Row({ space: 3 }) {
        this.connectionTile(dark, 2)
        this.connectionTile(dark, 3)
      }
      Blank()
      Text(dark ? '星河桥' : 'iPhone')
        .fontSize(8)
        .fontWeight(FontWeight.Medium)
        .fontColor(dark ? '#F2F6F8' : this.palette().ink)
      Row({ space: 4 }) {
        Circle()
          .width(4)
          .height(4)
          .fill(dark ? '#72D5A5' : resolveServiceAccent(COLOR_GREEN, this.darkMode))
        Text(dark ? '局域网' : '同一 Wi-Fi')
          .fontSize(7)
          .fontColor(dark ? '#B9C5CE' : this.palette().secondary)
      }
      .alignItems(VerticalAlign.Center)
    }
    .width(92)
    .height(176)
    .padding(6)
    .alignItems(HorizontalAlign.Start)
    .borderRadius(26)
    .backgroundColor(dark ? '#10212B' : this.palette().surfaceElevated)
    .border({ width: 1, color: dark ? '#243442' : this.palette().hairline })
    .shadow({ radius: 18, color: dark ? '#330E151B' : '#1A10212B', offsetY: 10 })
  }

  @Builder
  connectionScene() {
    Stack({ alignContent: Alignment.Center }) {
      HdsVisualComponent()
        .scene(
          HdsSceneType.DUAL_EDGE_FLOW_LIGHT_WITH_BACKGROUND_MASK,
          this.welcomeGlow
        )
        .width('100%')
        .height('100%')
        .opacity(this.reduceMotion ? 0 : 0.82)
        .onAppear(() => {
          try {
            this.welcomeGlow.start();
          } catch (e) {
            // Keep the static gradient when the scene is unavailable.
          }
        })
        .onDisAppear(() => {
          try {
            this.welcomeGlow.stop();
          } catch (e) {
            // Nothing to stop when the scene was never created.
          }
        })

      Row() {
        Circle()
          .width(212)
          .height(184)
          .fill(this.darkMode ? '#442F6BFF' : '#668DB8FF')
          .blur(38)
        Blank()
        Circle()
          .width(184)
          .height(164)
          .fill(this.darkMode ? '#44C4B7FF' : '#66B9A7FF')
          .blur(36)
      }
      .width('100%')
      .height('100%')
      .padding({ left: 6, right: 6 })

      Row() {
        this.connectionDeviceCard(true)
        Column({ space: 3 }) {
          Row() {}
            .width(18)
            .height(1)
            .backgroundColor(resolveServiceAccent(COLOR_BLUE, this.darkMode))
            .opacity(0.45)
          Stack() {
            Image($rawfile('gallery-icons/link.svg'))
              .width(18)
              .height(18)
              .fillColor('#FFFFFF')
          }
          .width(28)
          .height(28)
          .borderRadius(14)
          .backgroundColor(resolveServiceAccent(COLOR_BLUE, this.darkMode))
          .shadow({ radius: 12, color: '#332F6BFF', offsetY: 4 })
          Row() {}
            .width(18)
            .height(1)
            .backgroundColor(resolveServiceAccent(COLOR_BLUE, this.darkMode))
            .opacity(0.45)
        }
        .width(36)
        .alignItems(HorizontalAlign.Center)
        this.connectionDeviceCard(false)
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height(260)
    .borderRadius(28)
    .clip(true)
    .border({ width: 1, color: this.palette().hairlineStrong })
    .linearGradient({
      angle: 135,
      colors: this.connectionSceneGradient()
    })
    .shadow({ radius: 30, color: '#332F6BFF', offsetY: 10 })
  }

  @Builder
  disconnectedView() {
    Column({ space: 12 }) {
      this.connectionScene()

      Text('连接 iPhone 相册')
        .fontSize(28)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.palette().ink)
        .textAlign(TextAlign.Center)
        .width('100%')

      Column({ space: 6 }) {
        Text('1. iPhone 打开星河桥，开启「分布式图库」并保持前台')
          .fontSize(12)
          .fontColor(this.palette().secondary)
          .width('100%')
        Text('2. 华为先在功能中心连接蓝牙保活')
          .fontSize(12)
          .fontColor(this.palette().secondary)
          .width('100%')
            Text('3. 两台设备连同一 Wi-Fi，点“扫码连接图库”扫 18080')
          .fontSize(12)
          .fontColor(this.palette().secondary)
          .width('100%')
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .backgroundColor(this.darkMode ? '#14FFFFFF' : '#BFFFFFFF')
      .border({ width: 1, color: this.darkMode ? '#26FFFFFF' : '#CCE3EAF0' })
      .borderRadius(14)

      Row({ space: 6 }) {
        Circle()
          .width(6)
          .height(6)
          .fill(this.bleConnected && this.featureEnabled
            ? resolveServiceAccent(COLOR_GREEN, this.darkMode)
            : COLOR_RED)
        Text(!this.featureEnabled
          ? '请先在功能中心开启「分布式图库」'
          : (this.bleConnected ? '蓝牙底座已连接' : '请先回功能中心连接蓝牙'))
          .fontSize(11)
          .fontColor(this.bleConnected && this.featureEnabled
            ? this.palette().muted
            : resolveServiceAccent(COLOR_RED, this.darkMode))
      }
      .alignItems(VerticalAlign.Center)

      if (!this.featureEnabled) {
        Button(this.bleConnected ? '开启分布式图库' : '去连接蓝牙')
          .width('100%')
          .height(52)
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .backgroundColor(this.bleConnected
            ? resolveServiceAccent(COLOR_BLUE, this.darkMode)
            : resolveServiceAccent(COLOR_GREEN, this.darkMode))
          .borderRadius(26)
          .onClick(() => {
            if (this.bleConnected) {
              this.activateGallery();
            } else {
              router.pushUrl({ url: 'pages/DevicePage' }).catch(() => {});
            }
          })
      }

      Button() {
        Row({ space: 8 }) {
          Image($rawfile('gallery-icons/scan.svg'))
            .width(20)
            .height(20)
            .fillColor('#FFFFFF')
            Text('扫码连接图库')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
        }
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .height(52)
      .borderRadius(26)
      .linearGradient({ angle: 135, colors: this.primaryButtonGradient() })
      .border({ width: 1, color: this.darkMode ? '#66FFFFFF' : '#A6D6E4FF' })
      .shadow({ radius: 28, color: '#552F6BFF', offsetY: 10 })
      .backdropBlur(8)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
      .enabled(this.bleConnected && this.featureEnabled)
              .accessibilityText('扫码连接图库二维码')
      .onClick(() => this.scanPair())

      Button('手动输入地址')
        .width('100%')
        .height(50)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.palette().ink)
        .linearGradient({ angle: 135, colors: this.secondaryButtonGradient() })
        .border({ width: 1, color: this.darkMode ? '#33FFFFFF' : '#BFFFFFFF' })
        .borderRadius(25)
        .shadow({ radius: 18, color: this.darkMode ? '#33000000' : '#1A2F6BFF', offsetY: 6 })
        .backdropBlur(12)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
        .enabled(this.bleConnected && this.featureEnabled)
        .onClick(() => { this.showManual = true; })

      if (this.hasHistory && this.ip.trim().length > 0) {
        Row({ space: 6 }) {
          Circle()
            .width(5)
            .height(5)
            .fill(this.connectionTone())
          Text('上次连接 · ' + this.ip)
            .fontSize(11)
            .fontColor(this.palette().secondary)
        }
        .height(30)
        .padding({ left: 12, right: 12 })
        .linearGradient({
          angle: 135,
          colors: this.darkMode
            ? [['#33FFFFFF', 0], ['#1AFFFFFF', 1]]
            : [['#F7FFFFFF', 0], ['#CCEAF2FF', 1]]
        })
        .border({ width: 1, color: this.darkMode ? '#33FFFFFF' : '#BFFFFFFF' })
        .borderRadius(15)
        .backdropBlur(12)
        .alignItems(VerticalAlign.Center)
      }

      Row({ space: 6 }) {
        Image($rawfile('gallery-icons/shield.svg'))
          .width(15)
          .height(15)
          .fillColor(resolveServiceAccent(COLOR_GREEN, this.darkMode))
        Text('局域网直连 · 不经过云端')
          .fontSize(11)
          .fontColor(this.palette().muted)
      }
      .alignItems(VerticalAlign.Center)

      if (this.statusError && this.statusText.length > 0 && this.statusText !== '未连接') {
        Text(this.statusText)
          .fontSize(12)
          .fontColor(resolveServiceAccent(COLOR_RED, this.darkMode))
          .textAlign(TextAlign.Center)
          .width('100%')
      }
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: 24, right: 24, top: 8, bottom: 24 })
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  legacyDisconnectedView() {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        HdsVisualComponent()
          .scene(
            HdsSceneType.DUAL_EDGE_FLOW_LIGHT_WITH_BACKGROUND_MASK,
            this.welcomeGlow
          )
          .width('100%')
          .height('100%')
          .opacity(this.reduceMotion ? 0 : 0.62)
          .onAppear(() => {
            try {
              this.welcomeGlow.start();
            } catch (e) {
              // Keep the static gradient when the scene is unavailable.
            }
          })
          .onDisAppear(() => {
            try {
              this.welcomeGlow.stop();
            } catch (e) {
              // Nothing to stop when the scene was never created.
            }
          })

        Column() {
          Column() {
            Text('◉')
              .fontSize(26)
              .fontColor(resolveOnAccent(resolveServiceAccent(COLOR_BLUE, this.darkMode)))
          }
          .width(58)
          .height(58)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(resolveServiceAccent(COLOR_BLUE, this.darkMode))
          .borderRadius(19)
          .shadow({ radius: 14, color: '#262F6BFF', offsetY: 5 })

          Text('连接 iPhone 星河桥')
            .fontSize(23)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.palette().ink)
            .textAlign(TextAlign.Center)
            .margin({ top: 16 })

          Text('同一 Wi-Fi 下扫码连接，或手动输入地址')
            .fontSize(12)
            .fontColor(this.palette().secondary)
            .textAlign(TextAlign.Center)
            .lineHeight(19)
            .margin({ top: 6 })

            Button('扫码连接图库')
            .width(220)
            .height(48)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .backgroundColor(resolveServiceAccent(COLOR_BLUE, this.darkMode))
            .fontColor(resolveOnAccent(resolveServiceAccent(COLOR_BLUE, this.darkMode)))
            .borderRadius(24)
            .margin({ top: 22 })
            .onClick(() => this.scanPair())

          Text(this.showManual ? '收起手动连接' : '或手动输入 IP 连接')
            .fontSize(13)
            .fontColor(this.palette().secondary)
            .height(44)
            .textAlign(TextAlign.Center)
            .margin({ top: 16 })
            .accessibilityRole(AccessibilityRoleType.BUTTON)
            .accessibilityText(this.showManual ? '收起手动连接' : '手动输入 IP 连接')
            .onClick(() => { this.showManual = !this.showManual; })

          if (this.showManual) {
            Column() {
              this.manualFields()
            }
            .width('100%')
            .margin({ top: 16 })
          }

          if (this.statusText.length > 0 && this.statusText !== '未连接') {
            Text(this.statusText)
              .fontSize(12)
              .fontColor(this.statusError ? resolveServiceAccent(COLOR_RED, this.darkMode) : resolveServiceAccent(COLOR_GREEN, this.darkMode))
              .textAlign(TextAlign.Center)
              .width('100%')
              .margin({ top: 14 })
          }
        }
        .width('100%')
        .padding(22)
        .alignItems(HorizontalAlign.Center)
      }
      .width('100%')
      .linearGradient({
        angle: 135,
        colors: resolvePageGradient(this.darkMode, '#2F6BFF', '#F4F8FF')
      })
      .borderRadius(24)
      .clip(true)
      .shadow({ radius: 20, color: '#140E2230', offsetY: 6 })
    }
    .width('100%')
    .layoutWeight(1)
    .padding({ left: 24, right: 24, bottom: 24 })
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  manualSheet() {
    Stack({ alignContent: Alignment.Center }) {
      Column() {
        Row() {
          Text('手动连接')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.palette().ink)
            .layoutWeight(1)
          Text('✕')
            .fontSize(18)
            .fontColor(this.palette().secondary)
            .width(32)
            .height(32)
            .textAlign(TextAlign.Center)
            .responseRegion({ x: -6, y: -6, width: 44, height: 44 })
            .accessibilityRole(AccessibilityRoleType.BUTTON)
            .accessibilityText('关闭手动连接')
            .onClick(() => { this.showManual = false; })
        }
        .width('100%')
        .margin({ bottom: 14 })
        this.manualFields()
      }
      .width('88%')
      .padding(20)
      .linearGradient({ angle: 135, colors: this.headerGradient() })
      .borderRadius(24)
      .border({ width: 1, color: this.darkMode ? '#33FFFFFF' : '#BFFFFFFF' })
      .backdropBlur(24)
      .shadow({ radius: 28, color: this.darkMode ? '#55000000' : '#260E2230', offsetY: 10 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#33000000')
    .transition(this.reduceMotion
      ? TransitionEffect.OPACITY.animation({ duration: 0 })
      : TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut })
        .combine(TransitionEffect.scale({ x: 0.96, y: 0.96 })
          .animation({ duration: 180, curve: Curve.EaseOut })))
  }

  @Builder
  blankCell() {
    Row() {}
    .layoutWeight(1)
  }

  @Builder
  albumPlaceholder() {
    Column() {
      Stack({ alignContent: Alignment.TopStart }) {
        Row() {}
          .width(28)
          .height(24)
          .border({ width: 1.8, color: '#B7BDC6' })
          .borderRadius(5)
        Path()
          .width(18)
          .height(10)
          .commands('M2 8 L6 3.5 L9 6.5 L12 3 L16 7')
          .fill(Color.Transparent)
          .stroke('#B7BDC6')
          .strokeWidth(1.6)
          .position({ x: 5, y: 10 })
        Circle()
          .width(3)
          .height(3)
          .fill('#B7BDC6')
          .position({ x: 19, y: 5 })
      }
      .width(30)
      .height(26)
    }
    .width('100%')
    .aspectRatio(1)
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(this.palette().surfaceMuted)
    .borderRadius(16)
  }

  @Builder
  albumCell(album: AlbumItem) {
    Column() {
      if (album.cover.length > 0 && this.brokenCovers.indexOf(album.cover) < 0) {
        Image(this.thumbUrl(album.cover))
          .width('100%')
          .aspectRatio(1)
          .objectFit(ImageFit.Cover)
          .backgroundColor(this.palette().surfaceMuted)
          .borderRadius(16)
          .onError(() => this.markCoverBroken(album.cover))
      } else {
        this.albumPlaceholder()
      }
      Text(this.displayName(album))
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.palette().ink)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .margin({ top: 8 })
      Text(this.albumCountLabel(album))
        .fontSize(13)
        .fontColor(this.palette().secondary)
        .width('100%')
        .margin({ top: 3 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
    .accessibilityGroup(true)
    .accessibilityText(this.displayName(album) + '，' + this.albumCountLabel(album))
    .onClick(() => this.openAlbum(album.id))
  }

  @Builder
  albumRow(list: AlbumItem[], base: number, columns: number) {
    Row({ space: 12 }) {
      ForEach(this.columnOffsets(columns), (offset: number) => {
        if (base + offset < list.length) {
          this.albumCell(list[base + offset])
        } else {
          this.blankCell()
        }
      }, (offset: number) => (base + offset).toString())
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ bottom: 18 })
  }

  @Builder
  albumGrid(list: AlbumItem[]) {
    Column() {
      ForEach(this.rowStarts(list.length, this.albumColumnCount), (base: number) => {
        this.albumRow(list, base, this.albumColumnCount)
      }, (base: number) => this.albumRowKey(list, base, this.albumColumnCount))
    }
    .width('100%')
  }

  @Builder
  sectionHeader(title: string, expanded: boolean, smart: boolean) {
    Row() {
      Text(title)
        .fontSize(22)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.palette().ink)
      Blank()
      SymbolGlyph($r('sys.symbol.chevron_down'))
        .fontSize(18)
        .fontColor([this.palette().secondary])
        .rotate({ angle: expanded ? 180 : 0 })
        .animation({
          duration: this.reduceMotion ? 0 : 200,
          curve: Curve.EaseInOut
        })
    }
    .width('100%')
    .padding({ top: 14, bottom: 12 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      if (smart) {
        this.smartExpanded = !this.smartExpanded;
      } else {
        this.appExpanded = !this.appExpanded;
      }
    })
  }

  @Builder
  trashIcon() {
    SymbolGlyph($r('sys.symbol.trash'))
      .fontSize(20)
      .fontColor([this.palette().secondary])
  }

  @Builder
  recentDeletedRow() {
    Row() {
      Stack() {
        this.trashIcon()
      }
      .width(40)
      .height(40)
      .borderRadius(12)
      .backgroundColor(this.palette().page)
      Text('最近删除')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.palette().ink)
        .margin({ left: 12 })
        .layoutWeight(1)
      Text('64 ›')
        .fontSize(15)
        .fontColor(this.palette().secondary)
    }
    .width('100%')
    .height(84)
    .padding({ left: 14, right: 18 })
    .backgroundColor(this.palette().surfaceElevated)
    .borderRadius(20)
    .margin({ top: 18, bottom: 18 })
    .onClick(() => this.toast('需要在 iPhone 上删除'))
  }

  @Builder
  emptyBlock(text: string) {
    Text(text)
      .fontSize(14)
      .fontColor(this.palette().secondary)
      .textAlign(TextAlign.Center)
      .width('100%')
      .padding({ top: 60, bottom: 60 })
  }

  @Builder
  recentHero() {
    Stack({ alignContent: Alignment.BottomStart }) {
      if (this.assets.length >= 2) {
        Row({ space: 2 }) {
          Image(this.thumbUrl(this.assets[0].id))
            .layoutWeight(1.35)
            .height('100%')
            .objectFit(ImageFit.Cover)
            .backgroundColor(this.palette().surfaceMuted)
          Column({ space: 2 }) {
            if (this.assets.length > 1) {
              Image(this.thumbUrl(this.assets[1].id))
                .layoutWeight(1)
                .width('100%')
                .objectFit(ImageFit.Cover)
                .backgroundColor(this.palette().surfaceMuted)
            } else {
              Stack() {}
                .layoutWeight(1)
                .width('100%')
                .backgroundColor(this.palette().surfaceMuted)
            }
            if (this.assets.length > 2) {
              Image(this.thumbUrl(this.assets[2].id))
                .layoutWeight(1)
                .width('100%')
                .objectFit(ImageFit.Cover)
                .backgroundColor(this.palette().surfaceMuted)
            } else {
              Stack() {}
                .layoutWeight(1)
                .width('100%')
                .backgroundColor(this.palette().surfaceMuted)
            }
          }
          .layoutWeight(1)
          .height('100%')
        }
        .width('100%')
        .height('100%')
      } else {
        Image(this.thumbUrl(this.assets[0].id))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .backgroundColor(this.palette().surfaceMuted)
      }

      Column() {}
        .width('100%')
        .height(124)
        .linearGradient({
          angle: 180,
          colors: [['#00000000', 0], ['#000000B8', 1]]
        })

      Column({ space: 4 }) {
        Text('最近照片')
          .fontSize(20)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
        Text(this.recentHeroSubtitle())
          .fontSize(11)
          .fontColor('#D9FFFFFF')
      }
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 16, right: 16, bottom: 14 })
    }
    .width('100%')
    .height(188)
    .borderRadius(24)
    .clip(true)
    .margin({ bottom: 18 })
    .accessibilityGroup(true)
    .accessibilityText('最近照片，打开全部照片')
    .onClick(() => this.switchTab('photos'))
  }

  @Builder
  galleryChangeBanner() {
    if (this.galleryChangeBadge > 0) {
      Row({ space: 10 }) {
        SymbolGlyph($r('sys.symbol.arrow_clockwise'))
          .fontSize(17)
          .fontColor([this.palette().primary])
        Column({ space: 3 }) {
          Text('iPhone 相册已变化 · ' + this.galleryChangeBadge + ' 项')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.palette().ink)
          Text(this.galleryChangeText.length > 0
            ? this.galleryChangeText
            : 'BLE 只标记失效，不自动拉取全量内容。')
            .fontSize(11)
            .fontColor(this.palette().secondary)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button('按需刷新')
          .height(32)
          .fontSize(12)
          .fontColor(Color.White)
          .backgroundColor(this.palette().primary)
          .borderRadius(16)
          .enabled(!this.onDemandRefreshing)
          .onClick(() => this.refreshPendingGalleryChange())
      }
      .width('100%')
      .padding({ left: 14, right: 12, top: 10, bottom: 10 })
      .margin({ left: 20, right: 20, top: 8, bottom: 4 })
      .backgroundColor(this.palette().chrome)
      .borderRadius(14)
      .border({ width: 1, color: this.palette().hairline })
      .alignItems(VerticalAlign.Center)
    }
  }

  @Builder
  albumsTab() {
    Scroll() {
      Column() {
        this.galleryChangeBanner()
        if (this.assets.length > 0) {
          this.recentHero()
        }
        if (this.albums.length === 0) {
          this.emptyBlock(this.albumGridHint())
        } else {
          this.albumGrid(this.topAlbums())
          if (this.connected) {
            this.sectionHeader('智能相册', this.smartExpanded, true)
            if (this.smartExpanded) {
              this.albumGrid(this.smartAlbums())
            }
            this.sectionHeader('来自应用', this.appExpanded, false)
            if (this.appExpanded) {
              this.albumGrid(this.appAlbums())
            }
          }
        }
        if (this.connected) {
          this.recentDeletedRow()
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 12, bottom: 140 })
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }

  @Builder
  photoTile(item: AssetItem, focusPrefix: string) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Image(this.thumbUrl(item.id))
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)
        .backgroundColor(this.palette().surfaceMuted)
      if (item.video) {
        Text(this.formatDur(item.dur))
          .fontSize(11)
          .fontColor('#FFFFFF')
          .backgroundColor('#8C000000')
          .borderRadius(4)
          .padding({ left: 5, right: 5, top: 2, bottom: 2 })
          .margin(6)
      }
    }
    .width('100%')
    .height('100%')
    .clip(true)
    .accessibilityGroup(true)
    .accessibilityText(item.video ? '视频，' + item.name : '照片，' + item.name)
    .id(focusPrefix + '-' + item.id)
    .focusable(true)
    .focusOnTouch(true)
    .onClick(() => this.openPreview(item, focusPrefix))
  }

  @Builder
  loadingPill() {
    Row() {
      LoadingProgress()
        .width(16)
        .height(16)
        .color(resolveServiceAccent(COLOR_BLUE, this.darkMode))
      Text('加载中…')
        .fontSize(12)
        .fontColor(this.palette().secondary)
        .margin({ left: 6 })
    }
    .padding({ left: 12, right: 12, top: 6, bottom: 6 })
    .backgroundColor(this.palette().chrome)
    .borderRadius(14)
    .margin({ bottom: 100 })
  }

  @Builder
  photoMonthBar() {
    Row() {
      Text(this.photoMonthLabel())
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.palette().ink)
      Blank()
      Text((this.total > 0 ? this.total : this.assets.length) + ' 张')
        .fontSize(11)
        .fontColor(this.palette().secondary)
    }
    .width('100%')
    .height(36)
    .padding({ left: 20, right: 20 })
    .alignItems(VerticalAlign.Center)
  }

  @Builder
  photosTab() {
    Column() {
      this.galleryChangeBanner()
      this.photoMonthBar()
      Stack({ alignContent: Alignment.Bottom }) {
        Stack({ alignContent: Alignment.TopStart }) {
          Grid() {
            ForEach(this.assets, (item: AssetItem) => {
              GridItem() {
                this.photoTile(item, 'gallery-asset')
              }
              .aspectRatio(1)
            }, (item: AssetItem) => item.id)
          }
          .columnsTemplate(this.photoColumnsTemplate)
          .columnsGap(2)
          .rowsGap(2)
          .width('100%')
          .height('100%')
          .padding({ bottom: 96 })
          .scrollBar(BarState.Off)
          .onScrollIndex((first: number, last: number) => {
            if (last >= this.assets.length - 6) {
              this.maybeLoadMore();
            }
          })

          if (this.assets.length === 0) {
            this.emptyBlock(this.photoHint())
          }
        }
        .width('100%')
        .height('100%')
        .translate({ x: this.photoSwipeX })
        .parallelGesture(
          PanGesture({ direction: PanDirection.Right, distance: 8 })
            .onActionStart((event: GestureEvent) => {
              this.photoSwipeEdge = event.fingerList.length > 0
                && event.fingerList[0].localX <= EDGE_WIDTH;
              this.photoSwipeX = 0;
            })
            .onActionUpdate((event: GestureEvent) => {
              if (!this.photoSwipeEdge) return;
              this.photoSwipeX = Math.max(0, event.offsetX);
            })
            .onActionEnd(() => this.finishPhotoSwipe())
        )

        if (this.loadingMore) {
          this.loadingPill()
        }
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .layoutWeight(1)
  }

  @Builder
  momentTile(item: AssetItem) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Image(this.thumbUrl(item.id))
        .width('100%')
        .height('100%')
        .objectFit(ImageFit.Cover)
        .backgroundColor(this.palette().surfaceMuted)
      if (item.video) {
        Text(this.formatDur(item.dur))
          .fontSize(11)
          .fontColor('#FFFFFF')
          .backgroundColor('#8C000000')
          .borderRadius(4)
          .padding({ left: 5, right: 5, top: 2, bottom: 2 })
          .margin(5)
      }
    }
    .layoutWeight(1)
    .aspectRatio(1)
    .clip(true)
    .accessibilityGroup(true)
    .accessibilityText(item.video ? '视频，' + item.name : '照片，' + item.name)
    .id('gallery-moment-asset-' + item.id)
    .focusable(true)
    .focusOnTouch(true)
    .onClick(() => this.openPreview(item, 'gallery-moment-asset'))
  }

  @Builder
  momentRow(items: AssetItem[], base: number, columns: number) {
    Row({ space: 4 }) {
      ForEach(this.columnOffsets(columns), (offset: number) => {
        if (base + offset < items.length) {
          this.momentTile(items[base + offset])
        } else {
          this.blankCell()
        }
      }, (offset: number) => (base + offset).toString())
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ bottom: 4 })
  }

  @Builder
  momentGrid(items: AssetItem[]) {
    Column() {
      ForEach(this.rowStarts(items.length, this.momentColumnCount), (base: number) => {
        this.momentRow(items, base, this.momentColumnCount)
      }, (base: number) => 'moment-' + items.length + '-' + this.momentColumnCount + '-' + base)
    }
    .width('100%')
  }

  @Builder
  momentHero() {
    if (this.assets.length >= 3) {
      Stack({ alignContent: Alignment.BottomStart }) {
        Row({ space: 2 }) {
          Image(this.thumbUrl(this.assets[0].id))
            .layoutWeight(62)
            .height('100%')
            .objectFit(ImageFit.Cover)
            .backgroundColor(this.palette().surfaceMuted)
          Column({ space: 2 }) {
            Image(this.thumbUrl(this.assets[1].id))
              .width('100%')
              .layoutWeight(1)
              .objectFit(ImageFit.Cover)
              .backgroundColor(this.palette().surfaceMuted)
            Image(this.thumbUrl(this.assets[2].id))
              .width('100%')
              .layoutWeight(1)
              .objectFit(ImageFit.Cover)
              .backgroundColor(this.palette().surfaceMuted)
          }
          .layoutWeight(38)
          .height('100%')
        }
        .width('100%')
        .height('100%')

        Column()
          .width('100%')
          .height('52%')
          .linearGradient({ angle: 180, colors: [['#00000000', 0], ['#99000000', 1]] })

        Column({ space: 4 }) {
          Text('最近的片刻')
            .fontSize(22)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Text(this.assets.length + ' 张照片 · 记录这段时光')
            .fontSize(11)
            .fontColor('#E6FFFFFF')
        }
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 16, right: 16, bottom: 14 })
      }
      .width('100%')
      .aspectRatio(1.58)
      .borderRadius(20)
      .clip(true)
      .margin({ bottom: 4 })
      .accessibilityGroup(true)
      .accessibilityText('最近的片刻')
      .onClick(() => this.openPreview(this.assets[0], 'gallery-moment-asset'))
    }
  }

  @Builder
  momentsTab() {
    Scroll() {
      Column() {
        if (this.assets.length === 0) {
          this.emptyBlock(this.photoHint())
        }
        if (this.assets.length >= 3) {
          this.momentHero()
        }
        ForEach(this.monthGroups(), (group: MonthGroup) => {
          Column() {
            Row() {
              Text(group.label)
                .fontSize(18)
                .fontWeight(FontWeight.Bold)
                .fontColor(this.palette().ink)
              Blank()
              Text(group.items.length + ' 张')
                .fontSize(11)
                .fontColor(this.palette().secondary)
            }
              .width('100%')
              .margin({ top: 18, bottom: 10 })
              .alignItems(VerticalAlign.Center)
            this.momentGrid(group.items)
          }
          .width('100%')
        }, (group: MonthGroup) => group.key + ':' + group.items.length)

        if (this.loadingMore) {
          Row() {
            LoadingProgress()
              .width(16)
              .height(16)
              .color(resolveServiceAccent(COLOR_BLUE, this.darkMode))
            Text('加载中…')
              .fontSize(12)
              .fontColor(this.palette().secondary)
              .margin({ left: 6 })
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .margin({ top: 16 })
        }
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 4, bottom: 140 })
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .onReachEnd(() => this.maybeLoadMore())
  }

  @Builder
  previewLayer() {
    Column() {
      Row() {
        Stack() {
          Image($rawfile('gallery-icons/close.svg'))
            .width(18)
            .height(18)
            .fillColor('#FFFFFF')
        }
        .width(40)
        .height(40)
        .responseRegion({ x: -2, y: -2, width: 44, height: 44 })
        .borderRadius(20)
        .backgroundColor('#33000000')
        .border({ width: 1, color: '#2EFFFFFF' })
        .accessibilityRole(AccessibilityRoleType.BUTTON)
        .accessibilityText('关闭')
        .onClick(() => this.closePreview())
        Text(this.previewName)
          .fontSize(13)
          .fontColor('#FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .margin({ left: 12 })
        Row() {}
          .width(40)
          .height(40)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)

      Stack() {
        if (this.previewVideo) {
          if (this.videoLocalUri.length > 0) {
            Video({ src: this.videoLocalUri, controller: this.videoController })
              .width('100%')
              .height('100%')
              .objectFit(ImageFit.Contain)
              .autoPlay(true)
              .controls(true)
          } else {
            Column() {
              LoadingProgress()
                .width(40)
                .height(40)
                .color('#FFFFFF')
              Text(this.videoLoading ? '正在加载视频…' : '视频加载失败')
                .fontSize(13)
                .fontColor('#FFFFFF')
                .margin({ top: 10 })
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
          }
        } else {
          Image(this.previewUrl(this.previewId))
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .backgroundColor('#000000')
            .scale({ x: this.previewScale, y: this.previewScale })
            .onComplete(() => {
              if (this.previewLoading) {
                hilog.info(DOMAIN, TAG, '[XHBR] preview rendered, clearing placeholder');
              }
              this.finishPreviewLoading();
            })
            .onError(() => {
              this.finishPreviewLoading();
              this.toast('预览加载失败');
            })
            .gesture(
              GestureGroup(GestureMode.Parallel,
                TapGesture({ count: 2 })
                  .onAction(() => {
                    const target: number = this.previewScale > 1.01 ? 1 : 2;
                    this.getUIContext().animateTo({
                      duration: this.reduceMotion ? 0 : 220,
                      curve: Curve.EaseOut
                    }, () => {
                      this.previewScale = target;
                    });
                  }),
                PinchGesture()
                  .onActionStart(() => {
                    this.previewPinchStart = this.previewScale;
                  })
                  .onActionUpdate((event: GestureEvent) => {
                    const next: number = this.previewPinchStart * event.scale;
                    this.previewScale = next < 1 ? 1 : (next > 4 ? 4 : next);
                  })
              )
            )
        }

        // iCloud 占位：本地命中时几乎一闪而过，超过 1.2s 才换成"正在从 iCloud 加载"
        if (!this.previewVideo && this.previewLoading) {
          Column() {
            LoadingProgress()
              .width(36)
              .height(36)
              .color('#FFFFFF')
            Text(this.previewTookLong ? '正在从 iCloud 加载…' : '加载中…')
              .fontSize(14)
              .fontColor('#FFFFFF')
              .margin({ top: 12 })
            if (this.previewTookLong) {
              Text('首次查看需要从 iCloud 下载原图，请稍候')
                .fontSize(11)
                .fontColor('#9CA3AF')
                .margin({ top: 6 })
            }
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor('#000000')
        }
      }
      .width('100%')
      .layoutWeight(1)
      .clip(true)

      Column({ space: 10 }) {
        Row() {
          Text('原图 · ' + this.previewDimensions())
            .fontSize(11)
            .fontColor('#A7B3BC')
          Blank()
          Text(this.previewVideo ? '视频' : '照片')
            .fontSize(11)
            .fontColor('#A7B3BC')
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        if (!this.previewVideo) {
          Text(this.previewScale > 1.01 ? '双指缩放 · 双击还原' : '双指缩放 · 双击放大')
            .fontSize(11)
            .fontColor('#7E8C98')
            .width('100%')
            .textAlign(TextAlign.Center)
        }
        if (this.saveMessage.length > 0) {
          Text(this.saveMessage)
            .fontSize(11)
            .fontColor('#D1D5DB')
            .width('100%')
            .maxLines(2)
        }
        Row({ space: 10 }) {
          Button() {
            Row({ space: 8 }) {
              Image($rawfile('gallery-icons/save.svg'))
                .width(20)
                .height(20)
                .fillColor(resolveOnAccent(resolveServiceAccent(COLOR_BLUE, this.darkMode)))
              Text(this.saving ? '保存中…' : '保存到图库')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(resolveOnAccent(resolveServiceAccent(COLOR_BLUE, this.darkMode)))
            }
          }
          .layoutWeight(1)
          .height(52)
          .linearGradient({ angle: 135, colors: this.primaryButtonGradient() })
          .border({ width: 1, color: this.darkMode ? '#66FFFFFF' : '#A6D6E4FF' })
          .borderRadius(26)
          .shadow({ radius: 24, color: '#552F6BFF', offsetY: 8 })
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
          .enabled(!this.saving && !this.sharing)
          .accessibilityText(this.saving ? '正在保存' : '保存到图库')
          .onClick(() => this.saveCurrent())

          Button() {
            Image($rawfile('gallery-icons/share.svg'))
              .width(21)
              .height(21)
              .fillColor('#FFFFFF')
          }
          .width(52)
          .height(52)
          .linearGradient({
            angle: 135,
            colors: [['#40FFFFFF', 0], ['#14FFFFFF', 0.58], ['#0AFFFFFF', 1]]
          })
          .border({ width: 1, color: '#33FFFFFF' })
          .borderRadius(26)
          .shadow({ radius: 16, color: '#33000000', offsetY: 4 })
          .backdropBlur(12)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
          .enabled(!this.saving && !this.sharing && !this.videoLoading)
          .accessibilityText(this.sharing ? '正在准备分享内容' : '分享当前照片或视频')
          .onClick(() => this.shareCurrent())
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 20 })
      .backgroundColor('#E60E151B')
      .border({ width: 1, color: '#26FFFFFF' })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    .translate({ x: this.previewSwipeX })
    .transition(TransitionEffect.OPACITY.animation({
      duration: this.reduceMotion ? 0 : 200,
      curve: Curve.EaseOut
    }))
    .gesture(
      PanGesture({ direction: PanDirection.Right, distance: 8 })
        .onActionStart(() => {
          this.previewSwipeX = 0;
        })
        .onActionUpdate((event: GestureEvent) => {
          this.previewSwipeX = Math.max(0, event.offsetX);
        })
        .onActionEnd(() => this.finishPreviewSwipe())
    )
  }

  @Builder
  searchHistoryPanel() {
    Column({ space: 12 }) {
      Row() {
        Text('最近搜索')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.palette().ink)
        Blank()
        Text('清除')
          .fontSize(12)
          .fontColor(this.palette().secondary)
          .width(44)
          .height(44)
          .textAlign(TextAlign.Center)
          .accessibilityRole(AccessibilityRoleType.BUTTON)
          .accessibilityText('清除最近搜索')
          .onClick(() => this.clearSearchHistory())
      }
      .width('100%')

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.recentSearches(), (keyword: string) => {
          Text(keyword)
            .fontSize(12)
            .fontColor(this.palette().ink)
            .padding({ left: 12, right: 12, top: 7, bottom: 7 })
            .backgroundColor(this.palette().chrome)
            .borderRadius(16)
            .border({ width: 1, color: this.palette().hairline })
            .margin({ right: 8, bottom: 8 })
            .responseRegion({ x: 0, y: -8, width: '100%', height: 44 })
            .accessibilityRole(AccessibilityRoleType.BUTTON)
            .accessibilityText('搜索' + keyword)
            .onClick(() => {
              this.searchQuery = keyword;
              this.runSearch(keyword);
            })
        }, (keyword: string) => keyword)
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 18 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  searchIdleHint() {
    Column({ space: 7 }) {
      Text('搜索照片')
        .fontSize(18)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.palette().ink)
      Text('支持人物、地点、时间与文件名')
        .fontSize(12)
        .fontColor(this.palette().secondary)
    }
    .width('100%')
    .padding({ top: 72, left: 18, right: 18 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  searchLayer() {
    Column() {
      Row() {
        Row() {
          Text('🔍')
            .fontSize(14)
          TextInput({ text: $$this.searchQuery, placeholder: '搜索照片' })
            .id('gallerySearchField')
            .defaultFocus(true)
            .layoutWeight(1)
            .height(40)
            .fontSize(15)
            .backgroundColor(Color.Transparent)
            .padding({ left: 6, right: 6 })
            .onChange((value: string) => this.onSearchChange(value))
        }
        .layoutWeight(1)
        .height(40)
        .backgroundColor(this.palette().chrome)
        .borderRadius(20)
        .border({ width: 1, color: this.palette().hairline })
        .padding({ left: 14, right: 8 })
        .alignItems(VerticalAlign.Center)

        Text('取消')
          .fontSize(15)
          .fontColor(resolveServiceAccent(COLOR_BLUE, this.darkMode))
          .width(44)
          .height(36)
          .textAlign(TextAlign.Center)
          .responseRegion({ x: 0, y: -4, width: 44, height: 44 })
          .accessibilityRole(AccessibilityRoleType.BUTTON)
          .accessibilityText('取消搜索')
          .margin({ left: 14 })
          .onClick(() => this.closeSearch())
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 10 })
      .alignItems(VerticalAlign.Center)
      .linearGradient({ angle: 135, colors: this.headerGradient() })
      .backdropBlur(18)
      .border({ width: { bottom: 1 }, color: this.darkMode ? '#26FFFFFF' : '#BFFFFFFF' })

      Stack({ alignContent: Alignment.TopStart }) {
        if (this.searchLoading) {
          Row() {
            LoadingProgress()
              .width(18)
              .height(18)
              .color(resolveServiceAccent(COLOR_BLUE, this.darkMode))
            Text('搜索中…')
              .fontSize(13)
              .fontColor(this.palette().secondary)
              .margin({ left: 8 })
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .margin({ top: 60 })
        } else if (this.searchDone && this.searchResults.length === 0) {
          Column({ space: 12 }) {
            Text('没有找到包含「' + this.searchKeyword + '」的照片')
              .fontSize(14)
              .fontColor(this.palette().secondary)
              .textAlign(TextAlign.Center)
            Button('清除搜索')
              .height(44)
              .fontSize(12)
              .fontColor(resolveServiceAccent(COLOR_BLUE, this.darkMode))
              .backgroundColor(this.palette().chrome)
              .border({ width: 1, color: this.palette().hairline })
              .borderRadius(17)
              .onClick(() => {
                this.searchQuery = '';
                this.searchResults = [];
                this.searchKeyword = '';
                this.searchDone = false;
              })
          }
          .width('100%')
          .padding({ top: 70, left: 24, right: 24 })
          .alignItems(HorizontalAlign.Center)
        } else if (this.searchQuery.trim().length === 0 && this.recentSearches().length > 0) {
          this.searchHistoryPanel()
        } else if (this.searchQuery.trim().length === 0) {
          this.searchIdleHint()
        } else {
          Column() {
            Row() {
              Text(this.searchKeyword.length > 0 ? '「' + this.searchKeyword + '」的结果' : '搜索结果')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.palette().ink)
              Blank()
              Text(this.searchResults.length + ' 张')
                .fontSize(12)
                .fontColor(this.palette().secondary)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 12, bottom: 8 })

            Grid() {
              ForEach(this.searchResults, (item: AssetItem) => {
                GridItem() {
                  this.photoTile(item, 'gallery-search-asset')
                }
                .aspectRatio(1)
              }, (item: AssetItem) => item.id)
            }
            .columnsTemplate(this.photoColumnsTemplate)
            .columnsGap(3)
            .rowsGap(3)
            .width('100%')
            .layoutWeight(1)
            .padding({ bottom: 20 })
            .scrollBar(BarState.Off)
          }
          .width('100%')
          .height('100%')
        }
      }
      .width('100%')
      .layoutWeight(1)
      .parallelGesture(
        PanGesture({ direction: PanDirection.Right, distance: 10 })
          .onActionStart(() => {
            this.searchSwipeX = 0;
          })
          .onActionUpdate((event: GestureEvent) => {
            this.searchSwipeX = Math.max(0, event.offsetX);
          })
          .onActionEnd(() => this.finishSearchSwipe())
      )
    }
    .width('100%')
    .height('100%')
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      this.updatePhotoColumns(Number(newArea.width));
    })
    .backgroundColor(this.palette().page)
    .linearGradient({
      angle: 180,
      colors: resolvePageGradient(this.darkMode, '#2F6BFF', '#E8EDF7')
    })
    .translate({ x: this.searchSwipeX })
    .transition(this.reduceMotion
      ? TransitionEffect.OPACITY.animation({ duration: 0 })
      : TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut })
        .combine(TransitionEffect.translate({ y: -6 })
          .animation({ duration: 180, curve: Curve.EaseOut })))
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (!this.connected && !this.hasHistory) {
        Column() {
          this.mainHeader()
          this.disconnectedView()
        }
        .width('100%')
        .height('100%')
      } else {
        HdsTabs({
          barPosition: BarPosition.End,
          index: this.activeTabIndex(),
          controller: this.galleryTabsController
        }) {
          TabContent() {
            Column() {
              this.photoHeader()
              this.photosTab()
            }
            .width('100%')
            .height('100%')
          }
          .tabBar(this.galleryTabBar($r('sys.symbol.picture_2'), $r('sys.symbol.picture_2_fill'), '照片'))

          TabContent() {
            Column() {
              this.mainHeader()
              this.albumsTab()
            }
            .width('100%')
            .height('100%')
          }
          .tabBar(this.galleryTabBar($r('sys.symbol.square_grid_2x2'), $r('sys.symbol.square_grid_2x2'), '相册'))

          TabContent() {
            Column() {
              this.mainHeader()
              this.momentsTab()
            }
            .width('100%')
            .height('100%')
          }
          .tabBar(this.galleryTabBar($r('sys.symbol.clock'), $r('sys.symbol.clock_fill'), '时刻'))
        }
        .barOverlap(true)
        .barPosition(BarPosition.End)
        .vertical(false)
        .animationDuration(this.reduceMotion ? 0 : 220)
        .onChange((index: number) => {
          this.applyTabIndex(index);
        })
        .onAppear(() => {
          this.syncGalleryTabIndex();
        })
        .barFloatingStyle({
          barWidth: {
            smallWidth: 260,
            mediumWidth: 300,
            largeWidth: 340
          },
          barBottomMargin: 14,
          gradientMask: {
            maskColor: this.tabBarMaskTint(),
            maskHeight: 96
          },
          systemMaterialEffect: {
            materialType: hdsMaterial.MaterialType.IMMERSIVE,
            materialLevel: hdsMaterial.MaterialLevel.EXQUISITE
          }
        })
        .width('100%')
        .height('100%')
      }
      if (this.showSearch) {
        this.searchLayer()
      }
      if (this.showPreview) {
        this.previewLayer()
      }
      if (this.showManual) {
        this.manualSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.palette().page)
    .linearGradient({
      angle: 180,
      colors: resolvePageGradient(this.darkMode, '#2F6BFF', '#E8EDF7')
    })
  }
}
