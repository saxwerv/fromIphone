import { common } from '@kit.AbilityKit';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { socket } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { buffer } from '@kit.ArkTS';
import { BleLinkService } from '../BleLinkService';
import { ContinuityNotifier } from './ContinuityNotifier';
import { NearFieldEvent } from '../services/CalendarBridgeClient';
import { SyncSummary } from '../services/LocalCalendarSync';
import { CalendarSyncService } from '../services/CalendarSyncService';

const DOMAIN: number = 0x0007;
const CONTINUITY_TAG: string = 'XHBR-CONTINUITY-DIRECT';
const CLIPBOARD_TAG: string = 'XHBR-CLIPBOARD-DIRECT';
export const CONTINUITY_PORT: number = 18081;
export const CLIPBOARD_PORT: number = 18082;
export const DIRECT_TOKEN: string = 'xhbr2026';
const MAX_HEADER: number = 32 * 1024;
const MAX_JSON_BODY: number = 1024 * 1024;
const MAX_CLIPBOARD_BODY: number = 256 * 1024;
const MAX_CLIPBOARD_TEXT: number = 64 * 1024;
const MAX_HISTORY: number = 20;

export interface ContinuityPushReply {
  status: number;
  body: string;
}

export interface ClipboardPushItem {
  eventId: string;
  kind: string;
  text: string;
  preview: string;
  cursor: number;
  receivedAt: number;
}

interface ParsedHead {
  method: string;
  target: string;
  contentLength: number;
  authorization: string;
}

type DirectRequestHandler = (
  method: string,
  target: string,
  head: ParsedHead,
  body: string
) => Promise<ContinuityPushReply>;

class DirectClient {
  conn: socket.TCPSocketConnection;
  buf: Uint8Array = new Uint8Array(0);
  busy: boolean = false;
  closed: boolean = false;

  constructor(conn: socket.TCPSocketConnection) {
    this.conn = conn;
  }
}

function bytesOf(chunk: ArrayBuffer): Uint8Array {
  return new Uint8Array(chunk);
}

function copyBytes(view: Uint8Array): ArrayBuffer {
  const out: ArrayBuffer = new ArrayBuffer(view.length);
  new Uint8Array(out).set(view);
  return out;
}

function appendBytes(a: Uint8Array, b: Uint8Array): Uint8Array {
  if (a.length === 0) return b;
  if (b.length === 0) return a;
  const out: Uint8Array = new Uint8Array(a.length + b.length);
  out.set(a, 0);
  out.set(b, a.length);
  return out;
}

function sliceFrom(view: Uint8Array, from: number): Uint8Array {
  const length: number = view.length > from ? view.length - from : 0;
  const out: Uint8Array = new Uint8Array(length);
  if (length > 0) out.set(view.subarray(from), 0);
  return out;
}

function headerEnd(data: Uint8Array): number {
  for (let i = 0; i + 3 < data.length; i += 1) {
    if (data[i] === 13 && data[i + 1] === 10 &&
      data[i + 2] === 13 && data[i + 3] === 10) {
      return i;
    }
  }
  return -1;
}

function asciiOf(data: Uint8Array): string {
  let text: string = '';
  for (let i = 0; i < data.length; i += 1) {
    text += String.fromCharCode(data[i]);
  }
  return text;
}

function utf8Length(text: string): number {
  let total: number = 0;
  for (let i = 0; i < text.length; i += 1) {
    const code: number = text.charCodeAt(i);
    if (code < 0x80) total += 1;
    else if (code < 0x800) total += 2;
    else if (code >= 0xD800 && code <= 0xDBFF) {
      total += 4;
      i += 1;
    } else {
      total += 3;
    }
  }
  return total;
}

function parseHead(text: string): ParsedHead {
  const lines: string[] = text.split('\r\n');
  const requestLine: string = lines.length > 0 ? lines[0] : '';
  const parts: string[] = requestLine.split(' ');
  let contentLength: number = 0;
  let authorization: string = '';
  for (let i = 1; i < lines.length; i += 1) {
    const colon: number = lines[i].indexOf(':');
    if (colon <= 0) continue;
    const name: string = lines[i].substring(0, colon).trim().toLowerCase();
    const value: string = lines[i].substring(colon + 1).trim();
    if (name === 'content-length') {
      const parsed: number = Number(value);
      if (Number.isFinite(parsed) && parsed >= 0) contentLength = parsed;
    } else if (name === 'authorization') {
      authorization = value;
    }
  }
  return {
    method: parts.length > 0 ? parts[0].toUpperCase() : '',
    target: parts.length > 1 ? parts[1] : '',
    contentLength,
    authorization
  };
}

function queryValue(query: string, key: string): string {
  if (query.length === 0) return '';
  const parts: string[] = query.split('&');
  for (let i = 0; i < parts.length; i += 1) {
    const eq: number = parts[i].indexOf('=');
    if (eq < 0) continue;
    if (parts[i].substring(0, eq) !== key) continue;
    try {
      return decodeURIComponent(parts[i].substring(eq + 1));
    } catch {
      return parts[i].substring(eq + 1);
    }
  }
  return '';
}

function pathOf(target: string): string {
  const question: number = target.indexOf('?');
  return question >= 0 ? target.substring(0, question) : target;
}

function queryOf(target: string): string {
  const question: number = target.indexOf('?');
  return question >= 0 ? target.substring(question + 1) : '';
}

function authorized(head: ParsedHead, target: string): boolean {
  const header: string = head.authorization.trim();
  if (header.startsWith('Bearer ') &&
    header.substring(7).trim() === DIRECT_TOKEN) {
    return true;
  }
  return queryValue(queryOf(target), 't') === DIRECT_TOKEN;
}

function reasonOf(status: number): string {
  if (status === 200) return 'OK';
  if (status === 202) return 'Accepted';
  if (status === 400) return 'Bad Request';
  if (status === 401) return 'Unauthorized';
  if (status === 404) return 'Not Found';
  if (status === 405) return 'Method Not Allowed';
  if (status === 409) return 'Conflict';
  if (status === 413) return 'Payload Too Large';
  if (status === 415) return 'Unsupported Media Type';
  if (status === 503) return 'Service Unavailable';
  return 'Error';
}

class DirectHttpListener {
  readonly port: number;
  private readonly tag: string;
  private readonly maxBody: number;
  private readonly handler: DirectRequestHandler;
  private server: socket.TCPSocketServer | null = null;
  private clients: Set<DirectClient> = new Set<DirectClient>();
  running: boolean = false;
  lastError: string = '';

  constructor(port: number, tag: string, maxBody: number,
    handler: DirectRequestHandler) {
    this.port = port;
    this.tag = tag;
    this.maxBody = maxBody;
    this.handler = handler;
  }

  async start(): Promise<boolean> {
    if (this.running) return true;
    try {
      const server: socket.TCPSocketServer =
        socket.constructTCPSocketServerInstance();
      this.server = server;
      server.on('connect', (conn: socket.TCPSocketConnection) => {
        this.accept(conn);
      });
      server.on('error', (err: BusinessError) => {
        this.running = false;
        this.lastError = err.message;
        hilog.warn(DOMAIN, this.tag, 'server error %{public}d %{public}s',
          err.code, err.message);
      });
      const address: socket.NetAddress = {
        address: '0.0.0.0',
        port: this.port,
        family: 1
      };
      await server.listen(address);
      this.running = true;
      this.lastError = '';
      hilog.info(DOMAIN, this.tag, 'listener ready port=%{public}d',
        this.port);
      return true;
    } catch (error) {
      this.running = false;
      this.lastError = (error as Error).message;
      hilog.warn(DOMAIN, this.tag, 'listen failed: %{public}s',
        this.lastError);
      return false;
    }
  }

  async stop(): Promise<void> {
    const server: socket.TCPSocketServer | null = this.server;
    this.server = null;
    this.running = false;
    const clients: DirectClient[] = [];
    this.clients.forEach((client: DirectClient) => clients.push(client));
    for (let i = 0; i < clients.length; i += 1) {
      await this.closeClient(clients[i]);
    }
    if (server !== null) {
      try {
        await server.close();
      } catch {
        // The system may already have reclaimed the listener.
      }
    }
    hilog.info(DOMAIN, this.tag, 'listener stopped port=%{public}d',
      this.port);
  }

  private accept(conn: socket.TCPSocketConnection): void {
    const client: DirectClient = new DirectClient(conn);
    this.clients.add(client);
    conn.on('message', (info: socket.SocketMessageInfo) => {
      if (client.closed) return;
      client.buf = appendBytes(client.buf, bytesOf(info.message));
      this.pump(client).catch((error: Error) => {
        hilog.warn(DOMAIN, this.tag, 'pump failed: %{public}s', error.message);
      });
    });
    conn.on('close', () => {
      client.closed = true;
      this.clients.delete(client);
    });
    conn.on('error', () => {
      client.closed = true;
      this.clients.delete(client);
    });
  }

  private async pump(client: DirectClient): Promise<void> {
    if (client.busy || client.closed) return;
    client.busy = true;
    try {
      while (!client.closed && client.buf.length > 0) {
        const end: number = headerEnd(client.buf);
        if (end < 0) {
          if (client.buf.length > MAX_HEADER) {
            await this.respond(client, 400,
              JSON.stringify({ ok: false, error: 'header_too_large' }));
          }
          break;
        }
        const head: ParsedHead = parseHead(
          asciiOf(client.buf.subarray(0, end))
        );
        if (head.contentLength > this.maxBody) {
          await this.respond(client, 413,
            JSON.stringify({ ok: false, error: 'payload_too_large' }));
          break;
        }
        const bodyStart: number = end + 4;
        const need: number = bodyStart + head.contentLength;
        if (client.buf.length < need) break;
        const bodyBytes: Uint8Array =
          client.buf.subarray(bodyStart, need);
        client.buf = sliceFrom(client.buf, need);
        const body: string = head.contentLength > 0
          ? buffer.from(copyBytes(bodyBytes)).toString('utf8')
          : '';
        let reply: ContinuityPushReply;
        try {
          reply = await this.handler(head.method, head.target, head, body);
        } catch (error) {
          reply = {
            status: 500,
            body: JSON.stringify({
              ok: false,
              error: (error as Error).message
            })
          };
        }
        await this.respond(client, reply.status, reply.body);
        break;
      }
    } finally {
      client.busy = false;
    }
  }

  private async respond(
    client: DirectClient,
    status: number,
    body: string
  ): Promise<void> {
    if (client.closed) return;
    const head: string = `HTTP/1.1 ${status} ${reasonOf(status)}\r\n` +
      'Content-Type: application/json; charset=utf-8\r\n' +
      `Content-Length: ${utf8Length(body)}\r\n` +
      'Connection: close\r\n' +
      'Cache-Control: no-store\r\n\r\n';
    try {
      await client.conn.send({ data: head });
      if (body.length > 0) {
        await client.conn.send({ data: body });
      }
    } finally {
      await this.closeClient(client);
    }
  }

  private async closeClient(client: DirectClient): Promise<void> {
    client.closed = true;
    this.clients.delete(client);
    try {
      await client.conn.close();
    } catch {
      // Connection may already be gone.
    }
  }
}

/**
 * Huawei-side receiver for iPhone share-extension pushes.
 *
 * Only /v1/continuity/push and /v1/continuity/probe are exposed. The 18081
 * listener is owned by Huawei; it never polls or starts a listener on iPhone.
 */
export class ContinuityDirectServer {
  private static instance: ContinuityDirectServer =
    new ContinuityDirectServer();

  static get shared(): ContinuityDirectServer {
    return ContinuityDirectServer.instance;
  }

  readonly port: number = CONTINUITY_PORT;
  lastInboundAt: number = 0;
  lastInboundOk: boolean = false;
  lastInboundStatus: number = 0;
  lastInboundError: string = '';
  lastProbeAt: number = 0;
  lastPushAt: number = 0;

  private handler: ((body: string) => Promise<ContinuityPushReply>) | null = null;
  private listener: DirectHttpListener;

  private constructor() {
    this.listener = new DirectHttpListener(
      CONTINUITY_PORT,
      CONTINUITY_TAG,
      MAX_JSON_BODY,
      (method: string, target: string, head: ParsedHead,
        body: string): Promise<ContinuityPushReply> =>
        this.handleRequest(method, target, head, body)
    );
  }

  get running(): boolean {
    return this.listener.running;
  }

  get lastError(): string {
    return this.listener.lastError;
  }

  setHandler(handler: ((body: string) => Promise<ContinuityPushReply>) | null): void {
    this.handler = handler;
  }

  async start(): Promise<boolean> {
    return this.listener.start();
  }

  async stop(): Promise<void> {
    this.handler = null;
    await this.listener.stop();
  }

  recentInbound(maxAgeMs: number): boolean {
    return this.lastInboundOk && this.lastInboundAt > 0 &&
      Date.now() - this.lastInboundAt <= maxAgeMs;
  }

  private async handleRequest(
    method: string,
    target: string,
    head: ParsedHead,
    body: string
  ): Promise<ContinuityPushReply> {
    const path: string = pathOf(target);
    if (path !== '/v1/continuity/push' &&
      path !== '/v1/continuity/probe') {
      return {
        status: 404,
        body: JSON.stringify({ ok: false, error: 'not_found' })
      };
    }
    if (!authorized(head, target)) {
      this.recordInbound(401, 'invalid_token', false);
      return {
        status: 401,
        body: JSON.stringify({ ok: false, error: 'invalid_token' })
      };
    }
    if (path === '/v1/continuity/probe') {
      if (method !== 'GET' && method !== 'POST') {
        return {
          status: 405,
          body: JSON.stringify({ ok: false, error: 'method_not_allowed' })
        };
      }
      this.lastProbeAt = Date.now();
      this.recordInbound(200, '', true);
      return {
        status: 200,
        body: JSON.stringify({
          ok: true,
          port: CONTINUITY_PORT,
          serverTime: Date.now()
        })
      };
    }
    if (method !== 'POST') {
      return {
        status: 405,
        body: JSON.stringify({ ok: false, error: 'method_not_allowed' })
      };
    }
    const handler = this.handler;
    if (handler === null) {
      this.recordInbound(503, 'continuity_not_ready', false);
      return {
        status: 503,
        body: JSON.stringify({ ok: false, error: 'continuity_not_ready' })
      };
    }
    const reply: ContinuityPushReply = await handler(body);
    this.lastPushAt = Date.now();
    this.recordInbound(
      reply.status,
      reply.status < 300 ? '' : this.errorOf(reply.body),
      reply.status < 300
    );
    return reply;
  }

  private recordInbound(
    status: number,
    error: string,
    ok: boolean
  ): void {
    this.lastInboundAt = Date.now();
    this.lastInboundStatus = status;
    this.lastInboundOk = ok;
    this.lastInboundError = error;
  }

  private errorOf(body: string): string {
    try {
      const parsed = JSON.parse(body) as Record<string, Object>;
      return `${parsed['error'] ?? 'rejected'}`;
    } catch {
      return body.substring(0, 160);
    }
  }
}

/**
 * Huawei-side clipboard receiver. It applies the pushed text to the system
 * clipboard before returning the transport ACK.
 */
export class ClipboardDirectServer {
  private static instance: ClipboardDirectServer =
    new ClipboardDirectServer();

  static get shared(): ClipboardDirectServer {
    return ClipboardDirectServer.instance;
  }

  readonly port: number = CLIPBOARD_PORT;
  status: string = '未开启';
  lastError: string = '';
  appliedCount: number = 0;
  cursor: number = 0;
  lastPreview: string = '';
  lastEventAt: number = 0;
  lastInboundAt: number = 0;
  lastInboundOk: boolean = false;
  history: ClipboardPushItem[] = [];

  private context: common.UIAbilityContext | null = null;
  private seenIds: string[] = [];
  private listener: DirectHttpListener;

  private constructor() {
    this.listener = new DirectHttpListener(
      CLIPBOARD_PORT,
      CLIPBOARD_TAG,
      MAX_CLIPBOARD_BODY,
      (method: string, target: string, head: ParsedHead,
        body: string): Promise<ContinuityPushReply> =>
        this.handleRequest(method, target, head, body)
    );
  }

  get running(): boolean {
    return this.listener.running;
  }

  async start(context: common.UIAbilityContext): Promise<boolean> {
    this.context = context;
    const started: boolean = await this.listener.start();
    if (started) {
      this.status = '正在等待 iPhone 推送剪贴板';
    } else {
      this.status = '剪贴板监听启动失败';
      this.lastError = this.listener.lastError;
    }
    return started;
  }

  async stop(): Promise<void> {
    await this.listener.stop();
    this.status = '已停止';
    this.context = null;
  }

  async requestSync(): Promise<boolean> {
    const sequence: number =
      await BleLinkService.shared.writeFrame(1, undefined, true);
    if (sequence > 0) {
      this.status = '已请求 iPhone 推送剪贴板';
      this.lastError = '';
      return true;
    }
    this.lastError = BleLinkService.shared.status;
    this.status = '蓝牙未连接，暂时无法请求同步';
    return false;
  }

  async copyHistory(item: ClipboardPushItem): Promise<void> {
    const data = pasteboard.createData(
      pasteboard.MIMETYPE_TEXT_PLAIN,
      item.text
    );
    await pasteboard.getSystemPasteboard().setData(data);
    this.lastPreview = item.preview;
    this.status = '已从历史记录重新写入剪贴板';
  }

  private async handleRequest(
    method: string,
    target: string,
    head: ParsedHead,
    body: string
  ): Promise<ContinuityPushReply> {
    const path: string = pathOf(target);
    if (path !== '/v1/clipboard/push') {
      return {
        status: 404,
        body: JSON.stringify({ ok: false, error: 'not_found' })
      };
    }
    if (!authorized(head, target)) {
      return {
        status: 401,
        body: JSON.stringify({ ok: false, error: 'invalid_token' })
      };
    }
    if (method !== 'POST') {
      return {
        status: 405,
        body: JSON.stringify({ ok: false, error: 'method_not_allowed' })
      };
    }
    try {
      const parsed = JSON.parse(body) as Record<string, Object>;
      const eventId: string = this.textOf(parsed['eventId']);
      const kind: string = this.textOf(parsed['kind']).toLowerCase() || 'text';
      const text: string = this.textOf(parsed['text']);
      if (eventId.length === 0 || text.length === 0 ||
        (kind !== 'text' && kind !== 'otp')) {
        return {
          status: 400,
          body: JSON.stringify({ ok: false, error: 'invalid_payload' })
        };
      }
      if (utf8Length(text) > MAX_CLIPBOARD_TEXT) {
        return {
          status: 413,
          body: JSON.stringify({ ok: false, error: 'clipboard_too_large' })
        };
      }
      if (this.seenIds.indexOf(eventId) >= 0) {
        this.markInbound(true);
        return {
          status: 200,
          body: JSON.stringify({
            ok: true,
            eventId,
            duplicate: true,
            cursor: this.cursor
          })
        };
      }

      const data = pasteboard.createData(
        pasteboard.MIMETYPE_TEXT_PLAIN,
        text
      );
      await pasteboard.getSystemPasteboard().setData(data);
      this.cursor += 1;
      this.appliedCount += 1;
      this.lastEventAt = Date.now();
      this.lastPreview = this.previewOf(text);
      this.status = kind === 'otp'
        ? '验证码已写入系统剪贴板'
        : '文本已写入系统剪贴板';
      this.lastError = '';
      this.remember(eventId);
      const item: ClipboardPushItem = {
        eventId,
        kind,
        text,
        preview: this.lastPreview,
        cursor: this.cursor,
        receivedAt: this.lastEventAt
      };
      this.history.unshift(item);
      if (this.history.length > MAX_HISTORY) {
        this.history = this.history.slice(0, MAX_HISTORY);
      }
      this.markInbound(true);
      if (this.context !== null) {
        ContinuityNotifier.shared.publishClipboard(
          this.context,
          eventId,
          this.lastPreview
        ).catch((error: Error) => {
          hilog.warn(DOMAIN, CLIPBOARD_TAG,
            'clipboard notification failed: %{public}s', error.message);
        });
      }
      return {
        status: 200,
        body: JSON.stringify({
          ok: true,
          eventId,
          duplicate: false,
          cursor: this.cursor
        })
      };
    } catch (error) {
      this.lastError = (error as Error).message;
      this.status = '剪贴板写入失败：' + this.lastError;
      this.markInbound(false);
      return {
        status: 503,
        body: JSON.stringify({
          ok: false,
          error: 'clipboard_apply_failed'
        })
      };
    }
  }

  private textOf(value: Object | undefined): string {
    if (value === undefined || value === null) return '';
    return `${value}`.trim();
  }

  private previewOf(text: string): string {
    return text.length > 200 ? `${text.substring(0, 200)}…` : text;
  }

  private remember(eventId: string): void {
    this.seenIds.unshift(eventId);
    if (this.seenIds.length > 64) {
      this.seenIds = this.seenIds.slice(0, 64);
    }
  }

  private markInbound(ok: boolean): void {
    this.lastInboundAt = Date.now();
    this.lastInboundOk = ok;
  }
}

/**
 * 华为侧「iPhone 日历变更自动同步」入站接收端。
 *
 * iPhone 在主 App 内监听 EKEventStoreChanged，把时间窗口内的全部日程
 * POST 到本监听端，本端做全量对账（upsert + 删除窗口内多余）写回系统日历。
 * 与接续(18081)/剪贴板(18082)共用同一套 DirectHttpListener 与 token 校验。
 */
export const CALENDAR_PORT: number = 18086;
const CALENDAR_TAG: string = 'XHBR-CAL-PUSH';

export class CalendarInboundServer {
  private static instance: CalendarInboundServer = new CalendarInboundServer();

  static get shared(): CalendarInboundServer {
    return CalendarInboundServer.instance;
  }

  readonly port: number = CALENDAR_PORT;
  status: string = '未开启';
  lastError: string = '';
  lastSyncAt: number = 0;
  lastSyncMessage: string = '';
  appliedCount: number = 0;

  private context: common.UIAbilityContext | null = null;
  private listener: DirectHttpListener;

  private constructor() {
    this.listener = new DirectHttpListener(
      CALENDAR_PORT,
      CALENDAR_TAG,
      MAX_JSON_BODY,
      (method: string, target: string, head: ParsedHead,
        body: string): Promise<ContinuityPushReply> =>
        this.handleRequest(method, target, head, body)
    );
  }

  get running(): boolean {
    return this.listener.running;
  }

  async start(context: common.UIAbilityContext): Promise<boolean> {
    this.context = context;
    const started: boolean = await this.listener.start();
    if (started) {
      this.status = '正在等待 iPhone 日历变更推送 · 18086';
      this.lastError = '';
    } else {
      this.status = '日历同步监听启动失败';
      this.lastError = this.listener.lastError;
    }
    return started;
  }

  async stop(): Promise<void> {
    await this.listener.stop();
    this.context = null;
    this.status = '已停止';
  }

  private async handleRequest(
    method: string,
    target: string,
    head: ParsedHead,
    body: string
  ): Promise<ContinuityPushReply> {
    const path: string = pathOf(target);
    if (path !== '/v1/calendar/sync') {
      return {
        status: 404,
        body: JSON.stringify({ ok: false, error: 'not_found' })
      };
    }
    if (!authorized(head, target)) {
      return {
        status: 401,
        body: JSON.stringify({ ok: false, error: 'invalid_token' })
      };
    }
    if (method !== 'POST') {
      return {
        status: 405,
        body: JSON.stringify({ ok: false, error: 'method_not_allowed' })
      };
    }
    const ctx: common.UIAbilityContext | null = this.context;
    if (ctx === null) {
      return {
        status: 503,
        body: JSON.stringify({ ok: false, error: 'calendar_not_ready' })
      };
    }
    try {
      const parsed = JSON.parse(body) as Record<string, Object>;
      const windowStart: number = this.numberOf(parsed['windowStart']);
      const windowEnd: number = this.numberOf(parsed['windowEnd']);
      const rawEvents: Object[] = parsed['events'] as Object[];
      if (!Number.isFinite(windowStart) || !Number.isFinite(windowEnd) ||
        windowEnd < windowStart || !(rawEvents instanceof Array)) {
        return {
          status: 400,
          body: JSON.stringify({ ok: false, error: 'invalid_payload' })
        };
      }
      const events: NearFieldEvent[] = [];
      for (let i = 0; i < rawEvents.length; i++) {
        const raw = rawEvents[i] as Record<string, Object>;
        const start: string = this.textOf(raw['start']);
        const end: string = this.textOf(raw['end']);
        const title: string = this.textOf(raw['title']);
        if (start.length === 0 || end.length === 0 || title.length === 0) {
          continue;
        }
        events.push({
          uid: this.textOf(raw['uid']),
          title: title,
          start: start,
          end: end,
          location: this.textOf(raw['location']),
          notes: this.textOf(raw['notes']),
          calendar: this.textOf(raw['calendar']),
          reminderMinutes: this.numberOf(raw['reminderMinutes']),
          recurrence: this.textOf(raw['recurrence'])
        });
      }
      const summary: SyncSummary = await CalendarSyncService.shared.reconcile(
        ctx, events, windowStart, windowEnd
      );
      this.lastSyncAt = Date.now();
      this.lastSyncMessage = summary.message;
      this.appliedCount += summary.added + summary.updated + summary.deleted;
      if (!summary.ok) {
        this.lastError = summary.message;
        return {
          status: 503,
          body: JSON.stringify({
            ok: false,
            error: 'reconcile_failed',
            message: summary.message
          })
        };
      }
      this.lastError = '';
      hilog.info(DOMAIN, CALENDAR_TAG,
        'calendar reconcile ok +%{public}d ~%{public}d -%{public}d',
        summary.added, summary.updated, summary.deleted);
      return {
        status: 200,
        body: JSON.stringify({
          ok: true,
          added: summary.added,
          updated: summary.updated,
          deleted: summary.deleted,
          skipped: summary.skipped,
          message: summary.message
        })
      };
    } catch (error) {
      this.lastError = (error as Error).message;
      this.lastSyncMessage = this.lastError;
      hilog.warn(DOMAIN, CALENDAR_TAG, 'calendar reconcile error %{public}s',
        this.lastError);
      return {
        status: 503,
        body: JSON.stringify({
          ok: false,
          error: 'reconcile_error',
          message: this.lastError
        })
      };
    }
  }

  private textOf(value: Object | undefined): string {
    if (value === undefined || value === null) return '';
    return `${value}`;
  }

  private numberOf(value: Object | undefined): number {
    if (value === undefined || value === null) return 0;
    const n: number = Number(value);
    return Number.isFinite(n) ? n : 0;
  }
}
