import { common, Want } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0007;
const TAG: string = 'XHBR-HUAWEI-STORE';
const TTL_MS: number = 10 * 60 * 1000;
const MAX_RECORDS: number = 64;
const MAX_FILE_BYTES: number = 64 * 1024 * 1024;
const PREF_NAME: string = 'huawei_continuity';
const QUEUE_KEY: string = 'inboxQueue';

export interface HuaweiShareEntry {
  id: string;
  kind: string;
  url: string;
  text: string;
  filePath: string;
  fileName: string;
  mime: string;
  size: number;
  title: string;
  sourceApp: string;
  createdAt: number;
  expiresAt: number;
  positionMs: number;
  cursor: number;
  appId?: string;
  contentId?: string;
  sourceDeviceId?: string;
  targetDeviceId?: string;
  nonce?: string;
  direction?: string;
}

export interface HuaweiInboxSnapshot {
  epoch: number;
  entries: HuaweiShareEntry[];
  nextCursor: number;
}

export interface HuaweiPushedContent {
  eventId: string;
  kind: string;
  url: string;
  text: string;
  fileName: string;
  mime: string;
  size: number;
  title: string;
  sourceApp: string;
  createdAt: number;
  expiresAt: number;
  positionMs: number;
  appId?: string;
  contentId?: string;
  sourceDeviceId?: string;
  targetDeviceId?: string;
  nonce?: string;
}

export interface HuaweiEnqueueResult {
  entry: HuaweiShareEntry;
  duplicate: boolean;
  cursor: number;
}

interface PersistedQueue {
  records: HuaweiShareEntry[];
  epoch: number;
  nextCursor: number;
  counter: number;
}

interface CopiedFile {
  path: string;
  name: string;
  mime: string;
  size: number;
}

function stringValue(value: Object | undefined): string {
  if (value === undefined || value === null) return '';
  return `${value}`.trim();
}

function httpUrl(value: string): string {
  const text: string = value.trim();
  if (text.startsWith('https://') || text.startsWith('http://')) return text;
  return '';
}

function urlFromParameters(want: Want): string {
  const params: Record<string, Object> = want.parameters ?? {};
  const preferred: string[] = [
    'ability.params.stream',
    'ohos.extra.param.key.content',
    'ohos.extra.param.key.url',
    'url'
  ];
  for (let i = 0; i < preferred.length; i += 1) {
    const candidate: string = httpUrl(stringValue(params[preferred[i]]));
    if (candidate.length > 0) return candidate;
  }
  const keys: string[] = Object.keys(params);
  for (let i = 0; i < keys.length; i += 1) {
    const candidate: string = httpUrl(stringValue(params[keys[i]]));
    if (candidate.length > 0) return candidate;
  }
  return '';
}

function textFromWant(want: Want): string {
  const params: Record<string, Object> = want.parameters ?? {};
  const preferred: string[] = [
    'ability.params.stream',
    'ohos.extra.param.key.content',
    'ohos.extra.param.key.text',
    'text',
    'content'
  ];
  for (let i = 0; i < preferred.length; i += 1) {
    const candidate: string = stringValue(params[preferred[i]]);
    if (candidate.length > 0 && httpUrl(candidate).length === 0 &&
      !candidate.startsWith('datashare://') &&
      !candidate.startsWith('file://') &&
      !candidate.startsWith('content://')) {
      return candidate.substring(0, 8000);
    }
  }
  return '';
}

function titleFromWant(want: Want, url: string): string {
  const params: Record<string, Object> = want.parameters ?? {};
  const preferred: string[] = [
    'ohos.extra.param.key.title',
    'ability.params.title',
    'ohos.extra.param.key.content',
    'title'
  ];
  for (let i = 0; i < preferred.length; i += 1) {
    const candidate: string = stringValue(params[preferred[i]]);
    if (candidate.length > 0 && httpUrl(candidate).length === 0) {
      return candidate.substring(0, 200);
    }
  }
  try {
    const host: string = url.substring(url.indexOf('://') + 3).split('/')[0];
    return host.length > 0 ? host : '华为分享的链接';
  } catch {
    return '华为分享的链接';
  }
}

function objectValue(
  value: Object | undefined
): Record<string, Object> | null {
  if (value === undefined || value === null) return null;
  if (typeof value !== 'object') return null;
  return value as Record<string, Object>;
}

/**
 * HarmonyOS app-picker shares do not put the payload in want.uri. They carry
 * it as ability.picker.records, keyed by UTD (general.hyperlink, general.text,
 * general.file, ...). Each record uses numeric field ids: "2" is the URI/value
 * and "4"/"5" are title/description. Bilibili uses this picker shape.
 */
function pickerRecords(want: Want): Record<string, Object> | null {
  const params: Record<string, Object> = want.parameters ?? {};
  let raw: Object | undefined = params['ability.picker.records'];
  if (raw === undefined) return null;
  if (typeof raw === 'string') {
    try {
      raw = JSON.parse(raw) as Object;
    } catch {
      return null;
    }
  }
  return objectValue(raw);
}

function firstPickerEntry(
  want: Want
): Record<string, Object> | null {
  const records: Record<string, Object> | null = pickerRecords(want);
  if (records === null) return null;
  const preferred: string[] = [
    'general.hyperlink',
    'general.text',
    'general.file',
    'general.image',
    'general.video',
    'general.audio',
    'general.object',
    'general.folder',
    'com.adobe.pdf'
  ];
  const keys: string[] = Object.keys(records);
  const ordered: string[] = preferred.slice();
  for (let i = 0; i < keys.length; i += 1) {
    if (preferred.indexOf(keys[i]) < 0) ordered.push(keys[i]);
  }
  for (let i = 0; i < ordered.length; i += 1) {
    const value: Object | undefined = records[ordered[i]];
    if (!Array.isArray(value)) continue;
    const list: Object[] = value as Object[];
    for (let j = 0; j < list.length; j += 1) {
      const entry: Record<string, Object> | null = objectValue(list[j]);
      if (entry !== null) return entry;
    }
  }
  return null;
}

function pickerString(
  record: Record<string, Object>,
  keys: string[]
): string {
  for (let i = 0; i < keys.length; i += 1) {
    const candidate: string = stringValue(record[keys[i]]);
    if (candidate.length > 0) return candidate;
  }
  return '';
}

function urlFromPicker(want: Want): string {
  const record: Record<string, Object> | null = firstPickerEntry(want);
  if (record === null) return '';
  return httpUrl(pickerString(record, ['2', 'uri', 'url', 'link', 'content']));
}

function textFromPicker(want: Want): string {
  const record: Record<string, Object> | null = firstPickerEntry(want);
  if (record === null) return '';
  return pickerString(record, ['2', 'text', 'content', 'uri', 'url'])
    .substring(0, 8000);
}

function titleFromPicker(want: Want): string {
  const record: Record<string, Object> | null = firstPickerEntry(want);
  if (record === null) return '';
  return pickerString(record, ['4', '5', 'title', 'name', 'description'])
    .substring(0, 200);
}

function fileUriFromPicker(want: Want): string {
  const record: Record<string, Object> | null = firstPickerEntry(want);
  if (record === null) return '';
  return pickerString(record, ['2', 'uri', 'url']);
}

function sourceAppFromWant(want: Want): string {
  const params: Record<string, Object> = want.parameters ?? {};
  const caller: string = stringValue(
    params['ohos.aafwk.param.callerBundleName']
  );
  if (caller.length > 0) return caller;
  const pickerCaller: Record<string, Object> | null =
    objectValue(params['ability.picker.caller']);
  if (pickerCaller !== null) {
    const bundle: string = stringValue(pickerCaller['bundleName']);
    if (bundle.length > 0) return bundle;
  }
  return 'huawei';
}

export class HuaweiContinuityStore {
  private static instance: HuaweiContinuityStore =
    new HuaweiContinuityStore();
  private records: HuaweiShareEntry[] = [];
  private epoch: number = 1;
  private nextCursor: number = 1;
  private counter: number = 0;
  private context: common.Context | null = null;
  private hydrated: boolean = false;
  private fileCounter: number = 0;

  static get shared(): HuaweiContinuityStore {
    return HuaweiContinuityStore.instance;
  }

  entry(id: string): HuaweiShareEntry | undefined {
    return this.records.find(
      (entry: HuaweiShareEntry): boolean => entry.id === id
    );
  }

  queued(): HuaweiShareEntry[] {
    const now: number = Date.now();
    return this.records.filter(
      (entry: HuaweiShareEntry): boolean => entry.expiresAt > now
    );
  }

  async enqueuePushed(content: HuaweiPushedContent): Promise<HuaweiEnqueueResult | null> {
    const eventId: string = content.eventId.trim();
    const kind: string = content.kind.trim().toLowerCase();
    if (eventId.length === 0 ||
      (kind !== 'url' && kind !== 'text' && kind !== 'file')) {
      return null;
    }
    const existing: HuaweiShareEntry | undefined = this.entry(eventId);
    if (existing !== undefined) {
      return {
        entry: existing,
        duplicate: true,
        cursor: existing.cursor
      };
    }

    const now: number = Date.now();
    const createdAt: number = content.createdAt > 0
      ? content.createdAt
      : now;
    const expiresAt: number = content.expiresAt > now
      ? content.expiresAt
      : now + TTL_MS;
    const fileName: string = kind === 'file'
      ? this.baseName(content.fileName)
      : '';
    const title: string = content.title.trim().length > 0
      ? content.title.trim().substring(0, 200)
      : (kind === 'file'
        ? fileName
        : (kind === 'text'
          ? (content.text.length > 60
            ? `${content.text.substring(0, 60)}…`
            : content.text)
          : this.titleFromUrl(content.url)));
    const entry: HuaweiShareEntry = {
      id: eventId,
      kind,
      url: kind === 'url' ? content.url.trim() : content.url.trim(),
      text: kind === 'text' ? content.text : '',
      filePath: '',
      fileName,
      mime: content.mime.trim(),
      size: content.size > 0 ? content.size : 0,
      title,
      sourceApp: content.sourceApp.trim().length > 0
        ? content.sourceApp.trim()
        : 'iphone',
      createdAt,
      expiresAt,
      positionMs: content.positionMs > 0 ? content.positionMs : 0,
      cursor: this.nextCursor,
      appId: content.appId,
      contentId: content.contentId,
      sourceDeviceId: content.sourceDeviceId,
      targetDeviceId: content.targetDeviceId,
      nonce: content.nonce,
      direction: 'inbound'
    };
    this.nextCursor += 1;
    this.counter += 1;
    this.records.push(entry);
    if (this.records.length > MAX_RECORDS) {
      this.records = this.records.slice(
        this.records.length - MAX_RECORDS
      );
    }
    await this.persistNow();
    hilog.info(DOMAIN, TAG,
      'push queued id=%{public}s kind=%{public}s cursor=%{public}d',
      entry.id, entry.kind, entry.cursor);
    return {
      entry,
      duplicate: false,
      cursor: entry.cursor
    };
  }

  async attach(context: common.Context): Promise<void> {
    this.context = context;
    if (this.hydrated) return;
    this.hydrated = true;
    try {
      const store = await preferences.getPreferences(context, PREF_NAME);
      const raw: string = await store.get(QUEUE_KEY, '') as string;
      if (raw.length > 0) {
        const saved: PersistedQueue = JSON.parse(raw) as PersistedQueue;
        const loaded: HuaweiShareEntry[] = (saved.records ?? []).map(
          (entry: HuaweiShareEntry): HuaweiShareEntry => {
            entry.url = entry.url ?? '';
            entry.kind = entry.kind ?? (entry.url.length > 0 ? 'url' : 'text');
            entry.text = entry.text ?? '';
            entry.filePath = entry.filePath ?? '';
            entry.fileName = entry.fileName ?? '';
            entry.mime = entry.mime ?? '';
            entry.size = entry.size ?? 0;
            entry.positionMs = entry.positionMs ?? 0;
            entry.appId = entry.appId ?? '';
            entry.contentId = entry.contentId ?? '';
            entry.sourceDeviceId = entry.sourceDeviceId ?? '';
            entry.targetDeviceId = entry.targetDeviceId ?? '';
            entry.nonce = entry.nonce ?? '';
            entry.direction = entry.direction ?? 'inbound';
            return entry;
          }
        );
        const loadedIds: Set<string> = new Set(
          loaded.map((entry: HuaweiShareEntry): string => entry.id)
        );
        const pending: HuaweiShareEntry[] = this.records.filter(
          (entry: HuaweiShareEntry): boolean => !loadedIds.has(entry.id)
        );
        this.records = loaded.concat(pending);
        this.epoch = saved.epoch ?? 1;
        let maxCursor: number = saved.nextCursor ?? 1;
        for (let i = 0; i < this.records.length; i += 1) {
          maxCursor = Math.max(maxCursor, this.records[i].cursor + 1);
        }
        this.nextCursor = maxCursor;
        this.counter = Math.max(saved.counter ?? 0, this.counter);
      }
      hilog.info(DOMAIN, TAG, 'hydrated records=%{public}d',
        this.records.length);
      this.persist();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'hydrate failed: %{public}s',
        (error as Error).message);
    }
  }

  addFromWant(
    want: Want,
    context?: common.Context
  ): HuaweiShareEntry | null {
    if (context !== undefined) this.context = context;
    const action: string = want.action ?? '';
    if (action !== 'ohos.want.action.sendData' &&
      action !== 'ohos.want.action.sendMultipleData') {
      return null;
    }
    const pickerUrl: string = urlFromPicker(want);
    const url: string = httpUrl(want.uri ?? '') ||
      urlFromParameters(want) ||
      pickerUrl;
    const text: string = url.length === 0
      ? (textFromWant(want) || textFromPicker(want))
      : '';
    let kind: string = url.length > 0 ? 'url' : (text.length > 0 ? 'text' : '');
    let filePath: string = '';
    let fileName: string = '';
    let mime: string = '';
    let size: number = 0;
    const sharedFileUri: string = (want.uri ?? '') || fileUriFromPicker(want);
    if (kind.length === 0 && sharedFileUri.length > 0) {
      const copied: CopiedFile | null = this.copySharedFile(
        sharedFileUri,
        want.type ?? ''
      );
      if (copied !== null) {
        kind = 'file';
        filePath = copied.path;
        fileName = copied.name;
        mime = copied.mime;
        size = copied.size;
      }
    }
    if (kind.length === 0) return null;
    const now: number = Date.now();
    const duplicate: HuaweiShareEntry | undefined = this.records.find(
      (entry: HuaweiShareEntry): boolean =>
        entry.expiresAt > now && (
          (kind === 'url' && entry.kind === 'url' && entry.url === url) ||
          (kind === 'text' && entry.kind === 'text' && entry.text === text) ||
          (kind === 'file' && entry.kind === 'file' &&
            entry.fileName === fileName && entry.size === size)
        )
    );
    if (duplicate !== undefined) return duplicate;
    this.counter += 1;
    const entry: HuaweiShareEntry = {
      id: `huawei-${now}-${this.counter}`,
      kind,
      url,
      text,
      filePath,
      fileName,
      mime,
      size,
      title: kind === 'url'
        ? (titleFromPicker(want) || titleFromWant(want, url))
        : (kind === 'file'
          ? (titleFromPicker(want) || fileName)
          : (text.length > 60 ? `${text.substring(0, 60)}…` : text)),
      sourceApp: sourceAppFromWant(want),
      createdAt: now,
      expiresAt: now + TTL_MS,
      positionMs: 0,
      cursor: this.nextCursor,
      direction: 'outbound'
    };
    this.nextCursor += 1;
    this.records.push(entry);
    if (this.records.length > MAX_RECORDS) {
      this.records = this.records.slice(
        this.records.length - MAX_RECORDS
      );
    }
    hilog.info(DOMAIN, TAG,
      'queued id=%{public}s kind=%{public}s app=%{public}s value=%{public}s',
      entry.id, entry.kind, entry.sourceApp,
      entry.kind === 'url' ? entry.url
        : (entry.kind === 'file' ? entry.fileName : entry.text));
    this.persist();
    return entry;
  }

  inbox(after: number, limit: number): HuaweiInboxSnapshot {
    const now: number = Date.now();
    const kept: HuaweiShareEntry[] = [];
    for (let i = 0; i < this.records.length; i += 1) {
      const entry: HuaweiShareEntry = this.records[i];
      if (entry.expiresAt > now) {
        kept.push(entry);
      } else {
        this.removeCopiedFile(entry);
      }
    }
    this.records = kept;
    const entries: HuaweiShareEntry[] = this.records.filter(
      (entry: HuaweiShareEntry): boolean => entry.cursor > after
    ).slice(0, limit);
    return {
      epoch: this.epoch,
      entries,
      nextCursor: entries.length > 0
        ? entries[entries.length - 1].cursor
        : after
    };
  }

  ack(eventId: string): boolean {
    const before: number = this.records.length;
    const target: HuaweiShareEntry | undefined = this.records.find(
      (entry: HuaweiShareEntry): boolean => entry.id === eventId
    );
    this.records = this.records.filter(
      (entry: HuaweiShareEntry): boolean => entry.id !== eventId
    );
    if (target !== undefined) this.removeCopiedFile(target);
    if (this.records.length !== before) this.persist();
    return this.records.length !== before;
  }

  private persist(): void {
    const context: common.Context | null = this.context;
    if (context === null) return;
    const payload: string = JSON.stringify({
      records: this.records,
      epoch: this.epoch,
      nextCursor: this.nextCursor,
      counter: this.counter
    } as PersistedQueue);
    preferences.getPreferences(context, PREF_NAME).then(
      (store): void => {
        store.put(QUEUE_KEY, payload).then(
          (): void => {
            store.flush().catch((): void => {
              // Best-effort persistence.
            });
          }
        ).catch((): void => {
          // Best-effort persistence.
        });
      }
    ).catch((): void => {
      // Best-effort persistence.
    });
  }

  private async persistNow(): Promise<void> {
    const context: common.Context | null = this.context;
    if (context === null) return;
    const payload: string = JSON.stringify({
      records: this.records,
      epoch: this.epoch,
      nextCursor: this.nextCursor,
      counter: this.counter
    } as PersistedQueue);
    try {
      const store = await preferences.getPreferences(context, PREF_NAME);
      await store.put(QUEUE_KEY, payload);
      await store.flush();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'persist push failed: %{public}s',
        (error as Error).message);
    }
  }

  private copySharedFile(uri: string, mime: string): CopiedFile | null {
    const context: common.Context | null = this.context;
    if (context === null) return null;
    let source: string = uri;
    if (source.startsWith('file://')) {
      source = source.substring(7);
      try {
        source = decodeURIComponent(source);
      } catch {
        // Keep the raw path when it is not percent-encoded.
      }
    } else if (source.startsWith('datashare://') ||
      source.startsWith('content://')) {
      // Share Kit providers commonly hand out datashare/content URIs with a
      // temporary read grant. fileIo can open those URIs directly.
      return this.copyDataShareFile(uri, mime);
    } else {
      hilog.warn(DOMAIN, TAG, 'unsupported shared uri: %{public}s', uri);
      return null;
    }
    try {
      hilog.info(DOMAIN, TAG, 'copy source=%{public}s cacheDir=%{public}s',
        source, context.cacheDir);
      const sourceStat: fs.Stat = fs.statSync(source);
      if (sourceStat.size > MAX_FILE_BYTES) {
        hilog.warn(DOMAIN, TAG,
          'shared file too large size=%{public}d', sourceStat.size);
        return null;
      }
      const name: string = this.baseName(source);
      const dir: string = `${context.cacheDir}/continuity`;
      try {
        fs.mkdirSync(dir, true);
      } catch {
        // The cache directory may already exist.
      }
      this.fileCounter += 1;
      const dest: string = `${dir}/${Date.now()}-${this.fileCounter}-${name}`;
      fs.copyFileSync(source, dest);
      const stat: fs.Stat = fs.statSync(dest);
      return {
        path: dest,
        name,
        mime: mime.length > 0 ? mime : 'application/octet-stream',
        size: stat.size
      };
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'copy shared file failed: %{public}s',
        (error as Error).message);
      return null;
    }
  }

  private copyDataShareFile(uri: string, mime: string): CopiedFile | null {
    const context: common.Context | null = this.context;
    if (context === null) return null;
    let src: fs.File | null = null;
    try {
      src = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      const stat: fs.Stat = fs.statSync(src.fd);
      if (stat.size > MAX_FILE_BYTES) {
        hilog.warn(DOMAIN, TAG,
          'shared datashare file too large size=%{public}d', stat.size);
        return null;
      }
      const name: string = this.baseName(uri);
      const dir: string = `${context.cacheDir}/continuity`;
      try {
        fs.mkdirSync(dir, true);
      } catch {
        // The cache directory may already exist.
      }
      this.fileCounter += 1;
      const dest: string = `${dir}/${Date.now()}-${this.fileCounter}-${name}`;
      fs.copyFileSync(src.fd, dest);
      const copied: fs.Stat = fs.statSync(dest);
      return {
        path: dest,
        name,
        mime: mime.length > 0 ? mime : 'application/octet-stream',
        size: copied.size
      };
    } catch (error) {
      hilog.warn(DOMAIN, TAG,
        'copy datashare file failed: %{public}s',
        (error as Error).message);
      return null;
    } finally {
      if (src !== null) {
        try {
          fs.closeSync(src);
        } catch {
          // The descriptor may already be closed.
        }
      }
    }
  }

  private removeCopiedFile(entry: HuaweiShareEntry): void {
    if (entry.kind !== 'file' || entry.filePath.length === 0) return;
    try {
      fs.unlinkSync(entry.filePath);
    } catch {
      // The cache may already be gone.
    }
  }

  private baseName(path: string): string {
    const clean: string = path.split('?')[0];
    const parts: string[] = clean.split('/');
    const raw: string = parts.length > 0 ? parts[parts.length - 1] : 'file';
    const safe: string = raw.replace(/[\\/:*?"<>|]/g, '_');
    return safe.length > 0 ? safe : 'file';
  }

  private titleFromUrl(url: string): string {
    try {
      const host: string = url.substring(url.indexOf('://') + 3).split('/')[0];
      return host.length > 0 ? host : 'iPhone 分享的链接';
    } catch {
      return 'iPhone 分享的链接';
    }
  }
}
