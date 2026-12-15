export interface GalleryChangeNotice {
  type: string;
  added: number;
  removed: number;
  token: string;
  receivedAt: number;
}

export interface FileChangeNotice {
  type: string;
  root: string;
  op: string;
  path: string;
  size: number;
  mtime: number;
  fromPath: string;
  total: number;
  receivedAt: number;
}

interface RawBridgeChangeEvent {
  type?: string;
  added?: number;
  removed?: number;
  token?: string;
  root?: string;
  op?: string;
  path?: string;
  size?: number;
  mtime?: number;
  fromPath?: string;
  total?: number;
}

interface SeenBridgeChange {
  fingerprint: string;
  at: number;
}

/**
 * BLE 控制事件收件箱。
 *
 * 这里只保存失效标记、计数和最后一次事件，不请求 18080/18083。
 * BLE 接入层解析到 gallery.changed/files.changed 后只需调用
 * ingestControlFrame(rawJson)，页面自行决定何时按需拉取内容。
 */
export class BridgeChangeFeed {
  private static instance: BridgeChangeFeed = new BridgeChangeFeed();

  static shared(): BridgeChangeFeed {
    return BridgeChangeFeed.instance;
  }

  galleryRevision: number = 0;
  galleryBadge: number = 0;
  galleryToken: string = '';
  lastGallery: GalleryChangeNotice | null = null;

  fileRevision: number = 0;
  fileBadge: number = 0;
  lastFile: FileChangeNotice | null = null;
  readonly rootFileTotals: Map<string, number> = new Map<string, number>();

  private galleryListeners: Array<(notice: GalleryChangeNotice) => void> = [];
  private fileListeners: Array<(notice: FileChangeNotice) => void> = [];
  private seenFingerprints: SeenBridgeChange[] = [];

  addGalleryListener(listener: (notice: GalleryChangeNotice) => void): void {
    if (this.galleryListeners.indexOf(listener) < 0) {
      this.galleryListeners.push(listener);
    }
  }

  removeGalleryListener(listener: (notice: GalleryChangeNotice) => void): void {
    const index: number = this.galleryListeners.indexOf(listener);
    if (index >= 0) {
      this.galleryListeners.splice(index, 1);
    }
  }

  addFileListener(listener: (notice: FileChangeNotice) => void): void {
    if (this.fileListeners.indexOf(listener) < 0) {
      this.fileListeners.push(listener);
    }
  }

  removeFileListener(listener: (notice: FileChangeNotice) => void): void {
    const index: number = this.fileListeners.indexOf(listener);
    if (index >= 0) {
      this.fileListeners.splice(index, 1);
    }
  }

  /**
   * BLE 接入层入口。返回 false 表示帧不是变更事件或已被去重。
   */
  ingestControlFrame(rawJson: string): boolean {
    if (rawJson.length === 0) return false;
    let event: RawBridgeChangeEvent;
    try {
      event = JSON.parse(rawJson) as RawBridgeChangeEvent;
    } catch {
      return false;
    }
    if (event.type === 'gallery.changed') {
      return this.ingestGallery(event);
    }
    if (event.type === 'files.changed') {
      return this.ingestFile(event);
    }
    return false;
  }

  ingestGalleryChanged(rawJson: string): boolean {
    try {
      return this.ingestGallery(JSON.parse(rawJson) as RawBridgeChangeEvent);
    } catch {
      return false;
    }
  }

  ingestFilesChanged(rawJson: string): boolean {
    try {
      return this.ingestFile(JSON.parse(rawJson) as RawBridgeChangeEvent);
    } catch {
      return false;
    }
  }

  /** 页面完成按需刷新后调用；只有 token 未前进时才清角标。 */
  markGalleryHandled(token: string): void {
    if (token.length === 0 || token === this.galleryToken) {
      this.galleryBadge = 0;
      AppStorage.setOrCreate('xhbrGalleryChangeBadge', this.galleryBadge);
    }
  }

  /** revision 是开始刷新时的快照，刷新期间的新事件不会被误清。 */
  markFilesHandled(revision: number): void {
    if (revision >= this.fileRevision) {
      this.fileBadge = 0;
      AppStorage.setOrCreate('xhbrFilesChangeBadge', this.fileBadge);
    }
  }

  private ingestGallery(event: RawBridgeChangeEvent): boolean {
    const token: string = event.token !== undefined ? event.token : '';
    const added: number = this.safeCount(event.added);
    const removed: number = this.safeCount(event.removed);
    const fingerprint: string = 'gallery|' + token + '|' + added + '|' + removed;
    if (token.length > 0 && token === this.galleryToken) {
      return false;
    }
    if (this.remember(fingerprint) === false) {
      return false;
    }

    const notice: GalleryChangeNotice = {
      type: 'gallery.changed',
      added: added,
      removed: removed,
      token: token,
      receivedAt: Date.now()
    };
    this.galleryToken = token;
    this.galleryRevision++;
    this.galleryBadge = Math.min(
      999,
      this.galleryBadge + Math.max(1, added + removed)
    );
    this.lastGallery = notice;
    AppStorage.setOrCreate('xhbrGalleryChangeRevision', this.galleryRevision);
    AppStorage.setOrCreate('xhbrGalleryChangeBadge', this.galleryBadge);
    AppStorage.setOrCreate('xhbrGalleryChangeToken', token);

    const listeners = this.galleryListeners.slice();
    for (let i: number = 0; i < listeners.length; i++) {
      listeners[i](notice);
    }
    return true;
  }

  private ingestFile(event: RawBridgeChangeEvent): boolean {
    const root: string = event.root !== undefined ? event.root : '';
    const op: string = event.op !== undefined ? event.op : '';
    const path: string = event.path !== undefined ? event.path : '';
    if (root.length === 0 || op.length === 0) {
      return false;
    }
    const size: number = this.safeCount(event.size);
    const mtime: number = this.safeCount(event.mtime);
    const fromPath: string = event.fromPath !== undefined ? event.fromPath : '';
    const total: number = this.safeCount(event.total);
    const fingerprint: string = 'file|' + root + '|' + op + '|' + fromPath + '|' +
      path + '|' + size + '|' + mtime + '|' + total;
    if (this.remember(fingerprint) === false) {
      return false;
    }

    const notice: FileChangeNotice = {
      type: 'files.changed',
      root: root,
      op: op,
      path: path,
      size: size,
      mtime: mtime,
      fromPath: fromPath,
      total: total,
      receivedAt: Date.now()
    };
    this.fileRevision++;
    this.fileBadge = Math.min(999, this.fileBadge + 1);
    this.lastFile = notice;
    if (total >= 0) {
      this.rootFileTotals.set(root, total);
    }
    AppStorage.setOrCreate('xhbrFilesChangeRevision', this.fileRevision);
    AppStorage.setOrCreate('xhbrFilesChangeBadge', this.fileBadge);
    AppStorage.setOrCreate('xhbrFilesLastChangeRoot', root);
    AppStorage.setOrCreate('xhbrFilesLastChangeOp', op);
    AppStorage.setOrCreate('xhbrFilesLastChangePath', path);
    AppStorage.setOrCreate('xhbrFilesLastChangeAt', notice.receivedAt);

    const listeners = this.fileListeners.slice();
    for (let i: number = 0; i < listeners.length; i++) {
      listeners[i](notice);
    }
    return true;
  }

  private safeCount(value: number | undefined): number {
    if (value === undefined || isNaN(value) || value < 0) return 0;
    return Math.floor(value);
  }

  private remember(fingerprint: string): boolean {
    const now: number = Date.now();
    for (let i: number = this.seenFingerprints.length - 1; i >= 0; i--) {
      const item: SeenBridgeChange = this.seenFingerprints[i];
      if (now - item.at > 5000) {
        this.seenFingerprints.splice(i, 1);
        continue;
      }
      if (item.fingerprint === fingerprint) {
        return false;
      }
    }
    this.seenFingerprints.push({ fingerprint: fingerprint, at: now });
    if (this.seenFingerprints.length > 512) {
      this.seenFingerprints.shift();
    }
    return true;
  }
}
