import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';

const DOMAIN: number = 0x0003;
const TAG: string = 'XHBR-FILES';
const CHUNK: number = 1024 * 1024;
const REMOTE_PREFIX: string = '华为手机';

export class MirrorFile {
  localPath: string = '';
  relative: string = '';
  size: number = 0;
  mtime: number = 0;
}

export class MirrorResult {
  pushed: number = 0;
  skipped: number = 0;
  failed: number = 0;
  bytes: number = 0;
  total: number = 0;
  errors: string[] = [];
}

interface MirrorListEntry {
  name: string;
  path: string;
  isDir: boolean;
  size: number;
  mtime: number;
}

interface MirrorListResp {
  ok: boolean;
  total: number;
  nextOffset: number;
  entries: MirrorListEntry[];
  code: string;
  error: string;
}

interface MirrorSimpleResp {
  ok: boolean;
  code: string;
  error: string;
}

/**
 * 把华为本地目录增量推送到 iPhone 星河桥的 shared/华为手机 下，
 * 推完之后 iPhone「文件」App 里能直接看到。
 */
export class HuaweiMirror {
  private ip: string = '';
  private token: string = 'xhbr2026';
  private force: boolean = false;
  private cancelled: boolean = false;
  private remoteIndex: Map<string, MirrorListEntry[]> = new Map<string, MirrorListEntry[]>();

  cancel(): void {
    this.cancelled = true;
  }

  isCancelled(): boolean {
    return this.cancelled;
  }

  async run(
    localDir: string,
    ip: string,
    token: string,
    force: boolean,
    onProgress: (done: number, total: number, name: string) => void
  ): Promise<MirrorResult> {
    this.ip = ip.trim();
    this.token = token.trim().length > 0 ? token.trim() : 'xhbr2026';
    this.force = force;
    this.cancelled = false;
    this.remoteIndex.clear();

    const result = new MirrorResult();
    if (this.ip.length === 0) {
      result.errors.push('请先填写 iPhone 的 IP');
      return result;
    }
    if (!fs.accessSync(localDir)) {
      result.errors.push('本地目录不存在');
      return result;
    }
    const files: MirrorFile[] = [];
    this.walk(localDir, '', files);
    let totalBytes: number = 0;
    for (let i = 0; i < files.length; i++) {
      totalBytes += files[i].size;
    }
    result.total = totalBytes;
    hilog.info(DOMAIN, TAG, '[XHBR] mirror start files=%{public}d bytes=%{public}d', files.length, totalBytes);

    let doneBytes: number = 0;
    for (let i = 0; i < files.length; i++) {
      if (this.cancelled) break;
      const item: MirrorFile = files[i];
      const remotePath: string = REMOTE_PREFIX + '/' + item.relative;
      try {
        const parent: string = this.parentOf(remotePath);
        await this.ensureRemoteDir(parent);
        if (!this.force && await this.alreadySame(parent, item)) {
          result.skipped++;
          doneBytes += item.size;
          onProgress(doneBytes, totalBytes, item.relative);
          continue;
        }
        await this.pushOne(item, remotePath, (sent: number) => {
          onProgress(doneBytes + sent, totalBytes, item.relative);
        });
        result.pushed++;
        result.bytes += item.size;
        doneBytes += item.size;
        onProgress(doneBytes, totalBytes, item.relative);
      } catch (e) {
        result.failed++;
        doneBytes += item.size;
        const message: string = (e as Error).message;
        if (result.errors.length < 8) {
          result.errors.push(item.relative + '：' + message);
        }
        hilog.warn(DOMAIN, TAG, '[XHBR] mirror failed %{public}s: %{public}s', item.relative, message);
      }
    }
    hilog.info(DOMAIN, TAG,
      '[XHBR] mirror done pushed=%{public}d skipped=%{public}d failed=%{public}d bytes=%{public}d',
      result.pushed, result.skipped, result.failed, result.bytes);
    return result;
  }

  private walk(dir: string, prefix: string, out: MirrorFile[]) {
    let names: string[] = [];
    try {
      names = fs.listFileSync(dir);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, '[XHBR] mirror list failed %{public}s', (e as Error).message);
      return;
    }
    for (let i = 0; i < names.length; i++) {
      const name: string = names[i];
      if (name.startsWith('.') || name.endsWith('.xhbr-part')) continue;
      const full: string = dir + '/' + name;
      let stat: fs.Stat;
      try {
        stat = fs.statSync(full);
      } catch {
        continue;
      }
      const relative: string = prefix.length === 0 ? name : prefix + '/' + name;
      if (stat.isDirectory()) {
        this.walk(full, relative, out);
      } else if (stat.size >= 0) {
        const item = new MirrorFile();
        item.localPath = full;
        item.relative = relative;
        item.size = stat.size;
        item.mtime = Math.floor(stat.mtime * 1000);
        out.push(item);
      }
    }
  }

  private async alreadySame(remoteParent: string, item: MirrorFile): Promise<boolean> {
    const list: MirrorListEntry[] = await this.listDir(remoteParent);
    const name: string = this.lastNameOf(item.relative);
    for (let i = 0; i < list.length; i++) {
      if (list[i].name === name && !list[i].isDir && list[i].size === item.size) {
        return true;
      }
    }
    return false;
  }

  private async listDir(path: string): Promise<MirrorListEntry[]> {
    const cached: MirrorListEntry[] | undefined = this.remoteIndex.get(path);
    if (cached !== undefined) return cached;
    const entries: MirrorListEntry[] = [];
    let offset: number = 0;
    while (true) {
      const url: string = this.base() + '/v1/fs/list?t=' + encodeURIComponent(this.token)
        + '&root=shared&path=' + encodeURIComponent(path)
        + '&offset=' + offset + '&limit=500';
      let resp: MirrorListResp;
      try {
        const text: string = await this.getText(url);
        resp = JSON.parse(text) as MirrorListResp;
      } catch {
        break;
      }
      if (!resp.ok) break;
      const page: MirrorListEntry[] = resp.entries !== undefined ? resp.entries : [];
      for (let i = 0; i < page.length; i++) {
        entries.push(page[i]);
      }
      if (page.length === 0 || resp.nextOffset <= offset) break;
      offset = resp.nextOffset;
    }
    this.remoteIndex.set(path, entries);
    return entries;
  }

  private async ensureRemoteDir(path: string): Promise<void> {
    if (path.length === 0) return;
    const cached: MirrorListEntry[] | undefined = this.remoteIndex.get(path);
    if (cached !== undefined) return;
    const parts: string[] = path.split('/');
    let walked: string = '';
    for (let i = 0; i < parts.length; i++) {
      if (parts[i].length === 0) continue;
      walked = walked.length === 0 ? parts[i] : walked + '/' + parts[i];
      const url: string = this.base() + '/v1/fs/mkdir?t=' + encodeURIComponent(this.token)
        + '&root=shared&path=' + encodeURIComponent(walked);
      const text: string = await this.postText(url);
      const resp: MirrorSimpleResp = JSON.parse(text) as MirrorSimpleResp;
      if (!resp.ok) {
        throw new Error(resp.error !== undefined && resp.error.length > 0 ? resp.error : '创建目录失败');
      }
    }
  }

  private async pushOne(item: MirrorFile, remotePath: string, onSent: (sent: number) => void): Promise<void> {
    if (item.size <= 4 * 1024 * 1024) {
      const buffer: ArrayBuffer = new ArrayBuffer(item.size);
      let data: ArrayBuffer = buffer;
      const file: fs.File = fs.openSync(item.localPath, fs.OpenMode.READ_ONLY);
      try {
        if (item.size > 0) {
          const got: number = fs.readSync(file.fd, buffer, { offset: 0, length: item.size });
          if (got <= 0) throw new Error('读取本地文件失败');
          if (got < item.size) data = buffer.slice(0, got);
        }
      } finally {
        fs.closeSync(file);
      }
      const url: string = this.base() + '/v1/fs/content?t=' + encodeURIComponent(this.token)
        + '&root=shared&path=' + encodeURIComponent(remotePath)
        + '&offset=0&total=' + data.byteLength;
      const resp: MirrorSimpleResp = JSON.parse(await this.putBytes(url, data)) as MirrorSimpleResp;
      if (!resp.ok) throw new Error(resp.error !== undefined && resp.error.length > 0 ? resp.error : '上传失败');
      onSent(item.size);
      return;
    }
    const file: fs.File = fs.openSync(item.localPath, fs.OpenMode.READ_ONLY);
    try {
      let offset: number = 0;
      while (offset < item.size) {
        if (this.cancelled) throw new Error('已取消');
        const want: number = Math.min(CHUNK, item.size - offset);
        const buffer: ArrayBuffer = new ArrayBuffer(want);
        const read: number = fs.readSync(file.fd, buffer, { offset: 0, length: want });
        if (read <= 0) throw new Error('读取本地文件提前结束');
        const used: number = Math.min(read, want);
        const chunk: ArrayBuffer = used === want ? buffer : buffer.slice(0, used);
        const url: string = this.base() + '/v1/fs/content?t=' + encodeURIComponent(this.token)
          + '&root=shared&path=' + encodeURIComponent(remotePath)
          + '&offset=' + offset + '&total=' + item.size;
        const resp: MirrorSimpleResp = JSON.parse(await this.putBytes(url, chunk)) as MirrorSimpleResp;
        if (!resp.ok) throw new Error(resp.error !== undefined && resp.error.length > 0 ? resp.error : '上传失败');
        offset += used;
        onSent(offset);
      }
    } finally {
      fs.closeSync(file);
    }
  }

  private base(): string {
    return 'http://' + this.ip + ':18083';
  }

  private parentOf(path: string): string {
    const idx: number = path.lastIndexOf('/');
    return idx <= 0 ? '' : path.substring(0, idx);
  }

  private lastNameOf(path: string): string {
    const idx: number = path.lastIndexOf('/');
    return idx < 0 ? path : path.substring(idx + 1);
  }

  private async getText(url: string): Promise<string> {
    const client = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        connectTimeout: 4000,
        readTimeout: 12000,
        expectDataType: http.HttpDataType.STRING
      };
      const resp = await client.request(url, options);
      const result: string | Object | ArrayBuffer = resp.result;
      const text: string = typeof result === 'string' ? result : JSON.stringify(result);
      if (resp.responseCode !== 200) {
        throw new Error('HTTP ' + resp.responseCode);
      }
      return text;
    } finally {
      client.destroy();
    }
  }

  private async postText(url: string): Promise<string> {
    const client = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        connectTimeout: 4000,
        readTimeout: 12000,
        expectDataType: http.HttpDataType.STRING
      };
      const resp = await client.request(url, options);
      const result: string | Object | ArrayBuffer = resp.result;
      const text: string = typeof result === 'string' ? result : JSON.stringify(result);
      if (resp.responseCode !== 200) {
        throw new Error('HTTP ' + resp.responseCode);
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
        connectTimeout: 6000,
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
        throw new Error('HTTP ' + resp.responseCode);
      }
      return text;
    } finally {
      client.destroy();
    }
  }
}
