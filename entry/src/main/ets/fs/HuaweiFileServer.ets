import { socket, http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { fileIo as fs, Environment } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  chooseLocalIP,
  getLanCandidates,
  isMountAddressForPeer,
  isSameSubnet,
  LanAddressInfo
} from '../continuity/LanAddress';

const DOMAIN: number = 0x0003;
const TAG: string = 'XHBR-FILES';

const TOKEN: string = 'xhbr2026';
const MAX_HEAD: number = 64 * 1024;
const IO_CHUNK: number = 128 * 1024;
const MAX_PUT_CHUNK: number = 8 * 1024 * 1024;

const SHARED_DIR_NAME: string = '华为共享';

export class HsRoot {
  id: string = '';
  name: string = '';
  readOnly: boolean = false;
  builtin: boolean = true;
  path: string = '';
}

interface HsRootJson {
  id: string;
  name: string;
  readOnly: boolean;
  builtin: boolean;
}

interface HsEntryJson {
  name: string;
  path: string;
  isDir: boolean;
  size: number;
  mtime: number;
  kind: string;
  ext: string;
  thumb: boolean;
  downloading: boolean;
}

interface HsCaps {
  read: boolean;
  write: boolean;
  range: boolean;
  thumb: boolean;
  upload: boolean;
  maxChunk: number;
}

export class HsFileHealth {
  host: string = '';
  ok: boolean = false;
  statusCode: number = 0;
  latencyMs: number = 0;
  error: string = '';
}

export class HsNetworkStatus {
  running: boolean = false;
  ip: string = '';
  address: string = '';
  baseUrl: string = '';
  healthOk: boolean = false;
  healthText: string = '';
  candidates: string = '';
}

interface HsPingResp {
  ok: boolean;
  app: string;
  version: number;
  roots: HsRootJson[];
  capabilities: HsCaps;
}

interface HsPingHealth {
  ok: boolean;
  app: string;
}

interface HsRootsResp {
  ok: boolean;
  roots: HsRootJson[];
}

interface HsListResp {
  ok: boolean;
  root: string;
  path: string;
  total: number;
  nextOffset: number;
  entries: HsEntryJson[];
}

interface HsEntryResp {
  ok: boolean;
  entry: HsEntryJson;
}

interface HsSimpleResp {
  ok: boolean;
}

interface HsErrorResp {
  ok: boolean;
  code: string;
  error: string;
}

class HttpHead {
  method: string = 'GET';
  target: string = '';
  path: string = '';
  query: Map<string, string> = new Map<string, string>();
  contentLength: number = 0;
  range: string = '';
  keepAlive: boolean = true;
}

class HsClient {
  conn: socket.TCPSocketConnection;
  id: number = 0;
  buf: Uint8Array = new Uint8Array(0);
  busy: boolean = false;
  closed: boolean = false;
  received: number = 0;
  handled: number = 0;

  constructor(conn: socket.TCPSocketConnection, id: number) {
    this.conn = conn;
    this.id = id;
  }
}

class Resolved {
  root: HsRoot;
  relative: string;
  full: string;

  constructor(root: HsRoot, relative: string, full: string) {
    this.root = root;
    this.relative = relative;
    this.full = full;
  }
}

function bytesOf(chunk: ArrayBuffer): Uint8Array {
  return new Uint8Array(chunk);
}

function appendBytes(a: Uint8Array, b: Uint8Array): Uint8Array {
  if (a.length === 0) return b;
  if (b.length === 0) return a;
  const out: Uint8Array = new Uint8Array(a.length + b.length);
  out.set(a, 0);
  out.set(b, a.length);
  return out;
}

function copyBytes(view: Uint8Array): ArrayBuffer {
  const out: ArrayBuffer = new ArrayBuffer(view.length);
  new Uint8Array(out).set(view);
  return out;
}

function sliceFrom(view: Uint8Array, from: number): Uint8Array {
  const length: number = view.length > from ? view.length - from : 0;
  const out: Uint8Array = new Uint8Array(length);
  if (length > 0) {
    out.set(view.subarray(from, view.length), 0);
  }
  return out;
}

function headerEnd(data: Uint8Array): number {
  for (let i = 0; i + 3 < data.length; i++) {
    if (data[i] === 13 && data[i + 1] === 10 && data[i + 2] === 13 && data[i + 3] === 10) {
      return i;
    }
  }
  return -1;
}

/** HTTP 头一律 ASCII，逐字节还原即可，不必经过 UTF-8 解码。 */
function asciiOf(data: Uint8Array): string {
  let text: string = '';
  for (let i = 0; i < data.length; i++) {
    text += String.fromCharCode(data[i]);
  }
  return text;
}

function utf8Length(text: string): number {
  let total: number = 0;
  for (let i = 0; i < text.length; i++) {
    const code: number = text.charCodeAt(i);
    if (code < 0x80) {
      total += 1;
    } else if (code < 0x800) {
      total += 2;
    } else if (code >= 0xD800 && code <= 0xDBFF) {
      total += 4;
      i++;
    } else {
      total += 3;
    }
  }
  return total;
}

function toInt(value: string | undefined, fallback: number): number {
  if (value === undefined) return fallback;
  const parsed: number = parseInt(value, 10);
  if (isNaN(parsed)) return fallback;
  return parsed;
}

function reasonOf(code: number): string {
  switch (code) {
    case 200: return 'OK';
    case 206: return 'Partial Content';
    case 400: return 'Bad Request';
    case 401: return 'Unauthorized';
    case 403: return 'Forbidden';
    case 404: return 'Not Found';
    case 405: return 'Method Not Allowed';
    case 409: return 'Conflict';
    case 415: return 'Unsupported Media Type';
    case 500: return 'Internal Server Error';
    case 507: return 'Insufficient Storage';
    default: return 'OK';
  }
}

function parseQuery(target: string): Map<string, string> {
  const result: Map<string, string> = new Map<string, string>();
  const mark: number = target.indexOf('?');
  if (mark < 0) return result;
  const raw: string = target.substring(mark + 1);
  const parts: string[] = raw.split('&');
  for (let i = 0; i < parts.length; i++) {
    const piece: string = parts[i];
    if (piece.length === 0) continue;
    const eq: number = piece.indexOf('=');
    const rawKey: string = eq < 0 ? piece : piece.substring(0, eq);
    const rawValue: string = eq < 0 ? '' : piece.substring(eq + 1);
    let key: string = rawKey;
    let value: string = rawValue;
    try {
      key = decodeURIComponent(rawKey);
      value = decodeURIComponent(rawValue);
    } catch {
      key = rawKey;
      value = rawValue;
    }
    result.set(key, value.replace(/\+/g, ' '));
  }
  return result;
}

/** 用消息前缀代替自定义 Error 子类，ArkTS 下 instanceof 与跨模块错误都更稳。 */
function badPathError(message: string): Error {
  return new Error('BAD_PATH: ' + message);
}

export class HuaweiFileServer {
  private static inst: HuaweiFileServer = new HuaweiFileServer();
  private static httpDate: Date = new Date(0);

  static shared(): HuaweiFileServer {
    return HuaweiFileServer.inst;
  }

  private constructor() {
    AppStorage.setOrCreate('xhbrHwServerRunning', false);
    AppStorage.setOrCreate('xhbrHwServerError', '');
    AppStorage.setOrCreate('xhbrHwServerAddress', '');
    AppStorage.setOrCreate('xhbrHwServerBaseUrl', '');
    AppStorage.setOrCreate('xhbrHwServerHealthOk', false);
    AppStorage.setOrCreate('xhbrHwServerHealth', '');
    AppStorage.setOrCreate('xhbrHwServerCandidates', '');
  }

  private server: socket.TCPSocketServer | null = null;
  private clients: Map<number, HsClient> = new Map<number, HsClient>();
  private roots: HsRoot[] = [];
  private running: boolean = false;
  private startTask: Promise<void> | null = null;
  private networkStatusTask: Promise<HsNetworkStatus> | null = null;
  private errorText: string = '';
  private serial: number = 0;
  // The clipboard receiver owns 18082. The Huawei file service has its own
  // port so both features can be reasoned about independently.
  private portNum: number = 18085;
  private requestCount: number = 0;
  private emptyRoots: HsRoot[] = [];

  isRunning(): boolean {
    return this.running && this.server !== null;
  }

  lastError(): string {
    return this.errorText;
  }

  port(): number {
    return this.portNum;
  }

  token(): string {
    return TOKEN;
  }

  pingUrl(baseUrl: string): string {
    return baseUrl + '/v1/fs/ping?t=' + encodeURIComponent(TOKEN);
  }

  requests(): number {
    return this.requestCount;
  }

  rootList(): HsRoot[] {
    return this.roots;
  }

  sharedRootPath(): string {
    for (let i = 0; i < this.roots.length; i++) {
      if (this.roots[i].id === 'shared') return this.roots[i].path;
    }
    return '';
  }

  /**
   * Check the bound socket and probe both loopback and the selected WLAN
   * address. The status is published to AppStorage so every page reads the
   * same service state.
   */
  async refreshNetworkStatus(peerIP: string = ''): Promise<HsNetworkStatus> {
    if (this.networkStatusTask !== null) {
      return this.networkStatusTask;
    }
    const task: Promise<HsNetworkStatus> = this.refreshNetworkStatusNow(peerIP);
    this.networkStatusTask = task;
    try {
      return await task;
    } finally {
      this.networkStatusTask = null;
    }
  }

  private async refreshNetworkStatusNow(peerIP: string): Promise<HsNetworkStatus> {
    const status = new HsNetworkStatus();
    status.running = await this.verifyRunning();

    let candidates: LanAddressInfo[] = [];
    try {
      candidates = await getLanCandidates();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[XHBR] hw LAN candidate scan failed: %{public}s',
        (e as Error).message);
    }
    const trustedPeerIP: string = this.trustedPeerIP(peerIP);
    status.candidates = this.describeCandidates(candidates, trustedPeerIP);

    if (!status.running) {
      status.healthText = this.errorText.length > 0 ? this.errorText : '服务未启动';
      this.publishNetworkStatus(status);
      return status;
    }

    if (trustedPeerIP.length === 0) {
      status.healthOk = false;
      status.healthText = '未获取 iPhone 地址，无法确认同网段';
      this.publishNetworkStatus(status);
      hilog.warn(DOMAIN, TAG,
        '[XHBR] hw mount blocked: no trusted peer ip raw=%{public}s', peerIP);
      return status;
    }

    const eligible: LanAddressInfo[] = candidates.filter(
      (candidate: LanAddressInfo): boolean =>
        isMountAddressForPeer(candidate.ip, trustedPeerIP)
    );
    let selectedIP: string = '';
    try {
      selectedIP = await chooseLocalIP(trustedPeerIP);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[XHBR] hw LAN address selection failed: %{public}s',
        (e as Error).message);
    }
    if (selectedIP.length === 0 ||
      !isMountAddressForPeer(selectedIP, trustedPeerIP)) {
      selectedIP = eligible.length > 0 ? eligible[0].ip : '';
    }
    if (selectedIP.length === 0) {
      status.healthOk = false;
      status.healthText = '不在同一网段，无法供 iPhone 访问';
      this.publishNetworkStatus(status);
      hilog.warn(DOMAIN, TAG,
        '[XHBR] hw mount blocked peer=%{public}s sameSubnet=none candidates=%{public}s',
        trustedPeerIP, status.candidates);
      return status;
    }
    status.ip = selectedIP;
    status.address = status.ip + ':' + this.portNum;
    status.baseUrl = 'http://' + status.address;

    const loopback: HsFileHealth = await this.probeHealth('127.0.0.1');
    let lan: HsFileHealth = await this.probeHealth(status.ip);
    if (loopback.ok && !lan.ok) {
      for (let i = 0; i < eligible.length; i++) {
        if (eligible[i].ip === status.ip) {
          continue;
        }
        const candidateHealth: HsFileHealth = await this.probeHealth(eligible[i].ip);
        if (candidateHealth.ok) {
          status.ip = eligible[i].ip;
          status.address = status.ip + ':' + this.portNum;
          status.baseUrl = 'http://' + status.address;
          lan = candidateHealth;
          hilog.info(DOMAIN, TAG,
            '[XHBR] hw switched to healthy same-subnet candidate ip=%{public}s if=%{public}s',
            status.ip, eligible[i].interfaceName);
          break;
        }
      }
    }
    status.healthOk = loopback.ok && lan.ok;
    if (!loopback.ok) {
      status.healthText = '本机自检失败：' + loopback.error;
    } else if (!lan.ok) {
      status.healthText = '同网段地址存在，但 ' + status.address + ' 不可达：'
        + lan.error;
    } else {
      status.healthText = 'iPhone 同网段 ' + status.address + ' 健康（'
        + lan.latencyMs + ' ms）';
    }
    this.publishNetworkStatus(status);
    hilog.info(DOMAIN, TAG,
      '[XHBR] hw health peer=%{public}s address=%{public}s ok=%{public}s detail=%{public}s',
      trustedPeerIP, status.address, String(status.healthOk), status.healthText);
    return status;
  }

  async verifyRunning(): Promise<boolean> {
    const server: socket.TCPSocketServer | null = this.server;
    if (server === null) {
      this.publishState(false, this.running ? '18085 监听对象已丢失' : this.errorText);
      return false;
    }
    try {
      const state: socket.SocketStateBase = await server.getState();
      const alive: boolean = state.isBound && !state.isClose;
      if (!alive) {
        this.publishState(false, '18085 监听已失效');
        hilog.error(DOMAIN, TAG, '[XHBR] hw server state lost bound=%{public}s close=%{public}s',
          String(state.isBound), String(state.isClose));
      } else {
        this.running = true;
        AppStorage.setOrCreate('xhbrHwServerRunning', true);
      }
      return alive;
    } catch (e) {
      const message: string = this.describeNetworkError(e as BusinessError);
      this.publishState(false, '读取 18085 监听状态失败：' + message);
      hilog.error(DOMAIN, TAG, '[XHBR] hw server getState failed: %{public}s', message);
      return false;
    }
  }

  async probeHealth(host: string): Promise<HsFileHealth> {
    const health = new HsFileHealth();
    health.host = host;
    const startedAt: number = Date.now();
    const client: http.HttpRequest = http.createHttp();
    try {
      const url: string = 'http://' + host + ':' + this.portNum
        + '/v1/fs/ping?t=' + encodeURIComponent(TOKEN);
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        connectTimeout: 2500,
        readTimeout: 2500,
        expectDataType: http.HttpDataType.STRING
      };
      const response: http.HttpResponse = await client.request(url, options);
      health.statusCode = response.responseCode;
      const raw: string | Object | ArrayBuffer = response.result;
      const text: string = typeof raw === 'string' ? raw : '';
      let app: string = '';
      let bodyOk: boolean = false;
      if (text.length > 0) {
        try {
          const body: HsPingHealth = JSON.parse(text) as HsPingHealth;
          bodyOk = body.ok === true;
          app = body.app ?? '';
        } catch {
          // The status code and raw body below still explain the failure.
        }
      }
      health.ok = response.responseCode === 200 && bodyOk && app === 'huaweifiles';
      if (!health.ok) {
        health.error = 'HTTP ' + response.responseCode
          + (text.length > 0 ? '：' + text.substring(0, 160) : '');
      }
    } catch (e) {
      health.error = this.describeNetworkError(e as BusinessError);
    } finally {
      health.latencyMs = Date.now() - startedAt;
      client.destroy();
    }
    if (health.ok) {
      hilog.info(DOMAIN, TAG, '[XHBR] hw health probe ok host=%{public}s ms=%{public}d',
        host, health.latencyMs);
    } else {
      hilog.warn(DOMAIN, TAG, '[XHBR] hw health probe failed host=%{public}s error=%{public}s',
        host, health.error);
    }
    return health;
  }

  /**
   * 准备根目录。华为共享始终存在；下载 / 文档目录要权限批准后才会出现。
   */
  prepareRoots(ctx: common.Context): void {
    const next: HsRoot[] = [];
    const sharedPath: string = this.ensureDir(ctx.filesDir + '/' + SHARED_DIR_NAME);
    const shared = new HsRoot();
    shared.id = 'shared';
    shared.name = SHARED_DIR_NAME;
    shared.readOnly = false;
    shared.builtin = true;
    shared.path = sharedPath;
    next.push(shared);

    const downloadPath: string = this.tryUserDir(true);
    if (downloadPath.length > 0) {
      const root = new HsRoot();
      root.id = 'download';
      root.name = '下载';
      root.readOnly = false;
      root.builtin = true;
      root.path = downloadPath;
      next.push(root);
    }

    const documentPath: string = this.tryUserDir(false);
    if (documentPath.length > 0) {
      const root = new HsRoot();
      root.id = 'documents';
      root.name = '文档';
      root.readOnly = false;
      root.builtin = true;
      root.path = documentPath;
      next.push(root);
    }

    this.roots = next;
    hilog.info(DOMAIN, TAG, '[XHBR] hw roots=%{public}d shared=%{public}s', next.length, sharedPath);
  }

  async start(ctx: common.Context): Promise<void> {
    if (this.isRunning()) return;
    if (this.startTask !== null) {
      await this.startTask;
      return;
    }
    const task: Promise<void> = this.startListening(ctx);
    this.startTask = task;
    try {
      await task;
    } finally {
      this.startTask = null;
    }
  }

  private async startListening(ctx: common.Context): Promise<void> {
    let created: socket.TCPSocketServer | null = null;
    try {
      const stale: socket.TCPSocketServer | null = this.server;
      if (stale !== null) {
        try {
          await stale.close();
        } catch (error) {
          hilog.warn(DOMAIN, TAG, '[XHBR] hw stale server close failed: %{public}s',
            (error as Error).message);
        }
        if (this.server === stale) {
          this.server = null;
        }
      }
      this.prepareRoots(ctx);
      const listening: socket.TCPSocketServer = socket.constructTCPSocketServerInstance();
      created = listening;
      this.server = listening;
      listening.on('connect', (conn: socket.TCPSocketConnection) => {
        this.accept(conn);
      });
      listening.on('error', (err: BusinessError) => {
        this.handleServerError(listening, err).catch((error: Error) => {
          hilog.warn(DOMAIN, TAG, '[XHBR] hw server error cleanup failed: %{public}s',
            error.message);
        });
      });
      const address: socket.NetAddress = { address: '0.0.0.0', port: this.portNum, family: 1 };
      await listening.listen(address);
      const state: socket.SocketStateBase = await listening.getState();
      if (!state.isBound || state.isClose) {
        throw new Error('listen 返回后 socket 未进入 bound 状态');
      }
      this.publishState(true, '');
      hilog.info(DOMAIN, TAG,
        '[XHBR] hw server listening bind=0.0.0.0 port=%{public}d roots=%{public}d',
        this.portNum, this.roots.length);
    } catch (e) {
      const err: BusinessError = e as BusinessError;
      const message: string = this.describeListenError(err);
      this.publishState(false, message);
      if (created !== null) {
        if (this.server === created) {
          this.server = null;
        }
        try {
          await created.close();
        } catch (closeError) {
          hilog.warn(DOMAIN, TAG, '[XHBR] hw failed server cleanup: %{public}s',
            (closeError as Error).message);
        }
      }
      hilog.error(DOMAIN, TAG,
        '[XHBR] hw server listen failed bind=0.0.0.0 port=%{public}d code=%{public}d message=%{public}s detail=%{public}s',
        this.portNum, err.code, err.message ?? '', message);
      throw new Error(message);
    }
  }

  private async handleServerError(
    server: socket.TCPSocketServer,
    err: BusinessError
  ): Promise<void> {
    const message: string = '18085 服务异常：' + this.describeNetworkError(err);
    hilog.error(DOMAIN, TAG,
      '[XHBR] hw server error code=%{public}d message=%{public}s',
      err.code, err.message ?? '');
    if (this.server === server) {
      this.server = null;
      this.publishState(false, message);
    }
    try {
      await server.close();
    } catch (closeError) {
      hilog.warn(DOMAIN, TAG, '[XHBR] hw error server close failed: %{public}s',
        (closeError as Error).message);
    }
  }

  async stop(): Promise<void> {
    if (this.startTask !== null) {
      try {
        await this.startTask;
      } catch {
        // start() already published the bind failure.
      }
    }
    const server: socket.TCPSocketServer | null = this.server;
    this.server = null;
    const ids: number[] = [];
    this.clients.forEach((client: HsClient) => {
      ids.push(client.id);
    });
    for (let i = 0; i < ids.length; i++) {
      const client: HsClient | undefined = this.clients.get(ids[i]);
      if (client !== undefined) {
        client.closed = true;
        this.clients.delete(ids[i]);
        await this.closeConn(client);
      }
    }
    let closeError: string = '';
    if (server !== null) {
      try {
        await server.close();
      } catch (e) {
        closeError = '停止 18085 失败：' + this.describeNetworkError(e as BusinessError);
        hilog.error(DOMAIN, TAG, '[XHBR] hw server close failed: %{public}s', closeError);
      }
    }
    if (closeError.length > 0) {
      let alive: boolean = false;
      if (server !== null) {
        try {
          const state: socket.SocketStateBase = await server.getState();
          alive = state.isBound && !state.isClose;
        } catch {
          alive = false;
        }
      }
      if (alive) {
        this.server = server;
      }
      this.publishState(alive, closeError);
    } else {
      this.publishState(false, '');
    }
    hilog.info(DOMAIN, TAG, '[XHBR] hw server stopped running=%{public}s',
      String(this.isRunning()));
  }

  // MARK: - 连接

  private accept(conn: socket.TCPSocketConnection): void {
    this.serial++;
    const client = new HsClient(conn, this.serial);
    this.clients.set(client.id, client);
    conn.on('message', (info: socket.SocketMessageInfo) => {
      if (client.closed) return;
      client.buf = appendBytes(client.buf, bytesOf(info.message));
      client.received++;
      this.pump(client);
    });
    conn.on('close', () => {
      client.closed = true;
      this.clients.delete(client.id);
    });
    conn.on('error', () => {
      client.closed = true;
      this.clients.delete(client.id);
    });
  }

  private async closeConn(client: HsClient): Promise<void> {
    try {
      await client.conn.close();
    } catch {
      // 连接可能已经断开
    }
  }

  private async closeClient(client: HsClient): Promise<void> {
    client.closed = true;
    this.clients.delete(client.id);
    await this.closeConn(client);
  }

  private async pump(client: HsClient): Promise<void> {
    if (client.busy || client.closed) return;
    client.busy = true;
    try {
      while (!client.closed) {
        // 处理期间可能又收到新的分片，循环到没有新数据为止。
        client.handled = client.received;
        while (!client.closed) {
          if (client.buf.length === 0) break;
          const end: number = headerEnd(client.buf);
          if (end < 0) {
            if (client.buf.length > MAX_HEAD) {
              await this.sendError(client, 400, 'bad_request', 'header too large', false);
              await this.closeClient(client);
            }
            break;
          }
          const headText: string = asciiOf(client.buf.subarray(0, end));
          const head: HttpHead = this.parseHead(headText);
          const bodyStart: number = end + 4;
          if (head.contentLength > MAX_PUT_CHUNK) {
            await this.sendError(client, 400, 'bad_request', 'body too large', false);
            await this.closeClient(client);
            break;
          }
          const need: number = bodyStart + head.contentLength;
          if (client.buf.length < need) break;
          const body: ArrayBuffer = copyBytes(client.buf.subarray(bodyStart, need));
          client.buf = sliceFrom(client.buf, need);
          await this.dispatch(client, head, body);
          if (!head.keepAlive) {
            await this.closeClient(client);
            break;
          }
        }
        if (client.closed) break;
        if (client.received === client.handled) break;
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[XHBR] hw pump failed: %{public}s', (e as Error).message);
      await this.closeClient(client);
    } finally {
      client.busy = false;
    }
  }

  private parseHead(text: string): HttpHead {
    const head = new HttpHead();
    const lines: string[] = text.split('\r\n');
    if (lines.length > 0) {
      const first: string[] = lines[0].split(' ');
      if (first.length >= 2) {
        head.method = first[0].toUpperCase();
        head.target = first[1];
      }
    }
    const mark: number = head.target.indexOf('?');
    head.path = mark < 0 ? head.target : head.target.substring(0, mark);
    head.query = parseQuery(head.target);
    for (let i = 1; i < lines.length; i++) {
      const line: string = lines[i];
      const colon: number = line.indexOf(':');
      if (colon <= 0) continue;
      const name: string = line.substring(0, colon).trim().toLowerCase();
      const value: string = line.substring(colon + 1).trim();
      if (name === 'content-length') {
        const parsed: number = parseInt(value, 10);
        head.contentLength = isNaN(parsed) || parsed < 0 ? 0 : parsed;
      } else if (name === 'range') {
        head.range = value;
      } else if (name === 'connection') {
        head.keepAlive = value.toLowerCase().indexOf('close') < 0;
      }
    }
    return head;
  }

  // MARK: - 路由

  private async dispatch(client: HsClient, head: HttpHead, body: ArrayBuffer): Promise<void> {
    this.requestCount++;
    const token: string | undefined = head.query.get('t');
    if (token === undefined || token !== TOKEN) {
      await this.sendError(client, 401, 'unauthorized', 'unauthorized', head.method === 'HEAD');
      return;
    }
    try {
      if (head.method === 'GET' || head.method === 'HEAD') {
        const headOnly: boolean = head.method === 'HEAD';
        if (head.path === '/v1/fs/ping') {
          await this.handlePing(client, headOnly);
          return;
        }
        if (head.path === '/v1/fs/roots') {
          await this.handleRoots(client, headOnly);
          return;
        }
        if (head.path === '/v1/fs/list') {
          await this.handleList(client, head.query, headOnly);
          return;
        }
        if (head.path === '/v1/fs/content') {
          await this.handleContent(client, head.query, head.range, headOnly);
          return;
        }
        if (head.path === '/v1/fs/thumb') {
          await this.handleThumb(client, head.query, 0, headOnly);
          return;
        }
        if (head.path === '/v1/fs/preview') {
          await this.handleThumb(client, head.query, toInt(head.query.get('max'), 2048), headOnly);
          return;
        }
        await this.sendError(client, 404, 'not_found', 'not found', headOnly);
        return;
      }
      if (head.method === 'PUT' && head.path === '/v1/fs/content') {
        await this.handleUpload(client, head.query, body);
        return;
      }
      if (head.method === 'POST') {
        if (head.path === '/v1/fs/mkdir') {
          await this.handleMkdir(client, head.query);
          return;
        }
        if (head.path === '/v1/fs/rename') {
          await this.handleRename(client, head.query);
          return;
        }
        if (head.path === '/v1/fs/delete') {
          await this.handleDelete(client, head.query);
          return;
        }
      }
      await this.sendError(client, 405, 'bad_request', 'method not allowed', false);
    } catch (e) {
      if ((e as Error).message.indexOf('BAD_PATH') === 0) {
        await this.sendError(client, 403, 'bad_path', (e as Error).message.substring(9), head.method === 'HEAD');
        return;
      }
      const message: string = (e as Error).message;
      hilog.warn(DOMAIN, TAG, '[XHBR] hw route %{public}s failed: %{public}s', head.path, message);
      if (message.indexOf('NO_ENT') >= 0 || message.indexOf('No such file') >= 0) {
        await this.sendError(client, 404, 'not_found', 'not found', head.method === 'HEAD');
      } else if (message.indexOf('READ_ONLY') >= 0) {
        await this.sendError(client, 403, 'read_only', 'root is read-only', false);
      } else if (message.indexOf('EXIST') >= 0) {
        await this.sendError(client, 409, 'conflict', message, false);
      } else if (message.indexOf('NO_SPACE') >= 0) {
        await this.sendError(client, 507, 'no_space', message, false);
      } else {
        await this.sendError(client, 500, 'internal', message, head.method === 'HEAD');
      }
    }
  }

  private async handlePing(client: HsClient, headOnly: boolean): Promise<void> {
    const caps: HsCaps = {
      read: true,
      write: true,
      range: true,
      thumb: true,
      upload: true,
      maxChunk: MAX_PUT_CHUNK
    };
    const resp: HsPingResp = {
      ok: true,
      app: 'huaweifiles',
      version: 1,
      roots: this.rootJsonList(),
      capabilities: caps
    };
    await this.sendJson(client, 200, resp, headOnly);
  }

  private async handleRoots(client: HsClient, headOnly: boolean): Promise<void> {
    const resp: HsRootsResp = { ok: true, roots: this.rootJsonList() };
    await this.sendJson(client, 200, resp, headOnly);
  }

  private async handleList(client: HsClient, query: Map<string, string>, headOnly: boolean): Promise<void> {
    const target: Resolved = this.resolve(query);
    const offset: number = Math.max(0, toInt(query.get('offset'), 0));
    const limit: number = Math.min(500, Math.max(1, toInt(query.get('limit'), 200)));
    if (!fs.accessSync(target.full)) {
      await this.sendError(client, 404, 'not_found', 'directory not found', headOnly);
      return;
    }
    const stat: fs.Stat = fs.statSync(target.full);
    if (!stat.isDirectory()) {
      await this.sendError(client, 400, 'bad_request', 'not a directory', headOnly);
      return;
    }
    const names: string[] = fs.listFileSync(target.full);
    const entries: HsEntryJson[] = [];
    for (let i = 0; i < names.length; i++) {
      const name: string = names[i];
      if (name.startsWith('.')) continue;
      const entry: HsEntryJson | null = this.entryJson(target, name);
      if (entry !== null) entries.push(entry);
    }
    entries.sort((left: HsEntryJson, right: HsEntryJson): number => {
      if (left.isDir !== right.isDir) return left.isDir ? -1 : 1;
      return left.name.localeCompare(right.name);
    });
    const total: number = entries.length;
    const start: number = Math.min(offset, total);
    const end: number = Math.min(total, start + limit);
    const page: HsEntryJson[] = start < end ? entries.slice(start, end) : [];
    const resp: HsListResp = {
      ok: true,
      root: target.root.id,
      path: target.relative,
      total: total,
      nextOffset: end,
      entries: page
    };
    await this.sendJson(client, 200, resp, headOnly);
  }

  private async handleContent(
    client: HsClient,
    query: Map<string, string>,
    range: string,
    headOnly: boolean
  ): Promise<void> {
    const target: Resolved = this.resolve(query);
    if (!fs.accessSync(target.full)) {
      await this.sendError(client, 404, 'not_found', 'file not found', headOnly);
      return;
    }
    const stat: fs.Stat = fs.statSync(target.full);
    if (stat.isDirectory()) {
      await this.sendError(client, 404, 'not_found', 'file not found', headOnly);
      return;
    }
    const total: number = stat.size;
    let start: number = 0;
    let end: number = total > 0 ? total - 1 : 0;
    let partial: boolean = false;
    const spec: number[] = this.parseRange(range, total);
    if (spec.length === 2) {
      start = spec[0];
      end = spec[1];
      partial = true;
    }
    const length: number = total === 0 ? 0 : end - start + 1;
    const modified: Date = HuaweiFileServer.httpDate;
    modified.setTime(stat.mtime * 1000);
    let extra: string = 'Accept-Ranges: bytes\r\n';
    extra += 'ETag: "' + total + '-' + Math.floor(stat.mtime) + '"\r\n';
    extra += 'Last-Modified: ' + modified.toUTCString() + '\r\n';
    if (partial) {
      extra += 'Content-Range: bytes ' + start + '-' + end + '/' + total + '\r\n';
    }
    await this.sendHead(client, partial ? 206 : 200, this.mimeOfPath(target.full), length, extra);
    if (headOnly || length === 0) return;
    const file: fs.File = fs.openSync(target.full, fs.OpenMode.READ_ONLY);
    try {
      let position: number = start;
      try {
        fs.lseek(file.fd, start, fs.WhenceType.SEEK_SET);
      } catch {
        // 老版本没有 lseek 时退回顺序读
      }
      while (position <= end && !client.closed) {
        const want: number = Math.min(IO_CHUNK, end - position + 1);
        const buffer: ArrayBuffer = new ArrayBuffer(want);
        const got: number = fs.readSync(file.fd, buffer, { offset: 0, length: want });
        if (got <= 0) break;
        const chunk: ArrayBuffer = got === want ? buffer : buffer.slice(0, got);
        await client.conn.send({ data: chunk });
        position += got;
      }
    } finally {
      fs.closeSync(file);
    }
  }

  private async handleThumb(
    client: HsClient,
    query: Map<string, string>,
    maxSideRaw: number,
    headOnly: boolean
  ): Promise<void> {
    const target: Resolved = this.resolve(query);
    if (!fs.accessSync(target.full)) {
      await this.sendError(client, 404, 'not_found', 'thumbnail unavailable', headOnly);
      return;
    }
    const stat: fs.Stat = fs.statSync(target.full);
    if (stat.isDirectory()) {
      await this.sendError(client, 404, 'not_found', 'thumbnail unavailable', headOnly);
      return;
    }
    const size: number = Math.min(4096, Math.max(64, toInt(query.get('size'), 256)));
    const maxSide: number = maxSideRaw > 0 ? maxSideRaw : size;
    let data: ArrayBuffer | null = null;
    try {
      data = await this.renderJpeg(target.full, maxSide, 80);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[XHBR] hw thumb failed: %{public}s', (e as Error).message);
    }
    if (data === null) {
      await this.sendError(client, 415, 'unsupported', 'thumbnail unavailable', headOnly);
      return;
    }
    await this.sendHead(client, 200, 'image/jpeg', data.byteLength, 'Cache-Control: no-store\r\n');
    if (!headOnly && data.byteLength > 0) {
      await client.conn.send({ data: data });
    }
  }

  private async handleUpload(client: HsClient, query: Map<string, string>, body: ArrayBuffer): Promise<void> {
    const target: Resolved = this.resolve(query, true);
    if (target.root.readOnly) {
      await this.sendError(client, 403, 'read_only', 'root is read-only', false);
      return;
    }
    const offset: number = Math.max(0, toInt(query.get('offset'), 0));
    const declared: number = toInt(query.get('total'), -1);
    const total: number = declared >= 0 ? declared : offset + body.byteLength;
    const partPath: string = target.full + '.xhbr-part';
    const parent: string = this.parentOf(target.full);
    if (!fs.accessSync(parent)) {
      fs.mkdirSync(parent, true);
    }
    if (offset === 0 && fs.accessSync(partPath)) {
      fs.unlinkSync(partPath);
    }
    const file: fs.File = fs.openSync(partPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE);
    try {
      try {
        fs.lseek(file.fd, offset, fs.WhenceType.SEEK_SET);
      } catch {
        // 顺序写
      }
      if (body.byteLength > 0) {
        fs.writeSync(file.fd, body);
      }
    } finally {
      fs.closeSync(file);
    }
    const done: boolean = offset + body.byteLength >= total;
    if (done) {
      if (fs.accessSync(target.full)) {
        fs.unlinkSync(target.full);
      }
      fs.renameSync(partPath, target.full);
    }
    const resp: HsSimpleResp = { ok: true };
    await this.sendJson(client, 200, resp, false);
  }

  private async handleMkdir(client: HsClient, query: Map<string, string>): Promise<void> {
    const target: Resolved = this.resolve(query, true);
    if (!fs.accessSync(target.full)) {
      fs.mkdirSync(target.full, true);
    }
    const entry: HsEntryJson | null = this.entryJson(target, this.lastNameOf(target.full));
    if (entry === null) {
      await this.sendError(client, 500, 'internal', 'mkdir failed', false);
      return;
    }
    const resp: HsEntryResp = { ok: true, entry: entry };
    await this.sendJson(client, 200, resp, false);
  }

  private async handleRename(client: HsClient, query: Map<string, string>): Promise<void> {
    const target: Resolved = this.resolve(query);
    const name: string = query.get('name') ?? '';
    this.requireName(name);
    const nextPath: string = this.parentOf(target.full) + '/' + name;
    if (fs.accessSync(nextPath)) {
      await this.sendError(client, 409, 'conflict', 'target exists', false);
      return;
    }
    fs.renameSync(target.full, nextPath);
    const moved = new Resolved(target.root, this.relativeOf(target.root, nextPath), nextPath);
    const entry: HsEntryJson | null = this.entryJson(moved, name);
    if (entry === null) {
      await this.sendError(client, 500, 'internal', 'rename failed', false);
      return;
    }
    const resp: HsEntryResp = { ok: true, entry: entry };
    await this.sendJson(client, 200, resp, false);
  }

  private async handleDelete(client: HsClient, query: Map<string, string>): Promise<void> {
    const target: Resolved = this.resolve(query);
    if (target.relative.length === 0) {
      await this.sendError(client, 403, 'forbidden', 'cannot delete root', false);
      return;
    }
    if (!fs.accessSync(target.full)) {
      await this.sendError(client, 404, 'not_found', 'not found', false);
      return;
    }
    const stat: fs.Stat = fs.statSync(target.full);
    if (stat.isDirectory()) {
      const children: string[] = fs.listFileSync(target.full);
      if (children.length > 0) {
        await this.sendError(client, 409, 'conflict', 'directory is not empty', false);
        return;
      }
      fs.rmdirSync(target.full);
    } else {
      fs.unlinkSync(target.full);
    }
    const resp: HsSimpleResp = { ok: true };
    await this.sendJson(client, 200, resp, false);
  }

  // MARK: - 路径

  private resolve(query: Map<string, string>, allowMissing: boolean = false): Resolved {
    const rootId: string = query.get('root') ?? 'shared';
    let root: HsRoot | null = null;
    for (let i = 0; i < this.roots.length; i++) {
      if (this.roots[i].id === rootId) {
        root = this.roots[i];
        break;
      }
    }
    if (root === null) {
      throw badPathError('root not found');
    }
    const raw: string = query.get('path') ?? '';
    const relative: string = this.normalizeRelative(raw);
    const full: string = relative.length === 0 ? root.path : root.path + '/' + relative;
    const base: string = root.path;
    if (full !== base && !full.startsWith(base + '/')) {
      throw badPathError('path escapes root');
    }
    if (!allowMissing && !fs.accessSync(full)) {
      // 交给 dispatch 映射成 404，而不是 403。
      throw new Error('NO_ENT: ' + relative);
    }
    return new Resolved(root, relative, full);
  }

  private normalizeRelative(raw: string): string {
    if (raw.indexOf('\0') >= 0) throw badPathError('null byte');
    if (raw.indexOf('\\') >= 0) throw badPathError('backslash');
    if (raw.startsWith('/')) throw badPathError('absolute path');
    const parts: string[] = raw.split('/');
    const kept: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const piece: string = parts[i];
      if (piece.length === 0 || piece === '.') continue;
      if (piece === '..') throw badPathError('dotdot');
      kept.push(piece);
    }
    return kept.join('/');
  }

  private requireName(name: string): void {
    if (name.length === 0 || name === '.' || name === '..') {
      throw badPathError('bad name');
    }
    if (name.indexOf('/') >= 0 || name.indexOf('\\') >= 0 || name.indexOf('\0') >= 0) {
      throw badPathError('bad name');
    }
  }

  private parentOf(full: string): string {
    const idx: number = full.lastIndexOf('/');
    return idx <= 0 ? full : full.substring(0, idx);
  }

  private lastNameOf(full: string): string {
    const idx: number = full.lastIndexOf('/');
    return idx < 0 ? full : full.substring(idx + 1);
  }

  private relativeOf(root: HsRoot, full: string): string {
    if (full === root.path) return '';
    if (!full.startsWith(root.path + '/')) return '';
    return full.substring(root.path.length + 1);
  }

  private parseRange(range: string, total: number): number[] {
    if (range.length === 0 || !range.startsWith('bytes=') || total <= 0) return [];
    const spec: string = range.substring(6).trim();
    const dash: number = spec.indexOf('-');
    if (dash < 0) return [];
    const left: string = spec.substring(0, dash).trim();
    const right: string = spec.substring(dash + 1).trim();
    let start: number = 0;
    let end: number = total - 1;
    if (left.length === 0) {
      const suffix: number = toInt(right, 0);
      if (suffix <= 0) return [];
      start = Math.max(0, total - suffix);
    } else {
      start = toInt(left, 0);
      if (right.length > 0) {
        end = Math.min(total - 1, toInt(right, total - 1));
      }
    }
    if (start > end || start >= total) return [];
    return [start, end];
  }

  // MARK: - 条目

  private entryJson(target: Resolved, name: string): HsEntryJson | null {
    const full: string = target.relative.length === 0
      ? target.root.path + '/' + name
      : target.root.path + '/' + target.relative + '/' + name;
    let stat: fs.Stat;
    try {
      stat = fs.statSync(full);
    } catch {
      return null;
    }
    const isDir: boolean = stat.isDirectory();
    const relative: string = target.relative.length === 0 ? name : target.relative + '/' + name;
    const entry: HsEntryJson = {
      name: name,
      path: relative,
      isDir: isDir,
      size: isDir ? 0 : stat.size,
      mtime: Math.floor(stat.mtime * 1000),
      kind: this.kindOf(name, isDir),
      ext: this.extensionOf(name),
      thumb: !isDir && this.kindOf(name, isDir) === 'image',
      downloading: false
    };
    return entry;
  }

  private rootJsonList(): HsRootJson[] {
    const list: HsRootJson[] = [];
    for (let i = 0; i < this.roots.length; i++) {
      const root: HsRoot = this.roots[i];
      const json: HsRootJson = {
        id: root.id,
        name: root.name,
        readOnly: root.readOnly,
        builtin: root.builtin
      };
      list.push(json);
    }
    return list;
  }

  private extensionOf(name: string): string {
    const dot: number = name.lastIndexOf('.');
    if (dot <= 0 || dot === name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  private kindOf(name: string, isDir: boolean): string {
    if (isDir) return 'dir';
    const ext: string = this.extensionOf(name);
    if (this.inSet(ext, 'jpg jpeg png gif heic heif webp bmp tif tiff')) return 'image';
    if (this.inSet(ext, 'mp4 mov m4v avi mkv webm 3gp ts')) return 'video';
    if (this.inSet(ext, 'mp3 m4a wav aac flac ogg amr')) return 'audio';
    if (ext === 'pdf') return 'pdf';
    if (this.inSet(ext, 'txt md csv json log xml html htm js ts css yml yaml ini')) return 'text';
    if (this.inSet(ext, 'zip rar 7z tar gz bz2 xz')) return 'archive';
    if (this.inSet(ext, 'doc docx xls xlsx ppt pptx pages numbers key')) return 'doc';
    return 'file';
  }

  private inSet(value: string, set: string): boolean {
    if (value.length === 0) return false;
    return (' ' + set + ' ').indexOf(' ' + value + ' ') >= 0;
  }

  private mimeOfPath(full: string): string {
    const name: string = this.lastNameOf(full);
    const ext: string = this.extensionOf(name);
    switch (this.kindOf(name, false)) {
      case 'image': return 'image/*';
      case 'video': return 'video/*';
      case 'audio': return 'audio/*';
      case 'pdf': return 'application/pdf';
      case 'text': return 'text/plain; charset=utf-8';
      case 'archive': return 'application/zip';
      case 'doc': return 'application/octet-stream';
      default: return ext.length > 0 ? 'application/octet-stream' : 'application/octet-stream';
    }
  }

  // MARK: - 图片

  private async renderJpeg(path: string, maxSide: number, quality: number): Promise<ArrayBuffer> {
    const source: image.ImageSource = image.createImageSource(path);
    let pixmap: image.PixelMap | null = null;
    try {
      const info: image.ImageInfo = await source.getImageInfo();
      let width: number = info.size.width;
      let height: number = info.size.height;
      if (width <= 0 || height <= 0) {
        width = maxSide;
        height = maxSide;
      }
      const scale: number = Math.min(1, maxSide / Math.max(width, height));
      const options: image.DecodingOptions = {
        desiredSize: {
          width: Math.max(1, Math.floor(width * scale)),
          height: Math.max(1, Math.floor(height * scale))
        }
      };
      pixmap = await source.createPixelMap(options);
      const packer: image.ImagePacker = image.createImagePacker();
      try {
        const packOptions: image.PackingOption = { format: 'image/jpeg', quality: quality };
        return await packer.packToData(pixmap, packOptions);
      } finally {
        packer.release();
      }
    } finally {
      if (pixmap !== null) {
        pixmap.release();
      }
      source.release();
    }
  }

  // MARK: - 输出

  private async sendHead(
    client: HsClient,
    code: number,
    contentType: string,
    contentLength: number,
    extra: string
  ): Promise<void> {
    const header: string = 'HTTP/1.1 ' + code + ' ' + reasonOf(code) + '\r\n'
      + 'Content-Type: ' + contentType + '\r\n'
      + 'Content-Length: ' + contentLength + '\r\n'
      + 'Connection: keep-alive\r\n'
      + extra
      + '\r\n';
    await client.conn.send({ data: header });
  }

  private async sendJson(client: HsClient, code: number, payload: Object, headOnly: boolean): Promise<void> {
    const text: string = JSON.stringify(payload);
    const length: number = utf8Length(text);
    await this.sendHead(client, code, 'application/json; charset=utf-8', length, 'Cache-Control: no-store\r\n');
    if (!headOnly && length > 0) {
      await client.conn.send({ data: text });
    }
  }

  private async sendError(
    client: HsClient,
    code: number,
    errorCode: string,
    message: string,
    headOnly: boolean
  ): Promise<void> {
    const payload: HsErrorResp = { ok: false, code: errorCode, error: message };
    await this.sendJson(client, code, payload, headOnly);
  }

  // MARK: - 目录

  private ensureDir(path: string): string {
    if (!fs.accessSync(path)) {
      fs.mkdirSync(path, true);
    }
    return path;
  }

  private tryUserDir(download: boolean): string {
    try {
      const path: string = download ? Environment.getUserDownloadDir() : Environment.getUserDocumentDir();
      if (path === undefined || path.length === 0) return '';
      if (!fs.accessSync(path)) return '';
      return path;
    } catch (e) {
      hilog.info(DOMAIN, TAG, '[XHBR] hw user dir %{public}s unavailable: %{public}s',
        download ? 'download' : 'documents', (e as Error).message);
      return '';
    }
  }

  private publishState(running: boolean, error: string): void {
    this.running = running;
    this.errorText = error;
    AppStorage.setOrCreate('xhbrHwServerRunning', running);
    AppStorage.setOrCreate('xhbrHwServerError', error);
    if (!running) {
      AppStorage.setOrCreate('xhbrHwServerAddress', '');
      AppStorage.setOrCreate('xhbrHwServerBaseUrl', '');
      AppStorage.setOrCreate('xhbrHwServerHealthOk', false);
      AppStorage.setOrCreate('xhbrHwServerHealth', '');
    }
  }

  private publishNetworkStatus(status: HsNetworkStatus): void {
    AppStorage.setOrCreate('xhbrHwServerRunning', status.running);
    AppStorage.setOrCreate('xhbrHwServerAddress', status.address);
    AppStorage.setOrCreate('xhbrHwServerBaseUrl', status.baseUrl);
    AppStorage.setOrCreate('xhbrHwServerHealthOk', status.healthOk);
    AppStorage.setOrCreate('xhbrHwServerHealth', status.healthText);
    AppStorage.setOrCreate('xhbrHwServerCandidates', status.candidates);
  }

  private trustedPeerIP(peerIP: string): string {
    const peer: string = peerIP.trim();
    if (peer.length === 0) return '';
    if (peer === '192.168.43.1') {
      hilog.warn(DOMAIN, TAG,
        '[XHBR] hw ignored legacy peer address 192.168.43.1');
      return '';
    }
    if (!isSameSubnet(peer, peer) ||
      peer.startsWith('127.') ||
      peer.startsWith('169.254.') ||
      peer.startsWith('0.')) {
      hilog.warn(DOMAIN, TAG,
        '[XHBR] hw ignored invalid peer address %{public}s', peer);
      return '';
    }
    const firstOctet: number = Number(peer.split('.')[0]);
    if (!Number.isFinite(firstOctet) || firstOctet >= 224) {
      hilog.warn(DOMAIN, TAG,
        '[XHBR] hw ignored non-unicast peer address %{public}s', peer);
      return '';
    }
    return peer;
  }

  private describeCandidates(candidates: LanAddressInfo[], peerIP: string): string {
    let text: string = '';
    for (let i = 0; i < candidates.length; i++) {
      if (text.length > 0) {
        text += ' · ';
      }
      const usable: boolean = isMountAddressForPeer(candidates[i].ip, peerIP);
      text += candidates[i].interfaceName + ' ' + candidates[i].ip;
      if (!usable) {
        text += peerIP.length > 0
          ? '（跨网段/虚拟，已排除）'
          : '（虚拟/CGNAT，已排除）';
      }
    }
    return text;
  }

  private describeNetworkError(err: BusinessError): string {
    const message: string = err.message ?? '';
    if (err.code > 0 && message.length > 0) {
      return '错误码 ' + err.code + '：' + message;
    }
    if (message.length > 0) {
      return message;
    }
    if (err.code > 0) {
      return '错误码 ' + err.code;
    }
    return '未知网络错误';
  }

  private describeListenError(err: BusinessError): string {
    const detail: string = this.describeNetworkError(err);
    if (err.code === 2303198) {
      return '端口 ' + this.portNum + ' 已被占用（' + detail + '）';
    }
    if (err.code === 201) {
      return '无法监听 ' + this.portNum + '：缺少网络权限（' + detail + '）';
    }
    return '无法监听 ' + this.portNum + '（' + detail + '）';
  }
}
