import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { http } from '@kit.NetworkKit';
import { BleLinkService, IphoneEndpointConfig } from './BleLinkService';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  CONTINUITY_DEFAULT_TTL_MS,
  CONTINUITY_SCHEMA_VERSION,
  ContinuityInboxResponse,
  ContinuityItem,
  ContinuityRecordV1,
  ContinuitySource,
  ContinuityViewState,
  ContinuityWireEvent,
  continuityCursorOf,
  continuityNumber,
  continuityRecordFromWire,
  extractBilibiliVideoId,
  isContinuityExpired
} from './ContinuityRecord';
import {
  RouteContentKind,
  RouteDecision,
  RouteKind,
  RouteLegacyRecord,
  SharedItem,
  SharedItemKind,
  routeContent
} from './ContentRouter';
import {
  ContentActionConfig,
  ContentActionResult,
  ContentActionOutcome,
  ContentActionService,
  ContentActionState
} from './ContentActions';
import { ContinuityNotifier } from './continuity/ContinuityNotifier';
import {
  ContinuityDirectServer,
  ContinuityPushReply
} from './continuity/ContinuityDirectServer';
import {
  HuaweiContinuityStore,
  HuaweiPushedContent,
  HuaweiShareEntry
} from './continuity/HuaweiContinuityStore';
import { getLanAddress, LanAddressInfo } from './continuity/LanAddress';
import {
  BilibiliProgressService,
  applyResumePosition
} from './BilibiliProgressService';

const DOMAIN: number = 0x0007;
const TAG: string = 'XHBR-CONTINUITY';
const PREF_NAME: string = 'clipboard_sync';
const KEY_BASE: string = 'clipboardRelayBase';
const KEY_TOKEN: string = 'clipboardRelayToken';
const KEY_DEVICE: string = 'clipboardDeviceId';
const KEY_ENABLED: string = 'clipboardEnabled';
const KEY_DIRECT_HOST: string = 'clipboardDirectHost';
const KEY_DIRECT_PORT: string = 'clipboardDirectPort';
const KEY_DIRECT_TOKEN: string = 'clipboardDirectToken';
const KEY_DIRECT_CURSOR: string = 'continuityDirectCursor';
const KEY_DIRECT_EPOCH: string = 'continuityDirectEpoch';
const KEY_RELAY_CURSOR: string = 'continuityRelayCursor';
const KEY_RELAY_EPOCH: string = 'continuityRelayEpoch';
const KEY_CONSUMED_IDS: string = 'continuityConsumedIds';
const KEY_NOTIFIED_IDS: string = 'continuityNotifiedIds';
const KEY_DIRECT_RECORD: string = 'continuityDirectRecord';
const POLL_READY_MS: number = 12000;
const POLL_BACKGROUND_MS: number = 15000;
const POLL_FAST_EMPTY_GUARD_MS: number = 8000;
const POLL_RETRY_MIN_MS: number = 5000;
const POLL_RETRY_MAX_MS: number = 60000;
const RELAY_WAIT_SECONDS: number = 20;
const RELAY_WAIT_READ_TIMEOUT_MS: number = 26000;
const SUCCESS_VISIBLE_MS: number = 45000;
const MAX_CONSUMED_IDS: number = 64;
const MAX_PUSH_FILE_BYTES: number = 64 * 1024 * 1024;
// Pasteboard has no public TTL. The app tracks validity and never auto-fills.
const OTP_TTL_MS: number = 120000;

function ipv4Parts(ip: string): number[] {
  const parts: string[] = ip.trim().split('.');
  if (parts.length !== 4) return [];
  const parsed: number[] = [];
  for (const part of parts) {
    const value: number = Number(part);
    if (!Number.isFinite(value) || value < 0 || value > 255) return [];
    parsed.push(value);
  }
  return parsed;
}

/**
 * Best-effort LAN check used for the status hint only. A routed campus network
 * can still work across subnets, so a mismatch is a warning, not a hard gate.
 */
function sameLanSubnet(local: string, remote: string): boolean {
  const a: number[] = ipv4Parts(local);
  const b: number[] = ipv4Parts(remote);
  if (a.length !== 4 || b.length !== 4) return false;
  if (a[0] !== b[0] || a[1] !== b[1]) return false;
  const wide: boolean = a[0] === 10 ||
    (a[0] === 100 && a[1] >= 64 && a[1] <= 127) ||
    (a[0] === 172 && a[1] >= 16 && a[1] <= 31);
  if (wide) {
    return Math.abs(a[2] - b[2]) <= 1;
  }
  return a[2] === b[2];
}

interface ContinuityConfig {
  enabled: boolean;
  directHost: string;
  directPort: number;
  directToken: string;
  baseURL: string;
  token: string;
  deviceId: string;
}

interface SourceFetchResult {
  source: ContinuitySource;
  configured: boolean;
  ok: boolean;
  items: ContinuityItem[];
  expired: ContinuityItem[];
  errorKind: string;
  error: string;
  rawEventCount: number;
}

interface ContinuityAckBody {
  deviceId: string;
  epoch: number;
  eventId: string;
}

function normalizeBaseURL(value: string): string {
  let result: string = value.trim();
  while (result.endsWith('/')) result = result.substring(0, result.length - 1);
  return result;
}

function emptySource(
  source: ContinuitySource,
  configured: boolean,
  errorKind: string,
  error: string
): SourceFetchResult {
  return {
    source,
    configured,
    ok: false,
    items: [],
    expired: [],
    errorKind,
    error,
    rawEventCount: 0
  };
}

/**
 * Receives lightweight continuation records produced by the iPhone share flow.
 * It never reads Bilibili pages, playback state, cookies, or account data.
 */
export class ContinuityService {
  private static instance: ContinuityService = new ContinuityService();

  static get shared(): ContinuityService {
    return ContinuityService.instance;
  }

  state: ContinuityViewState = ContinuityViewState.IDLE;
  status: string = '尚未读取接续';
  record: ContinuityRecordV1 | null = null;
  source: ContinuitySource = ContinuitySource.NONE;
  lastError: string = '';
  lastUpdatedAt: number = 0;
  // Last observed LAN (Wi-Fi HTTP) result, surfaced so the phone can show
  // whether it actually reached the iPhone bridge, separate from BLE state.
  directReachable: boolean = false;
  lastDirectAt: number = 0;
  lastDirectError: string = '';
  p2pConnected: boolean = false;
  p2pStatus: string = '等待 iPhone 地址';
  p2pTarget: string = '';
  p2pPeerIP: string = '';
  p2pLocalIP: string = '';
  p2pVpnWarning: boolean = false;
  p2pSubnetMismatch: boolean = false;
  p2pHint: string = '';
  loading: boolean = false;
  opening: boolean = false;
  ackPending: boolean = false;
  ackConfirmed: boolean = false;
  decision: RouteDecision | null = null;
  actionState: ContentActionState = ContentActionState.READY;
  actionMessage: string = '';
  resumeLabel: string = '';
  otpExpiresAt: number = 0;
  downloadedPath: string = '';
  downloadedUri: string = '';
  downloadedName: string = '';
  downloadedMime: string = '';

  private context: common.UIAbilityContext | null = null;
  private actions: ContentActionService = ContentActionService.shared;
  private config: ContinuityConfig = {
    enabled: false,
    directHost: '',
    directPort: 18081,
    directToken: '',
    baseURL: '',
    token: '',
    deviceId: 'huawei-demo'
  };
  private directCursor: number = 0;
  private directEpoch: number = 0;
  private p2pProbeInFlight: boolean = false;
  private lastP2PProbeAt: number = 0;
  private relayCursor: number = 0;
  private relayEpoch: number = 0;
  private relayEpochReady: boolean = false;
  private consumedIds: string[] = [];
  private resumeResolvedIds: string[] = [];
  private pushedRecord: ContinuityRecordV1 | null = null;
  private persistedDirectRecord: ContinuityRecordV1 | null = null;
  private notifiedIds: string[] = [];
  private active: boolean = false;
  private backgrounded: boolean = false;
  private inFlight: boolean = false;
  private bootstrapPromise: Promise<void> | null = null;
  private timer: number = -1;
  private relayFastEmpty: boolean = false;
  private relayLongPollIdle: boolean = false;
  private lastEndpointRefreshAt: number = 0;
  private endpointListenerInstalled: boolean = false;
  private activeRequests: http.HttpRequest[] = [];
  private retryDelayMs: number = POLL_READY_MS;
  private successAt: number = 0;
  private lastSuccessTitle: string = '';
  private lastSuccessRecord: ContinuityRecordV1 | null = null;
  private lastSuccessSource: ContinuitySource = ContinuitySource.NONE;
  private lastSuccessActionState: ContentActionState = ContentActionState.SUCCESS;
  private pendingRoute: RouteKind = RouteKind.UNSUPPORTED;

  private constructor() {
  }

  async bootstrap(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    BilibiliProgressService.shared.init(context);
    // The endpoint listener is application-scoped: BLE address exchange must
    // keep the P2P card current even when continuity polling is not enabled.
    if (!this.endpointListenerInstalled) {
      this.endpointListenerInstalled = true;
      BleLinkService.shared.setEndpointListener(
        (config: IphoneEndpointConfig): void => {
          this.applyIphoneEndpoint(config).catch((error: Error) => {
            hilog.warn(DOMAIN, TAG, 'apply endpoint failed: %{public}s',
              error.message);
          });
        }
      );
    }
    BleLinkService.shared.setContinuityReadyListener((): void => {
      if (this.active) {
        this.refreshNow(true).catch((error: Error) => {
          hilog.warn(DOMAIN, TAG, 'ready refresh failed: %{public}s',
            error.message);
        });
      } else {
        this.probeDirectEndpoint().catch((error: Error) => {
          hilog.warn(DOMAIN, TAG, 'ready probe failed: %{public}s',
            error.message);
        });
      }
    });
    if (this.bootstrapPromise === null) {
      this.bootstrapPromise = this.loadBootstrapState();
    }
    await this.bootstrapPromise;
  }

  async start(
    context: common.UIAbilityContext,
    foreground: boolean = true
  ): Promise<void> {
    await this.bootstrap(context);
    await HuaweiContinuityStore.shared.attach(context);
    this.record = this.persistedDirectRecord;
    if (this.record === null) {
      const queued: HuaweiShareEntry[] =
        HuaweiContinuityStore.shared.queued().filter(
          (entry: HuaweiShareEntry): boolean =>
            entry.direction !== 'outbound'
        );
      if (queued.length > 0) {
        this.record = this.recordFromEntry(queued[queued.length - 1]);
      }
    }
    this.source = this.record !== null
      ? ContinuitySource.DIRECT
      : ContinuitySource.NONE;
    await this.updateLocalNetworkInfo();
    ContinuityDirectServer.shared.setHandler(
      (body: string): Promise<ContinuityPushReply> =>
        this.handleDirectPush(body)
    );
    const listening: boolean = await ContinuityDirectServer.shared.start();
    if (!listening) {
      this.state = ContinuityViewState.ERROR;
      this.status = '接续接收端启动失败';
      this.lastError = ContinuityDirectServer.shared.lastError;
      throw new Error(this.lastError);
    }
    this.active = true;
    this.backgrounded = !foreground;
    this.state = this.record !== null
      ? ContinuityViewState.READY
      : ContinuityViewState.EMPTY;
    this.status = this.record !== null
      ? '已收到 iPhone 推送的接续'
      : '正在监听 iPhone 推送 · 18081';
    this.lastError = '';
    await this.reloadConfig();
    await ContinuityNotifier.shared.requestPermission(context);
    await this.probeDirectEndpoint();
    if (this.record !== null) {
      this.prepareAction(this.record);
    }
    if (this.active) this.scheduleNext(POLL_READY_MS);
  }

  stop(): void {
    this.active = false;
    this.backgrounded = false;
    this.clearTimer();
    this.cancelActiveRequest();
    ContinuityDirectServer.shared.stop().catch((error: Error) => {
      hilog.warn(DOMAIN, TAG, 'stop continuity receiver failed: %{public}s',
        error.message);
    });
    this.record = null;
    this.source = ContinuitySource.NONE;
    this.clearActionState();
    this.state = ContinuityViewState.IDLE;
    this.status = '接续已停止';
  }

  isRunning(): boolean {
    return this.active && ContinuityDirectServer.shared.running;
  }

  private async applyIphoneEndpoint(
    config: IphoneEndpointConfig
  ): Promise<void> {
    this.config.directHost = config.ip;
    this.config.directPort = config.continuityPort;
    this.config.directToken = config.token;
    this.p2pPeerIP = config.ip;
    this.p2pStatus = this.p2pConnected
      ? 'Wi-Fi P2P 已连接'
      : '已发现 iPhone，等待推送到华为 18081';
    await this.updateLocalNetworkInfo();
    hilog.info(DOMAIN, TAG,
      'endpoint applied ip=%{public}s port=%{public}d',
      config.ip, config.continuityPort);
    if (this.active) {
      await this.probeDirectEndpoint();
    }
  }

  /**
   * Lightweight reachability probe for the P2P status card. It does not touch
   * the continuity record state, so it is safe before the feature is enabled.
   */
  async probeDirectEndpoint(): Promise<boolean> {
    if (!ContinuityDirectServer.shared.running) {
      this.p2pConnected = false;
      this.directReachable = false;
      this.p2pStatus = '接续接收端未监听';
      this.lastDirectError = '18081 未启动';
      return false;
    }
    const inboundOk: boolean =
      ContinuityDirectServer.shared.recentInbound(2 * 60 * 1000);
    let lanOk: boolean = false;
    if (inboundOk) {
      lanOk = true;
    } else if (!this.p2pProbeInFlight &&
      Date.now() - this.lastP2PProbeAt >= 5000) {
      lanOk = await this.probeIphoneLan();
    } else if (this.p2pConnected) {
      // Keep the last green state during the probe throttle window.
      lanOk = true;
    }
    this.directReachable = inboundOk || lanOk;
    this.p2pConnected = inboundOk || lanOk;
    if (this.p2pConnected) {
      this.p2pStatus = 'Wi-Fi P2P 已连接';
      this.p2pHint = '';
      this.lastDirectError = '';
    } else {
      this.p2pStatus = 'Wi-Fi P2P 未连接';
      this.lastDirectError =
        ContinuityDirectServer.shared.lastInboundError.length > 0
          ? ContinuityDirectServer.shared.lastInboundError
          : '尚未收到 iPhone 到 18081 的推送或探测';
      this.updateP2PHint();
    }
    this.lastDirectAt = Date.now();
    hilog.info(DOMAIN, TAG,
      'inbound probe ok=%{public}s source=%{public}s peer=%{public}s local=%{public}s port=18081',
      this.p2pConnected ? 'true' : 'false',
      inboundOk ? 'inbound' : 'lan',
      this.p2pPeerIP, this.p2pLocalIP);
    return this.p2pConnected;
  }

  /**
   * A recent inbound push proves the iPhone -> Huawei direction. Before the
   * first push, actively ask the iPhone bridge for its inbox so the P2P card
   * reflects real LAN reachability instead of staying red until someone shares.
   */
  private async probeIphoneLan(): Promise<boolean> {
    const host: string = this.config.directHost.trim();
    const token: string = this.config.directToken.trim();
    if (host.length === 0 || token.length === 0) return false;
    this.lastP2PProbeAt = Date.now();
    this.p2pProbeInFlight = true;
    try {
      const url: string =
        `http://${host}:18081/v1/continuity/inbox` +
        `?t=${encodeURIComponent(token)}&after=0`;
      await this.request(
        http.RequestMethod.GET,
        url,
        '',
        undefined,
        1800
      );
      return true;
    } catch (error) {
      this.lastDirectError = this.errorMessage(error);
      return false;
    } finally {
      this.p2pProbeInFlight = false;
    }
  }

  async updateLocalNetworkInfo(): Promise<LanAddressInfo> {
    const peerIP: string = this.config.directHost.trim().length > 0
      ? this.config.directHost.trim()
      : this.p2pPeerIP;
    const lan: LanAddressInfo = await getLanAddress(peerIP);
    this.p2pLocalIP = lan.ip;
    this.p2pPeerIP = peerIP;
    this.p2pTarget = lan.ip.length > 0
      ? `http://${lan.ip}:18081`
      : '未找到 wlan 地址';
    this.p2pVpnWarning = lan.vpnActive;
    this.updateP2PHint();
    return lan;
  }

  private updateP2PHint(): void {
    if (this.p2pConnected) {
      this.p2pHint = '';
      this.p2pSubnetMismatch = false;
      return;
    }
    const remote: string = this.config.directHost.trim();
    this.p2pSubnetMismatch = remote.length > 0 &&
      this.p2pLocalIP.length > 0 &&
      !sameLanSubnet(this.p2pLocalIP, remote);
    if (this.p2pVpnWarning) {
      this.p2pHint = '检测到 VPN/虚拟网卡，可能阻断局域网；请关闭 VPN 后重试';
    } else if (this.p2pSubnetMismatch) {
      this.p2pHint =
        `iPhone 在 ${remote}，华为在 ${this.p2pLocalIP}，不在同一网段；` +
        '请连接同一 Wi-Fi 或同一热点';
    } else if (this.lastDirectError.length > 0) {
      this.p2pHint = this.active
        ? `18081 已监听，但还没有 iPhone 推送/探测：${this.lastDirectError}`
        : '打开接续后，华为会监听 18081；iPhone 分享时会直接推送';
    } else {
      this.p2pHint = '确认 iPhone 与华为在同一 Wi-Fi，然后分享一次内容完成探测';
    }
  }

  async refreshP2P(): Promise<boolean> {
    // Manual "rediscover" forces a fresh GATT read even if the throttle says
    // the last attempt was recent.
    this.lastEndpointRefreshAt = 0;
    await BleLinkService.shared.refreshIphoneEndpoint();
    await this.reloadConfig();
    await this.updateLocalNetworkInfo();
    await BleLinkService.shared.republishHuaweiEndpoint();
    this.retryDelayMs = POLL_READY_MS;
    await this.probeDirectEndpoint();
    return this.p2pConnected;
  }

  /**
   * Wi-Fi can change while BLE stays connected. Re-read the iPhone endpoint
   * after a network change or failed push without requiring a QR rescan.
   */
  private async refreshEndpointIfStale(): Promise<void> {
    const now: number = Date.now();
    if (now - this.lastEndpointRefreshAt < 8000) return;
    this.lastEndpointRefreshAt = now;
    try {
      await BleLinkService.shared.refreshIphoneEndpoint();
      await this.reloadConfig();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'endpoint refresh failed: %{public}s',
        this.errorMessage(error));
    }
  }

  private async loadBootstrapState(): Promise<void> {
    this.config = await this.loadConfig();
    this.directCursor = await this.loadNumber(KEY_DIRECT_CURSOR, 0);
    this.directEpoch = await this.loadNumber(KEY_DIRECT_EPOCH, 0);
    this.relayCursor = await this.loadNumber(KEY_RELAY_CURSOR, 0);
    this.relayEpoch = await this.loadNumber(KEY_RELAY_EPOCH, 0);
    this.consumedIds = await this.loadConsumedIds();
    this.notifiedIds = await this.loadNotifiedIds();
    this.persistedDirectRecord = await this.loadPersistedDirectRecord();
    if (this.config.directHost.trim().length > 0) {
      this.p2pPeerIP = this.config.directHost.trim();
      this.p2pStatus = '已发现 iPhone，等待推送到华为 18081';
    }
  }

  /** Foreground entry point. Background keeps the same timer on a slower cadence. */
  async resume(): Promise<void> {
    const wasBackgrounded: boolean = this.backgrounded;
    this.active = true;
    this.backgrounded = false;
    if (!ContinuityDirectServer.shared.running && this.context !== null) {
      ContinuityDirectServer.shared.setHandler(
        (body: string): Promise<ContinuityPushReply> =>
          this.handleDirectPush(body)
      );
      const listening: boolean = await ContinuityDirectServer.shared.start();
      if (!listening) {
        this.state = ContinuityViewState.ERROR;
        this.status = '接续接收端启动失败';
        this.lastError = ContinuityDirectServer.shared.lastError;
        return;
      }
    }
    if (this.bootstrapPromise !== null) await this.bootstrapPromise;
    if (wasBackgrounded && this.inFlight) {
      this.cancelActiveRequest();
      await this.waitForFetchIdle(2000);
    }
    await this.reloadConfig();
    await this.refreshNow(false);
  }

  /** Background entry point. Do not cancel the active poll or BLE task. */
  pause(): void {
    this.backgrounded = true;
    if (this.active && this.timer === -1 && !this.inFlight) {
      this.scheduleNext(POLL_BACKGROUND_MS);
    }
  }

  /** Called when the user explicitly stops the clipboard connection. */
  suspend(): void {
    this.active = false;
    this.backgrounded = false;
    this.clearTimer();
    this.cancelActiveRequest();
    this.record = null;
    this.source = ContinuitySource.NONE;
    this.clearActionState();
    this.state = ContinuityViewState.IDLE;
    this.status = '剪贴板连接尚未开启';
  }

  async reloadConfig(): Promise<void> {
    this.config = await this.loadConfig();
  }

  async refreshNow(manual: boolean = false): Promise<void> {
    if (this.inFlight || this.opening) return;
    this.inFlight = true;
    this.clearTimer();
    this.loading = true;
    if (manual) this.lastError = '';
    if (this.record === null) {
      this.state = ContinuityViewState.LOADING;
      this.status = '正在读取接续记录';
    }
    try {
      await this.reloadConfig();
      if (!this.contextConfigured()) {
        this.state = ContinuityViewState.IDLE;
        this.status = '剪贴板连接尚未开启';
        this.record = null;
        this.source = ContinuitySource.NONE;
        this.clearActionState();
        this.retryDelayMs = POLL_READY_MS;
        return;
      }
      await this.runFetchCycle();
    } catch (error) {
      this.state = ContinuityViewState.ERROR;
      this.status = '接续服务异常';
      this.lastError = this.errorMessage(error);
      this.retryDelayMs = this.nextRetryDelay();
      hilog.error(DOMAIN, TAG, 'refresh failed: %{public}s', this.lastError);
    } finally {
      this.loading = false;
      this.inFlight = false;
      this.lastUpdatedAt = Date.now();
      if (this.active) this.scheduleNext(this.retryDelayMs);
    }
  }

  /**
   * Resolve a notification target from persisted storage instead of relying on
   * the live cursor. The local push queue and relay are checked so a cold
   * start can still open the requested record.
   */
  async openById(id: string, autoOpen: boolean = false): Promise<boolean> {
    const wantedId: string = id.trim();
    if (wantedId.length === 0 || this.context === null || this.opening) {
      return false;
    }
    this.opening = true;
    this.loading = true;
    this.clearTimer();
    this.state = ContinuityViewState.LOADING;
    this.status = '正在定位通知内容';
    this.cancelActiveRequest();
    await this.waitForFetchIdle(5000);

    let ready: boolean = false;
    try {
      await this.bootstrap(this.context);
      await this.reloadConfig();
      const item: ContinuityItem | null = await this.locateRecord(wantedId);
      if (item === null) {
        this.state = ContinuityViewState.EMPTY;
        this.status = '没有找到该接续，可能已过期或已处理';
        this.actionMessage = this.status;
        this.lastError = '';
        return false;
      }

      this.record = item.record;
      this.source = item.source;
      await this.enrichRecordPosition(item.record);
      this.prepareAction(item.record);
      if (isContinuityExpired(item.record, Date.now())) {
        this.actionState = ContentActionState.EXPIRED;
        this.actionMessage = '接续已过期，请重新分享';
        this.state = ContinuityViewState.EXPIRED;
        this.status = this.actionMessage;
        return false;
      }
      if (this.recordAlreadyHandled(item.record.id)) {
        this.actionState = ContentActionState.SUCCESS;
        this.actionMessage = '该接续已处理';
        this.state = ContinuityViewState.SUCCESS;
        this.status = this.actionMessage;
        return false;
      }

      this.ackConfirmed = false;
      this.state = ContinuityViewState.READY;
      this.status = item.source === ContinuitySource.DIRECT
        ? '已从局域网定位通知内容'
        : '已从中继定位通知内容';
      this.lastError = '';
      this.retryDelayMs = POLL_READY_MS;
      ready = true;
    } catch (error) {
      this.lastError = this.errorMessage(error);
      this.state = ContinuityViewState.ERROR;
      this.status = '定位接续失败';
      this.actionMessage = this.lastError;
      hilog.warn(DOMAIN, TAG, 'open continuity id failed: %{public}s',
        this.lastError);
    } finally {
      this.loading = false;
      this.opening = false;
      if (!ready && this.active && this.timer === -1) {
        this.scheduleNext(POLL_READY_MS);
      }
    }

    if (!ready) {
      return false;
    }
    if (autoOpen) {
      const opened: boolean = await this.requestPrimaryAction();
      if (this.active && this.timer === -1) this.scheduleNext(POLL_READY_MS);
      return opened;
    }
    if (this.active) this.scheduleNext(POLL_READY_MS);
    return true;
  }

  /**
   * Receives a record pushed by the iPhone share extension over the LAN.
   * The extension is alive while its share sheet is open, so this direction
   * does not depend on the iPhone app keeping an HTTP server alive.
   */
  async handleDirectPush(body: string): Promise<ContinuityPushReply> {
    try {
      const raw = JSON.parse(body) as Record<string, Object>;
      let content: HuaweiPushedContent | null = null;
      let eventId: string = '';
      if (raw['record'] !== undefined && raw['item'] !== undefined) {
        const event: ContinuityWireEvent =
          raw as ContinuityWireEvent;
        const parsed: ContinuityRecordV1 | null =
          continuityRecordFromWire(event, this.config.deviceId.trim());
        if (parsed === null) {
          return {
            status: 400,
            body: JSON.stringify({ ok: false, error: 'invalid_record' })
          };
        }
        eventId = parsed.id;
        const item: SharedItem | null = parsed.sharedItem;
        content = {
          eventId,
          kind: item !== null ? item.kind : 'url',
          url: item !== null && item.kind === SharedItemKind.URL
            ? item.value
            : '',
          text: item !== null && item.kind === SharedItemKind.TEXT
            ? item.value
            : '',
          fileName: item !== null && item.kind === SharedItemKind.FILE
            ? item.value
            : '',
          mime: item !== null ? item.mime : '',
          size: item !== null ? item.size : 0,
          title: item !== null ? item.title : parsed.title,
          sourceApp: item !== null ? item.sourceApp : parsed.appId,
          createdAt: parsed.createdAt,
          expiresAt: parsed.expiresAt,
          positionMs: parsed.positionMs ?? 0
        };
      } else {
        content = this.contentFromPushContract(raw);
        eventId = content !== null ? content.eventId : '';
      }
      if (content === null || eventId.length === 0) {
        return {
          status: 400,
          body: JSON.stringify({ ok: false, error: 'invalid_payload' })
        };
      }
      if (content.size > MAX_PUSH_FILE_BYTES) {
        return {
          status: 413,
          body: JSON.stringify({ ok: false, error: 'file_too_large' })
        };
      }
      if (content.expiresAt > 0 && content.expiresAt <= Date.now()) {
        return {
          status: 400,
          body: JSON.stringify({ ok: false, error: 'record_expired' })
        };
      }
      if (this.recordAlreadyHandled(eventId)) {
        return {
          status: 200,
          body: JSON.stringify({
            ok: true,
            duplicate: true,
            eventId,
            cursor: '0'
          })
        };
      }
      const queued = await HuaweiContinuityStore.shared.enqueuePushed(content);
      if (queued === null) {
        return {
          status: 400,
          body: JSON.stringify({ ok: false, error: 'invalid_payload' })
        };
      }
      const record: ContinuityRecordV1 = this.recordFromEntry(queued.entry);
      if (queued.duplicate) {
        this.p2pConnected = true;
        this.directReachable = true;
        this.lastDirectAt = Date.now();
        this.p2pStatus = 'Wi-Fi P2P 已连接';
        return {
          status: 200,
          body: JSON.stringify({
            ok: true,
            eventId,
            duplicate: true,
            cursor: `${queued.cursor}`
          })
        };
      }
      this.record = record;
      this.source = ContinuitySource.DIRECT;
      this.pushedRecord = record;
      this.persistedDirectRecord = record;
      await this.savePersistedDirectRecord(body);
      this.prepareAction(record);
      this.state = ContinuityViewState.READY;
      this.status = 'iPhone 已推送到华为 18081';
      this.lastError = '';
      this.directReachable = true;
      this.lastDirectAt = Date.now();
      this.lastDirectError = '';
      this.p2pConnected = true;
      this.p2pStatus = 'Wi-Fi P2P 已连接';
      this.p2pHint = '';
      this.retryDelayMs = POLL_READY_MS;
      await this.notifyNewRecord(record);
      hilog.info(DOMAIN, TAG,
        'direct push accepted id=%{public}s kind=%{public}s cursor=%{public}d',
        record.id, content.kind, queued.cursor);
      this.enrichAndNotifyDirect(record).catch((error: Error) => {
        hilog.warn(DOMAIN, TAG, 'direct push enrich failed: %{public}s',
          error.message);
      });
      return {
        status: 200,
        body: JSON.stringify({
          ok: true,
          eventId: record.id,
          duplicate: false,
          cursor: `${queued.cursor}`
        })
      };
    } catch (error) {
      const message: string = this.errorMessage(error);
      hilog.warn(DOMAIN, TAG, 'direct push rejected: %{public}s', message);
      return {
        status: 400,
        body: JSON.stringify({ ok: false, error: message })
      };
    }
  }

  private contentFromPushContract(
    raw: Record<string, Object>
  ): HuaweiPushedContent | null {
    const eventId: string = this.pushText(raw['eventId']);
    const kind: string = this.pushText(raw['kind']).toLowerCase();
    if (eventId.length === 0 ||
      (kind !== 'url' && kind !== 'text' && kind !== 'file')) {
      return null;
    }
    const now: number = Date.now();
    const createdAt: number = this.pushNumber(raw['createdAt'], now);
    const expiresAt: number = this.pushNumber(
      raw['expiresAt'],
      createdAt + CONTINUITY_DEFAULT_TTL_MS
    );
    const title: string = this.pushText(raw['title']);
    const sourceApp: string = this.pushText(raw['sourceApp']) || 'iphone';
    if (kind === 'url') {
      const url: string = this.pushText(raw['url']);
      if (url.length === 0) return null;
      return {
        eventId,
        kind,
        url,
        text: '',
        fileName: '',
        mime: '',
        size: 0,
        title,
        sourceApp,
        createdAt,
        expiresAt,
        positionMs: this.pushNumber(raw['positionMs'], 0),
        appId: this.pushText(raw['appId']),
        contentId: this.pushText(raw['contentId']),
        sourceDeviceId: this.pushText(raw['sourceDeviceId']),
        targetDeviceId: this.pushText(raw['targetDeviceId']),
        nonce: this.pushText(raw['nonce'])
      };
    }
    if (kind === 'text') {
      const text: string = this.pushText(raw['text']);
      if (text.length === 0) return null;
      return {
        eventId,
        kind,
        url: '',
        text,
        fileName: '',
        mime: '',
        size: 0,
        title,
        sourceApp,
        createdAt,
        expiresAt,
        positionMs: this.pushNumber(raw['positionMs'], 0),
        appId: this.pushText(raw['appId']),
        contentId: this.pushText(raw['contentId']),
        sourceDeviceId: this.pushText(raw['sourceDeviceId']),
        targetDeviceId: this.pushText(raw['targetDeviceId']),
        nonce: this.pushText(raw['nonce'])
      };
    }
    const fileValue: Object | undefined = raw['file'];
    if (fileValue === undefined || fileValue === null ||
      typeof fileValue !== 'object') {
      return null;
    }
    const file = fileValue as Record<string, Object>;
    const fileName: string = this.pushText(file['name']);
    if (fileName.length === 0) return null;
    return {
      eventId,
      kind,
      url: this.pushText(file['downloadUrl']),
      text: '',
      fileName,
      mime: this.pushText(file['mime']),
      size: this.pushNumber(file['size'], 0),
      title: title.length > 0 ? title : fileName,
      sourceApp,
      createdAt,
      expiresAt,
      positionMs: this.pushNumber(raw['positionMs'], 0),
      appId: this.pushText(raw['appId']),
      contentId: this.pushText(raw['contentId']),
      sourceDeviceId: this.pushText(raw['sourceDeviceId']),
      targetDeviceId: this.pushText(raw['targetDeviceId']),
      nonce: this.pushText(raw['nonce'])
    };
  }

  private recordFromEntry(entry: HuaweiShareEntry): ContinuityRecordV1 {
    const isUrl: boolean = entry.kind === 'url';
    const isFile: boolean = entry.kind === 'file';
    const outbound: boolean = entry.direction === 'outbound';
    const sourceId: string = outbound
      ? this.config.deviceId.trim()
      : (entry.sourceDeviceId !== undefined &&
          entry.sourceDeviceId.length > 0
          ? entry.sourceDeviceId
          : 'iphone');
    const targetId: string = outbound
      ? (entry.targetDeviceId !== undefined &&
          entry.targetDeviceId.length > 0
          ? entry.targetDeviceId
          : 'iphone')
      : (entry.targetDeviceId !== undefined &&
          entry.targetDeviceId.length > 0
          ? entry.targetDeviceId
          : this.config.deviceId.trim());
    const item: SharedItem = {
      id: entry.id,
      kind: isUrl
        ? SharedItemKind.URL
        : (isFile ? SharedItemKind.FILE : SharedItemKind.TEXT),
      value: isUrl
        ? entry.url
        : (isFile ? (entry.url.length > 0 ? entry.url : entry.fileName) : entry.text),
      title: entry.title,
      mime: entry.mime,
      size: entry.size,
      sourceApp: entry.sourceApp,
      createdAt: entry.createdAt,
      sourceDeviceId: sourceId,
      targetDeviceId: targetId
    };
    return {
      schemaVersion: CONTINUITY_SCHEMA_VERSION,
      id: entry.id,
      appId: entry.appId !== undefined && entry.appId.length > 0
        ? entry.appId
        : (isUrl ? 'web' : (isFile ? 'file' : 'web')),
      contentId: entry.contentId ?? '',
      canonicalUrl: isUrl ? entry.url : '',
      title: entry.title,
      positionMs: entry.positionMs > 0 ? entry.positionMs : null,
      sourceDeviceId: sourceId,
      targetDeviceId: targetId,
      createdAt: entry.createdAt,
      expiresAt: entry.expiresAt,
      nonce: entry.nonce ?? '',
      signature: '',
      sharedItem: item
    };
  }

  private pushText(value: Object | undefined): string {
    if (value === undefined || value === null) return '';
    return `${value}`.trim();
  }

  private pushNumber(value: Object | undefined, fallback: number): number {
    if (value === undefined || value === null) return fallback;
    const parsed: number = Number(`${value}`);
    return Number.isFinite(parsed) ? parsed : fallback;
  }

  async requestPrimaryAction(): Promise<boolean> {
    if (this.opening || this.actionState === ContentActionState.RUNNING) {
      return false;
    }
    const current: ContinuityRecordV1 | null = this.record;
    if (current === null || this.decision === null) return false;
    if (isContinuityExpired(current, Date.now())) {
      this.actionState = ContentActionState.EXPIRED;
      this.actionMessage = '接续已过期，请重新分享';
      this.state = ContinuityViewState.EXPIRED;
      this.status = this.actionMessage;
      return false;
    }
    if (this.actionState === ContentActionState.SUCCESS) return false;
    if (current.positionMs === null &&
      current.appId.trim().toLowerCase() === 'bilibili') {
      this.actionMessage = '正在读取上次播放位置…';
      const enriched: boolean = await this.enrichRecordPosition(current);
      if (enriched) {
        this.prepareAction(current);
      }
    }
    if (this.decision.route === RouteKind.SAVE_FILE &&
      this.source !== ContinuitySource.DIRECT) {
      // Relay carries file metadata only. The direct LAN endpoint is the
      // sole source of file bytes, so do not promise a download here.
      return this.copyCurrentValue();
    }
    if (this.decision.needsConfirm ||
      this.decision.route === RouteKind.SAVE_FILE) {
      this.pendingRoute = this.decision.route;
      this.actionState = ContentActionState.CONFIRM;
      this.actionMessage = `确认${this.decision.label}？`;
      return false;
    }
    return this.executeRoute(this.decision.route);
  }

  requestSmsConfirmation(): boolean {
    if (this.record === null || this.decision === null ||
      this.decision.contentKind !== RouteContentKind.PHONE) {
      return false;
    }
    if (this.opening || this.actionState === ContentActionState.RUNNING) {
      return false;
    }
    this.pendingRoute = RouteKind.SMS;
    this.actionState = ContentActionState.CONFIRM;
    this.actionMessage = '确认打开短信编辑界面？';
    return true;
  }

  cancelConfirmation(): void {
    if (this.actionState !== ContentActionState.CONFIRM) return;
    this.actionState = ContentActionState.READY;
    this.actionMessage = this.decision !== null ? this.decision.label : '';
  }

  async confirmAction(): Promise<boolean> {
    if (this.actionState !== ContentActionState.CONFIRM) return false;
    return this.executeRoute(this.pendingRoute);
  }

  async copyCurrentValue(): Promise<boolean> {
    if (this.opening || this.record === null) return false;
    if (this.decision !== null &&
      this.decision.route === RouteKind.COPY_OTP) {
      return this.executeRoute(RouteKind.COPY_OTP);
    }
    const current: ContinuityRecordV1 = this.record;
    const item: SharedItem | null = current.sharedItem;
    let value: string = '';
    if (item !== null) {
      if (item.kind === SharedItemKind.FILE) {
        value = `${item.title.length > 0 ? item.title : item.id}` +
          (item.mime.length > 0 ? `\n${item.mime}` : '') +
          (item.size > 0 ? `\n${item.size} bytes` : '') +
          (item.value.length > 0 ? `\n${item.value}` : '');
      } else {
        value = item.value;
      }
    }
    if (this.decision !== null &&
      this.decision.contentKind === RouteContentKind.PHONE &&
      this.decision.uri.length > 0) {
      value = this.decision.uri;
    }
    if (value.length === 0 && this.decision !== null) {
      value = this.decision.fallbackUrl.length > 0
        ? this.decision.fallbackUrl
        : current.canonicalUrl;
    }
    if (value.length === 0) {
      this.actionState = ContentActionState.ERROR;
      this.actionMessage = '当前没有可复制的内容';
      return false;
    }
    this.opening = true;
    this.actionState = ContentActionState.RUNNING;
    this.actionMessage = '正在复制…';
    try {
      const result: ContentActionResult = await this.actions.copyValue(
        value,
        '已复制，可手动打开'
      );
      if (result.ok) {
        this.actionState = result.outcome === ContentActionOutcome.FALLBACK
          ? ContentActionState.FALLBACK
          : ContentActionState.SUCCESS;
        this.actionMessage = result.message;
        await this.completeHandoff(
          current,
          this.source,
          this.epochForCurrentSource(),
          result.message
        );
        return true;
      }
      this.actionState = ContentActionState.ERROR;
      this.actionMessage = result.message;
      this.opening = false;
      return false;
    } catch (error) {
      this.actionState = ContentActionState.ERROR;
      this.actionMessage = this.errorMessage(error);
      this.opening = false;
      return false;
    }
  }

  async saveCurrentFile(): Promise<boolean> {
    if (this.opening || this.context === null ||
      this.downloadedPath.length === 0) return false;
    this.opening = true;
    this.actionState = ContentActionState.RUNNING;
    this.actionMessage = '正在保存文件…';
    try {
      const result: ContentActionResult = await this.actions.saveDownloadedFile(
        this.context,
        this.downloadedPath,
        this.downloadedName
      );
      this.actionState = result.ok
        ? ContentActionState.SUCCESS
        : (result.message === '已取消保存'
          ? ContentActionState.READY
          : ContentActionState.ERROR);
      this.actionMessage = result.message;
      return result.ok;
    } finally {
      this.opening = false;
    }
  }

  async shareCurrentFile(): Promise<boolean> {
    if (this.opening || this.context === null) return false;
    this.opening = true;
    this.actionState = ContentActionState.RUNNING;
    this.actionMessage = '正在打开系统分享…';
    try {
      if (this.downloadedUri.length > 0) {
        const result: ContentActionResult = await this.actions.shareDownloadedFile(
          this.context,
          this.downloadedUri,
          this.downloadedMime,
          this.downloadedName
        );
        this.actionState = result.ok
          ? ContentActionState.SUCCESS
          : ContentActionState.ERROR;
        this.actionMessage = result.message;
        return result.ok;
      }
      const current: ContinuityRecordV1 | null = this.record;
      if (current === null || current.sharedItem === null) {
        this.actionState = ContentActionState.ERROR;
        this.actionMessage = '没有可分享的文件信息';
        return false;
      }
      const item: SharedItem = current.sharedItem;
      const text: string = `${item.title.length > 0 ? item.title : item.id}` +
        (item.value.length > 0 ? `\n${item.value}` : '');
      const result: ContentActionResult = await this.actions.shareText(
        this.context,
        text,
        item.title.length > 0 ? item.title : '跨设备文件'
      );
      this.actionState = result.ok
        ? ContentActionState.SUCCESS
        : ContentActionState.ERROR;
      this.actionMessage = result.message;
      return result.ok;
    } finally {
      this.opening = false;
    }
  }

  otpRemainingSeconds(): number {
    if (this.otpExpiresAt <= 0) return 0;
    return Math.max(0, Math.ceil((this.otpExpiresAt - Date.now()) / 1000));
  }

  private async executeRoute(route: RouteKind): Promise<boolean> {
    const current: ContinuityRecordV1 | null = this.record;
    const decision: RouteDecision | null = this.decision;
    if (this.opening || current === null || decision === null ||
      this.context === null) {
      return false;
    }
    if (isContinuityExpired(current, Date.now())) {
      this.actionState = ContentActionState.EXPIRED;
      this.actionMessage = '接续已过期，请重新分享';
      return false;
    }

    this.opening = true;
    this.actionState = ContentActionState.RUNNING;
    this.actionMessage = route === RouteKind.SMS
      ? '正在打开短信编辑界面…'
      : `正在执行：${decision.label}`;
    const recordSource: ContinuitySource = this.source;
    const recordEpoch: number = this.epochForCurrentSource();
    try {
      const result: ContentActionResult = await this.actions.execute(
        this.context,
        decision,
        current.sharedItem,
        recordSource,
        this.actionConfig(),
        route
      );
      if (result.ok) {
        if (result.fileUri.length > 0) {
          this.downloadedPath = result.localPath;
          this.downloadedUri = result.fileUri;
          this.downloadedName = result.fileName;
          this.downloadedMime = result.fileMime;
        }
        if (route === RouteKind.COPY_OTP) {
          this.otpExpiresAt = Date.now() + OTP_TTL_MS;
        }
        this.actionState = result.outcome === ContentActionOutcome.FALLBACK
          ? ContentActionState.FALLBACK
          : ContentActionState.SUCCESS;
        this.actionMessage = result.message;
        await this.completeHandoff(
          current,
          recordSource,
          recordEpoch,
          result.message
        );
        return true;
      }

      this.actionState = result.outcome === ContentActionOutcome.COPY_REQUIRED
        ? ContentActionState.COPY_REQUIRED
        : (result.outcome === ContentActionOutcome.UNSUPPORTED
          ? ContentActionState.UNSUPPORTED
          : ContentActionState.ERROR);
      this.actionMessage = result.message;
      if (result.outcome === ContentActionOutcome.COPY_REQUIRED) {
        this.state = ContinuityViewState.COPY_REQUIRED;
        this.status = result.message;
      }
      this.opening = false;
      if (this.active) this.scheduleNext(POLL_READY_MS);
      return false;
    } catch (error) {
      this.actionState = ContentActionState.ERROR;
      this.actionMessage = this.errorMessage(error);
      this.opening = false;
      if (this.active) this.scheduleNext(POLL_READY_MS);
      return false;
    }
  }

  private prepareAction(record: ContinuityRecordV1): void {
    const legacy: RouteLegacyRecord = {
      appId: record.appId,
      contentId: record.contentId,
      canonicalUrl: record.canonicalUrl,
      title: record.title
    };
    this.decision = routeContent(record.sharedItem, legacy);
    this.applyResumeToDecision(record);
    this.actionState = ContentActionState.READY;
    this.resumeLabel = record.positionMs !== null && record.positionMs > 0
      ? this.resumeLabelOf(record.positionMs)
      : '';
    this.actionMessage = this.resumeLabel.length > 0 &&
      this.decision.contentKind === RouteContentKind.BILIBILI
      ? `${this.decision.label} · 从 ${this.resumeLabel} 继续`
      : this.decision.label;
    this.otpExpiresAt = 0;
    this.downloadedPath = '';
    this.downloadedUri = '';
    this.downloadedName = '';
    this.downloadedMime = '';
    this.pendingRoute = this.decision.route;
    if (this.decision.route === RouteKind.UNSUPPORTED &&
      record.sharedItem === null && record.canonicalUrl.length === 0) {
      this.actionState = ContentActionState.UNSUPPORTED;
    }
  }

  private applyResumeToDecision(record: ContinuityRecordV1): void {
    if (this.decision === null) return;
    if (record.positionMs === null || record.positionMs <= 0) return;
    if (this.decision.contentKind !== RouteContentKind.BILIBILI) return;
    this.decision.uri = applyResumePosition(
      this.decision.uri,
      record.positionMs
    );
    this.decision.fallbackUrl = applyResumePosition(
      this.decision.fallbackUrl,
      record.positionMs
    );
  }

  /**
   * Best-effort resume position for Bilibili records. The share link itself
   * does not carry playback progress, so this uses the user's own official
   * web-account history. Missing login or a history miss is a silent
   * downgrade to opening from the beginning.
   */
  private async enrichRecordPosition(
    record: ContinuityRecordV1
  ): Promise<boolean> {
    if (record.appId.trim().toLowerCase() !== 'bilibili') return false;
    if (record.positionMs !== null && record.positionMs > 0) {
      this.applyResumeToDecision(record);
      return true;
    }
    if (this.resumeResolvedIds.indexOf(record.id) >= 0) return false;
    let bvid: string = extractBilibiliVideoId(record.contentId);
    if (bvid.length === 0) {
      bvid = extractBilibiliVideoId(record.canonicalUrl);
    }
    if (bvid.length === 0 && record.sharedItem !== null) {
      bvid = extractBilibiliVideoId(record.sharedItem.value);
    }
    if (bvid.length === 0) return false;

    this.resumeResolvedIds.unshift(record.id);
    if (this.resumeResolvedIds.length > MAX_CONSUMED_IDS) {
      this.resumeResolvedIds = this.resumeResolvedIds.slice(0, MAX_CONSUMED_IDS);
    }
    try {
      const positionMs: number | null =
        await BilibiliProgressService.shared.resolvePositionMs(bvid);
      if (positionMs === null || positionMs <= 3000) return false;
      record.positionMs = positionMs;
      this.resumeLabel = this.resumeLabelOf(positionMs);
      hilog.info(DOMAIN, TAG,
        'resume position resolved id=%{public}s bvid=%{public}s at_ms=%{public}d',
        record.id, bvid, positionMs);
      this.applyResumeToDecision(record);
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'resume position lookup failed: %{public}s',
        this.errorMessage(error));
      return false;
    }
  }

  private resumeLabelOf(positionMs: number): string {
    const totalSeconds: number = Math.max(0, Math.floor(positionMs / 1000));
    const hours: number = Math.floor(totalSeconds / 3600);
    const minutes: number = Math.floor((totalSeconds % 3600) / 60);
    const seconds: number = totalSeconds % 60;
    const mm: string = minutes < 10 ? `0${minutes}` : `${minutes}`;
    const ss: string = seconds < 10 ? `0${seconds}` : `${seconds}`;
    return hours > 0 ? `${hours}:${mm}:${ss}` : `${minutes}:${ss}`;
  }

  private clearActionState(): void {
    this.decision = null;
    this.actionState = ContentActionState.READY;
    this.actionMessage = '';
    this.resumeLabel = '';
    this.otpExpiresAt = 0;
    this.downloadedPath = '';
    this.downloadedUri = '';
    this.downloadedName = '';
    this.downloadedMime = '';
    this.pendingRoute = RouteKind.UNSUPPORTED;
  }

  private actionConfig(): ContentActionConfig {
    return {
      directHost: this.config.directHost,
      directPort: this.config.directPort,
      directToken: this.config.directToken
    };
  }

  private epochForCurrentSource(): number {
    return this.source === ContinuitySource.DIRECT
      ? this.directEpoch
      : this.relayEpoch;
  }

  async retryNow(): Promise<void> {
    this.retryDelayMs = POLL_RETRY_MIN_MS;
    await this.refreshNow(true);
  }

  private async runFetchCycle(): Promise<void> {
    this.relayFastEmpty = false;
    this.relayLongPollIdle = false;
    await this.probeDirectEndpoint();
    if (!this.p2pConnected) {
      await this.refreshEndpointIfStale();
    }
    // 18081 is now an inbound Huawei listener. Only relay is polled here.
    const directConfigured: boolean = false;
    const relayConfigured: boolean =
      this.config.baseURL.trim().length > 0 &&
      this.config.token.trim().length > 0 &&
      this.config.deviceId.trim().length > 0;

    if (!directConfigured && !relayConfigured) {
      if (this.record !== null &&
        this.recordAlreadyHandled(this.record.id)) {
        if (this.keepSuccessVisible()) {
          this.state = ContinuityViewState.SUCCESS;
          this.status = this.ackConfirmed
            ? '接续已完成'
            : '已打开；接续确认未送达';
        } else {
          this.state = ContinuityViewState.EMPTY;
          this.status = '暂时没有新的接续';
          this.record = null;
          this.source = ContinuitySource.NONE;
          this.clearActionState();
        }
      } else if (this.record !== null &&
        !isContinuityExpired(this.record, Date.now())) {
        this.state = ContinuityViewState.READY;
        this.status = '等待处理 iPhone 推送的接续';
      } else if (this.record !== null) {
        this.state = ContinuityViewState.EXPIRED;
        this.status = '接续已过期，请重新分享';
      } else {
        this.state = this.p2pConnected
          ? ContinuityViewState.EMPTY
          : ContinuityViewState.OFFLINE;
        this.status = this.p2pConnected
          ? '等待下一次 iPhone 推送'
          : '正在监听 18081，等待 iPhone 推送/探测';
      }
      this.retryDelayMs = POLL_READY_MS;
      return;
    }

    let direct: SourceFetchResult =
      emptySource(ContinuitySource.DIRECT, false, 'disabled', '');
    let relay: SourceFetchResult =
      emptySource(ContinuitySource.RELAY, false, 'disabled', '');

    if (relayConfigured) {
      const relayStartedAt: number = Date.now();
      relay = await this.fetchRelay();
      const relayElapsedMs: number = Date.now() - relayStartedAt;
      this.relayFastEmpty = this.backgrounded && relay.ok &&
        relay.rawEventCount === 0 && relayElapsedMs < 1000;
      this.relayLongPollIdle = this.backgrounded && relay.ok &&
        relay.rawEventCount === 0 && relayElapsedMs >= 1000;
    }

    await this.updateLocalNetworkInfo();
    this.updateP2PHint();
    if (!this.active) return;

    const combined: ContinuityItem[] = [];
    const expired: ContinuityItem[] = [];
    this.collectItems(direct, combined, expired);
    this.collectItems(relay, combined, expired);

    const latest: ContinuityItem | null = this.latestItem(combined);
    if (latest !== null && !this.recordAlreadyHandled(latest.record.id)) {
      if (this.record !== null && this.record.id === latest.record.id) {
        // The local queue and relay can expose the same event. Do not reset a
        // pending confirmation just because the other source delivered it.
        this.retryDelayMs = POLL_READY_MS;
        return;
      }
      this.record = latest.record;
      this.source = latest.source;
      await this.enrichRecordPosition(latest.record);
      this.prepareAction(latest.record);
      if (this.backgrounded) {
        await this.notifyNewRecord(latest.record);
      }
      this.lastSuccessTitle = '';
      this.lastSuccessRecord = null;
      this.lastSuccessSource = ContinuitySource.NONE;
      this.ackConfirmed = false;
      if (direct.ok && relay.ok) {
        this.state = ContinuityViewState.READY;
        this.status = latest.source === ContinuitySource.DIRECT
          ? 'iPhone 局域网有新接续'
          : '通过跨网络中继收到接续';
      } else if (relay.ok) {
        this.state = ContinuityViewState.FALLBACK;
        this.status = '局域网不可用，已切换到跨网络中继';
      } else {
        this.state = ContinuityViewState.READY;
        this.status = '收到新的接续';
      }
      this.lastError = '';
      this.retryDelayMs = POLL_READY_MS;
      return;
    }

    const latestExpired: ContinuityItem | null = this.latestItem(expired);
    if (latestExpired !== null && !this.recordAlreadyHandled(
      latestExpired.record.id
    )) {
      this.record = latestExpired.record;
      this.source = latestExpired.source;
      this.prepareAction(latestExpired.record);
      this.actionState = ContentActionState.EXPIRED;
      this.actionMessage = '接续已过期，请重新分享';
      this.state = ContinuityViewState.EXPIRED;
      this.status = '接续已过期，请重新分享';
      this.lastError = '';
      this.retryDelayMs = POLL_READY_MS;
      return;
    }

    if (this.record !== null && isContinuityExpired(this.record, Date.now())) {
      this.actionState = ContentActionState.EXPIRED;
      this.actionMessage = '接续已过期，请重新分享';
      this.state = ContinuityViewState.EXPIRED;
      this.status = '接续已过期，请重新分享';
      this.lastError = '';
      this.retryDelayMs = POLL_READY_MS;
      return;
    }

    if (this.record !== null &&
      (this.actionState === ContentActionState.CONFIRM ||
        this.actionState === ContentActionState.COPY_REQUIRED ||
        this.actionState === ContentActionState.UNSUPPORTED ||
        this.actionState === ContentActionState.ERROR)) {
      if (this.actionState === ContentActionState.COPY_REQUIRED) {
        this.status = this.actionMessage;
      }
      this.retryDelayMs = POLL_READY_MS;
      return;
    }

    // A finished poll with no new cursor event must not erase the card that
    // is still waiting for the user. Keep it until it is opened, copied,
    // acknowledged, or expires.
    if (this.record !== null &&
      !this.recordAlreadyHandled(this.record.id) &&
      (direct.ok || relay.ok)) {
      if (relay.ok && this.source === ContinuitySource.RELAY &&
        directConfigured && !direct.ok) {
        this.state = ContinuityViewState.FALLBACK;
        this.status = '局域网不可用，跨网络中继已连接';
      } else {
        this.state = ContinuityViewState.READY;
        this.status = this.source === ContinuitySource.DIRECT
          ? 'iPhone 局域网有新接续'
          : '通过跨网络中继收到接续';
      }
      this.lastError = '';
      this.retryDelayMs = POLL_READY_MS;
      return;
    }

    const directOk: boolean = direct.ok;
    const relayOk: boolean = relay.ok;
    if (this.record !== null &&
      this.source === ContinuitySource.DIRECT &&
      !this.recordAlreadyHandled(this.record.id) &&
      !isContinuityExpired(this.record, Date.now())) {
      this.state = ContinuityViewState.READY;
      this.status = 'iPhone 已推送到华为 18081';
      this.source = ContinuitySource.DIRECT;
      this.lastError = '';
      this.retryDelayMs = POLL_READY_MS;
      return;
    }
    if (directOk || relayOk) {
      if (directConfigured && !directOk && relayOk) {
        this.state = ContinuityViewState.FALLBACK;
        this.status = '局域网不可用，跨网络中继已连接';
        this.record = null;
        this.source = ContinuitySource.RELAY;
        this.clearActionState();
        this.lastError = direct.error;
      } else if (this.keepSuccessVisible()) {
        this.state = ContinuityViewState.SUCCESS;
        this.status = this.ackConfirmed
          ? '接续已完成'
          : '已打开；接续确认未送达';
        this.record = this.lastSuccessRecord;
        this.source = this.lastSuccessSource;
        this.actionState = this.lastSuccessActionState;
        this.lastError = '';
      } else {
        this.state = ContinuityViewState.EMPTY;
        this.status = '暂时没有新的接续';
        this.record = null;
        this.source = ContinuitySource.NONE;
        this.clearActionState();
        this.lastError = '';
      }
      this.retryDelayMs = POLL_READY_MS;
      return;
    }

    const hardError: boolean =
      direct.errorKind === 'error' || relay.errorKind === 'error';
    this.state = hardError ? ContinuityViewState.ERROR : ContinuityViewState.OFFLINE;
    this.status = hardError ? '接续服务暂时异常' : '暂时无法连接 iPhone';
    this.record = null;
    this.source = ContinuitySource.NONE;
    this.clearActionState();
    this.lastError = this.combineErrors(direct, relay);
    this.retryDelayMs = this.nextRetryDelay();
  }

  private async fetchRelay(): Promise<SourceFetchResult> {
    return this.fetchRelayBatch(
      this.relayCursor,
      true,
      this.backgrounded ? RELAY_WAIT_SECONDS : 0,
      false,
      true
    );
  }

  private async fetchRelayBatch(
    after: number,
    retryEpoch: boolean,
    longPollSeconds: number = 0,
    includeHandled: boolean = false,
    advanceCursor: boolean = true
  ): Promise<SourceFetchResult> {
    const source: ContinuitySource = ContinuitySource.RELAY;
    this.relayEpochReady = false;
    try {
      const url: string =
        `${normalizeBaseURL(this.config.baseURL)}/continuity/inbox?deviceId=` +
        `${encodeURIComponent(this.config.deviceId.trim())}&after=${after}`;
      const requestURL: string = longPollSeconds > 0
        ? `${url}&wait=${longPollSeconds}`
        : url;
      const readTimeout: number = longPollSeconds > 0
        ? RELAY_WAIT_READ_TIMEOUT_MS
        : 8000;
      const text: string =
        await this.request(
          http.RequestMethod.GET,
          requestURL,
          this.config.token,
          undefined,
          readTimeout
        );
      const response: ContinuityInboxResponse =
        JSON.parse(text) as ContinuityInboxResponse;
      if (response.ok === false) {
        return emptySource(source, true, 'error',
          response.error ?? 'relay 拒绝了接续请求');
      }
      this.relayEpochReady = true;

      const responseEpoch: number = continuityNumber(response.epoch, this.relayEpoch);
      if (responseEpoch !== this.relayEpoch) {
        this.relayEpoch = responseEpoch;
        this.relayCursor = 0;
        await this.saveCursor(KEY_RELAY_CURSOR, this.relayCursor);
        await this.saveCursor(KEY_RELAY_EPOCH, this.relayEpoch);
        if (retryEpoch) {
          return this.fetchRelayBatch(
            0,
            false,
            0,
            includeHandled,
            advanceCursor
          );
        }
      }
      return this.parseSourceResponse(
        source,
        response,
        after,
        this.relayEpoch,
        includeHandled,
        advanceCursor
      );
    } catch (error) {
      return emptySource(
        source,
        true,
        this.errorKind(error),
        this.errorMessage(error)
      );
    }
  }

  private async locateRecord(id: string): Promise<ContinuityItem | null> {
    if (this.pushedRecord !== null && this.pushedRecord.id === id) {
      return {
        record: this.pushedRecord,
        cursor: 0,
        source: ContinuitySource.DIRECT,
        epoch: this.directEpoch
      };
    }
    if (this.persistedDirectRecord !== null &&
      this.persistedDirectRecord.id === id) {
      return {
        record: this.persistedDirectRecord,
        cursor: 0,
        source: ContinuitySource.DIRECT,
        epoch: this.directEpoch
      };
    }
    const queued: HuaweiShareEntry | undefined =
      HuaweiContinuityStore.shared.entry(id);
    if (queued !== undefined) {
      const record: ContinuityRecordV1 = this.recordFromEntry(queued);
      this.pushedRecord = record;
      this.persistedDirectRecord = record;
      return {
        record,
        cursor: queued.cursor,
        source: ContinuitySource.DIRECT,
        epoch: this.directEpoch
      };
    }
    const relayConfigured: boolean =
      this.config.baseURL.trim().length > 0 &&
      this.config.token.trim().length > 0 &&
      this.config.deviceId.trim().length > 0;
    if (relayConfigured) {
      const relay: SourceFetchResult =
        await this.fetchRelayBatch(0, true, 0, true, false);
      let found: ContinuityItem | null = this.findItemById(relay.items, id);
      if (found === null) found = this.findItemById(relay.expired, id);
      if (found !== null) {
        await this.advanceCursorToItem(found);
        return found;
      }
    }
    return null;
  }

  private async advanceCursorToItem(item: ContinuityItem): Promise<void> {
    if (item.source === ContinuitySource.DIRECT &&
      item.cursor > this.directCursor) {
      this.directCursor = item.cursor;
      await this.saveCursor(KEY_DIRECT_CURSOR, this.directCursor);
      return;
    }
    if (item.source === ContinuitySource.RELAY &&
      item.cursor > this.relayCursor) {
      this.relayCursor = item.cursor;
      await this.saveCursor(KEY_RELAY_CURSOR, this.relayCursor);
    }
  }

  private parseSourceResponse(
    source: ContinuitySource,
    response: ContinuityInboxResponse,
    after: number,
    epoch: number,
    includeHandled: boolean,
    advanceCursor: boolean
  ): SourceFetchResult {
    const items: ContinuityItem[] = [];
    const expired: ContinuityItem[] = [];
    let highestCursor: number = after;
    let malformedCount: number = 0;
    const events: ContinuityWireEvent[] =
      Array.isArray(response.events) ? response.events : [];
    const sorted: ContinuityWireEvent[] = events.slice();
    sorted.sort((left: ContinuityWireEvent, right: ContinuityWireEvent): number => {
      return continuityCursorOf(left, after) - continuityCursorOf(right, after);
    });

    const now: number = Date.now();
    for (const event of sorted) {
      const cursor: number = continuityCursorOf(event, after);
      if (cursor > highestCursor) highestCursor = cursor;
      if (cursor <= after) continue;
      const record: ContinuityRecordV1 | null =
        continuityRecordFromWire(event, this.config.deviceId.trim());
      if (record === null) {
        malformedCount += 1;
        continue;
      }
      const item: ContinuityItem = {
        record,
        cursor,
        source,
        epoch
      };
      if (isContinuityExpired(record, now)) {
        expired.push(item);
      } else if (includeHandled || !this.recordAlreadyHandled(record.id)) {
        items.push(item);
      }
    }

    // The server reports the newest cursor it actually holds. If that number
    // is behind our local bookmark (semantics fix or a server-side reset),
    // follow the server instead of pinning the cursor forever.
    const reported: number = continuityNumber(response.nextCursor, highestCursor);
    const nextCursor: number = reported < after
      ? reported
      : Math.max(after, highestCursor, reported);
    if (advanceCursor) {
      if (source === ContinuitySource.DIRECT) {
        this.directCursor = nextCursor;
        this.saveCursor(KEY_DIRECT_CURSOR, nextCursor);
      } else {
        this.relayCursor = nextCursor;
        this.saveCursor(KEY_RELAY_CURSOR, nextCursor);
      }
    }
    if (malformedCount > 0) {
      hilog.warn(DOMAIN, TAG, 'ignored malformed continuity events=%{public}d',
        malformedCount);
    }
    return {
      source,
      configured: true,
      ok: true,
      items,
      expired,
      errorKind: '',
      error: malformedCount > 0 ? `已跳过 ${malformedCount} 条无效记录` : '',
      rawEventCount: events.length
    };
  }

  private collectItems(
    result: SourceFetchResult,
    items: ContinuityItem[],
    expired: ContinuityItem[]
  ): void {
    for (const item of result.items) {
      if (this.findItemById(items, item.record.id) === null) items.push(item);
    }
    for (const item of result.expired) {
      if (this.findItemById(expired, item.record.id) === null) expired.push(item);
    }
  }

  private findItemById(
    items: ContinuityItem[],
    id: string
  ): ContinuityItem | null {
    for (const item of items) {
      if (item.record.id === id) return item;
    }
    return null;
  }

  private latestItem(items: ContinuityItem[]): ContinuityItem | null {
    if (items.length === 0) return null;
    let latest: ContinuityItem = items[0];
    for (const item of items) {
      if (item.record.createdAt > latest.record.createdAt) latest = item;
    }
    return latest;
  }

  private async completeHandoff(
    record: ContinuityRecordV1,
    recordSource: ContinuitySource,
    recordEpoch: number,
    successStatus: string
  ): Promise<void> {
    await this.addConsumedId(record.id);
    this.pushedRecord = null;
    this.state = ContinuityViewState.SUCCESS;
    this.status = successStatus;
    this.source = recordSource;
    this.successAt = Date.now();
    this.lastSuccessTitle = record.title;
    this.lastSuccessRecord = record;
    this.lastSuccessSource = this.source;
    this.lastSuccessActionState = this.actionState;
    this.record = record;
    this.lastError = '';
    this.ackPending = true;
    this.ackConfirmed = false;
    const acked: boolean = await this.ackRecord(record, recordSource, recordEpoch);
    this.ackPending = false;
    this.ackConfirmed = acked;
    if (!acked) this.status = `${successStatus} · 确认未送达`;
    this.opening = false;
    if (this.active) this.scheduleNext(POLL_READY_MS);
    hilog.info(DOMAIN, TAG, 'continuity handed off id=%{public}s source=%{public}s',
      record.id, sourceName(this.source));
  }

  private async waitForFetchIdle(timeoutMs: number): Promise<void> {
    const startedAt: number = Date.now();
    while (this.inFlight && Date.now() - startedAt < timeoutMs) {
      await new Promise<void>((resolve: () => void) => {
        setTimeout(resolve, 100);
      });
    }
  }

  private cancelActiveRequest(): void {
    const requests: http.HttpRequest[] = this.activeRequests.slice();
    this.activeRequests = [];
    for (const request of requests) {
      try {
        request.destroy();
      } catch {
        // The request may already have completed.
      }
    }
  }

  private async ackRecord(
    record: ContinuityRecordV1,
    recordSource: ContinuitySource,
    recordEpoch: number
  ): Promise<boolean> {
    if (record === null) return false;
    if (recordSource === ContinuitySource.DIRECT) {
      const removed: boolean = HuaweiContinuityStore.shared.ack(record.id);
      hilog.info(DOMAIN, TAG,
        'continuity local ack id=%{public}s removed=%{public}s',
        record.id, removed ? 'true' : 'false');
      return true;
    }
    const directBody: string = JSON.stringify({
      deviceId: this.config.deviceId,
      epoch: recordEpoch,
      eventId: record.id
    } as ContinuityAckBody);
    try {
      await this.request(
        http.RequestMethod.POST,
        `${normalizeBaseURL(this.config.baseURL)}/continuity/ack`,
        this.config.token,
        directBody
      );
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'continuity ack failed: %{public}s',
        this.errorMessage(error));
      return false;
    }
  }

  private request(
    method: http.RequestMethod,
    url: string,
    bearerToken: string,
    body?: string,
    readTimeoutMs: number = 8000
  ): Promise<string> {
    return new Promise((resolve, reject) => {
      const req = http.createHttp();
      const header: Record<string, string> = {
        'Accept': 'application/json',
        'Content-Type': 'application/json'
      };
      if (bearerToken.length > 0) {
        header['Authorization'] = `Bearer ${bearerToken}`;
      }
      const options: http.HttpRequestOptions = {
        method,
        header,
        readTimeout: readTimeoutMs,
        connectTimeout: 5000
      };
      if (body !== undefined) options.extraData = body;
      this.activeRequests.push(req);
      req.request(url, options)
        .then((response) => {
          const text: string =
            typeof response.result === 'string' ? response.result : '';
          if (response.responseCode >= 200 && response.responseCode < 300) {
            resolve(text);
          } else {
            reject(new Error(`HTTP ${response.responseCode}: ` +
              text.substring(0, 160)));
          }
        })
        .catch((error: Error) => reject(error))
        .finally(() => {
          req.destroy();
          this.activeRequests = this.activeRequests.filter(
            (item: http.HttpRequest) => item !== req
          );
        });
    });
  }

  private async loadConfig(): Promise<ContinuityConfig> {
    if (this.context === null) return this.config;
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      return {
        enabled: await store.get(KEY_ENABLED, false) as boolean,
        directHost: await store.get(KEY_DIRECT_HOST, '') as string,
        directPort: await store.get(KEY_DIRECT_PORT, 18081) as number,
        directToken: await store.get(KEY_DIRECT_TOKEN, '') as string,
        baseURL: await store.get(KEY_BASE, '') as string,
        token: await store.get(KEY_TOKEN, '') as string,
        deviceId: await store.get(KEY_DEVICE, 'huawei-demo') as string
      };
    } catch (error) {
      this.lastError = this.errorMessage(error);
      return this.config;
    }
  }

  private async loadNumber(key: string, fallback: number): Promise<number> {
    if (this.context === null) return fallback;
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      return await store.get(key, fallback) as number;
    } catch {
      return fallback;
    }
  }

  private async saveCursor(key: string, value: number): Promise<void> {
    if (this.context === null) return;
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      await store.put(key, value);
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'save continuity cursor failed: %{public}s',
        this.errorMessage(error));
    }
  }

  private async loadConsumedIds(): Promise<string[]> {
    if (this.context === null) return [];
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      const raw: string = await store.get(KEY_CONSUMED_IDS, '[]') as string;
      const parsed: string[] = JSON.parse(raw) as string[];
      return Array.isArray(parsed) ? parsed.slice(0, MAX_CONSUMED_IDS) : [];
    } catch {
      return [];
    }
  }

  private async addConsumedId(id: string): Promise<void> {
    if (this.consumedIds.indexOf(id) >= 0) return;
    this.consumedIds.unshift(id);
    if (this.consumedIds.length > MAX_CONSUMED_IDS) {
      this.consumedIds = this.consumedIds.slice(0, MAX_CONSUMED_IDS);
    }
    await this.saveConsumedIds();
  }

  private async loadNotifiedIds(): Promise<string[]> {
    if (this.context === null) return [];
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      const raw: string = await store.get(KEY_NOTIFIED_IDS, '[]') as string;
      const parsed: string[] = JSON.parse(raw) as string[];
      return Array.isArray(parsed) ? parsed.slice(0, MAX_CONSUMED_IDS) : [];
    } catch {
      return [];
    }
  }

  private async notifyNewRecord(record: ContinuityRecordV1): Promise<void> {
    if (this.context === null || this.notifiedIds.indexOf(record.id) >= 0) {
      return;
    }
    const published: boolean =
      await ContinuityNotifier.shared.publish(this.context, record);
    if (!published) return;
    this.notifiedIds.unshift(record.id);
    if (this.notifiedIds.length > MAX_CONSUMED_IDS) {
      this.notifiedIds = this.notifiedIds.slice(0, MAX_CONSUMED_IDS);
    }
    await this.saveNotifiedIds();
  }

  private async enrichAndNotifyDirect(
    record: ContinuityRecordV1
  ): Promise<void> {
    await this.enrichRecordPosition(record);
    this.prepareAction(record);
    if (this.record !== null && this.record.id === record.id) {
      this.state = ContinuityViewState.READY;
      this.status = 'iPhone 已推送到华为 18081';
    }
    if (this.context !== null &&
      this.notifiedIds.indexOf(record.id) >= 0) {
      await ContinuityNotifier.shared.publish(this.context, record);
    } else {
      await this.notifyNewRecord(record);
    }
  }

  private async loadPersistedDirectRecord(): Promise<ContinuityRecordV1 | null> {
    if (this.context === null) return null;
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      const raw: string = await store.get(KEY_DIRECT_RECORD, '') as string;
      if (raw.length === 0) return null;
      const event: ContinuityWireEvent =
        JSON.parse(raw) as ContinuityWireEvent;
      return continuityRecordFromWire(event, this.config.deviceId.trim());
    } catch {
      return null;
    }
  }

  private async savePersistedDirectRecord(body: string): Promise<void> {
    if (this.context === null) return;
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      await store.put(KEY_DIRECT_RECORD, body);
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG,
        'save persistent direct record failed: %{public}s',
        this.errorMessage(error));
    }
  }

  private async saveNotifiedIds(): Promise<void> {
    if (this.context === null) return;
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      await store.put(KEY_NOTIFIED_IDS, JSON.stringify(this.notifiedIds));
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'save continuity notification receipt failed: %{public}s',
        this.errorMessage(error));
    }
  }

  private async saveConsumedIds(): Promise<void> {
    if (this.context === null) return;
    try {
      const store = await preferences.getPreferences(this.context, PREF_NAME);
      await store.put(KEY_CONSUMED_IDS, JSON.stringify(this.consumedIds));
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'save continuity receipt failed: %{public}s',
        this.errorMessage(error));
    }
  }

  private recordAlreadyHandled(id: string): boolean {
    return this.consumedIds.indexOf(id) >= 0;
  }

  private recentSuccess(): boolean {
    return this.successAt > 0 &&
      Date.now() - this.successAt < SUCCESS_VISIBLE_MS &&
      this.lastSuccessTitle.length > 0;
  }

  private keepSuccessVisible(): boolean {
    if (this.actionState === ContentActionState.SUCCESS &&
      this.downloadedPath.length > 0) {
      return true;
    }
    if (this.actionState === ContentActionState.SUCCESS &&
      this.decision !== null &&
      this.decision.route === RouteKind.COPY_OTP &&
      this.otpExpiresAt > Date.now()) {
      return true;
    }
    return this.recentSuccess();
  }

  private scheduleNext(delay: number): void {
    this.clearTimer();
    if (!this.active) return;
    let effectiveDelay: number = delay;
    if (this.backgrounded) {
      if (this.relayLongPollIdle) {
        effectiveDelay = 0;
      } else {
        effectiveDelay = Math.max(effectiveDelay, POLL_BACKGROUND_MS);
      }
      if (this.relayFastEmpty) {
        effectiveDelay = Math.max(effectiveDelay, POLL_FAST_EMPTY_GUARD_MS);
      }
    }
    this.timer = setTimeout(() => {
      this.timer = -1;
      this.refreshNow(false);
    }, effectiveDelay);
  }

  private clearTimer(): void {
    if (this.timer !== -1) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
  }

  private nextRetryDelay(): number {
    const delay: number = Math.max(
      POLL_RETRY_MIN_MS,
      Math.min(POLL_RETRY_MAX_MS, this.retryDelayMs * 2)
    );
    return delay;
  }

  private combineErrors(
    direct: SourceFetchResult,
    relay: SourceFetchResult
  ): string {
    const parts: string[] = [];
    if (direct.configured && direct.error.length > 0) {
      parts.push(`局域网：${direct.error}`);
    }
    if (relay.configured && relay.error.length > 0) {
      parts.push(`中继：${relay.error}`);
    }
    return parts.join('；');
  }

  private contextConfigured(): boolean {
    return this.context !== null;
  }

  private errorKind(error: Object): string {
    const message: string = this.errorMessage(error).toLowerCase();
    if (message.startsWith('http ') || message.indexOf('json') >= 0 ||
      message.indexOf('parse') >= 0 || message.indexOf('syntax') >= 0) {
      return 'error';
    }
    return 'offline';
  }

  private errorMessage(error: Object): string {
    const message: string = (error as Error).message;
    return message !== undefined && message.length > 0 ? message : `${error}`;
  }
}

function sourceName(source: ContinuitySource): string {
  if (source === ContinuitySource.DIRECT) return 'direct';
  if (source === ContinuitySource.RELAY) return 'relay';
  return 'none';
}
