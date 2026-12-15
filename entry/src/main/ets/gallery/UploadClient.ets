import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';

/** iPhone 星河桥 /v1/upload 的响应体；失败时只有 ok/error。 */
interface UploadResp {
  ok?: boolean;
  id?: string;
  name?: string;
  error?: string;
}

interface FilePayload {
  data: ArrayBuffer;
  /** 文件修改时间（毫秒），拿不到时为 0 */
  mtimeMs: number;
}

export interface UploadResult {
  ok: boolean;
  statusCode: number;
  assetId: string;
  error: string;
}

/**
 * 把本机照片 POST 到 iPhone 星河桥的 /v1/upload。
 *
 * 所有失败都收敛成 UploadResult 返回，不向页面抛异常，
 * 这样批量上传时单张失败不会中断后面的照片。
 */
export class UploadClient {
  async upload(baseUrl: string, token: string, filePath: string, fileName: string): Promise<UploadResult> {
    let payload: FilePayload;
    try {
      payload = await this.readFile(filePath);
    } catch (e) {
      return { ok: false, statusCode: 0, assetId: '', error: '读取图片失败：' + (e as Error).message };
    }

    const url: string = this.buildUrl(baseUrl, token, fileName, payload.mtimeMs);
    const headers: Record<string, string> = {
      'Content-Type': this.contentType(fileName)
    };
    const options: http.HttpRequestOptions = {
      method: http.RequestMethod.POST,
      extraData: payload.data,
      header: headers,
      connectTimeout: 8000,
      readTimeout: 60000,
      expectDataType: http.HttpDataType.STRING
    };

    const client = http.createHttp();
    try {
      const resp: http.HttpResponse = await client.request(url, options);
      return this.parseResponse(resp);
    } catch (e) {
      return { ok: false, statusCode: 0, assetId: '', error: (e as Error).message };
    } finally {
      client.destroy();
    }
  }

  private async readFile(path: string): Promise<FilePayload> {
    const file: fs.File = await this.openReadOnly(path);
    try {
      const stat: fs.Stat = await fs.stat(file.fd);
      const size: number = stat.size;
      if (size <= 0) throw new Error('文件为空');
      const buffer: ArrayBuffer = new ArrayBuffer(size);
      const read: number = await fs.read(file.fd, buffer);
      const data: ArrayBuffer = read >= size ? buffer : buffer.slice(0, read);
      const mtimeMs: number = stat.mtime > 0 ? Math.floor(stat.mtime * 1000) : 0;
      return { data: data, mtimeMs: mtimeMs };
    } finally {
      await fs.close(file);
    }
  }

  /** 图库 uri 去掉 file:// 后是 media/Photo/...，两种写法都试一次。 */
  private async openReadOnly(path: string): Promise<fs.File> {
    try {
      return await fs.open(path, fs.OpenMode.READ_ONLY);
    } catch (e) {
      if (path.startsWith('file://')) throw e as Error;
      return await fs.open('file://' + path, fs.OpenMode.READ_ONLY);
    }
  }

  private buildUrl(baseUrl: string, token: string, fileName: string, mtimeMs: number): string {
    let endpoint: string = baseUrl.trim();
    while (endpoint.endsWith('/')) {
      endpoint = endpoint.substring(0, endpoint.length - 1);
    }
    let url: string = endpoint + '/v1/upload?t=' + encodeURIComponent(token.trim())
      + '&name=' + encodeURIComponent(fileName);
    if (mtimeMs > 0) url = url + '&mtime=' + mtimeMs;
    return url;
  }

  private contentType(fileName: string): string {
    const lower: string = fileName.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.heic') || lower.endsWith('.heif')) return 'image/heic';
    return 'image/jpeg';
  }

  private parseResponse(resp: http.HttpResponse): UploadResult {
    const statusCode: number = resp.responseCode;
    const text: string = typeof resp.result === 'string' ? resp.result : '';
    if (text.length === 0) {
      return { ok: false, statusCode: statusCode, assetId: '', error: 'HTTP ' + statusCode + ' 无返回内容' };
    }
    let body: UploadResp;
    try {
      body = JSON.parse(text) as UploadResp;
    } catch (e) {
      return { ok: false, statusCode: statusCode, assetId: '', error: '返回内容不是 JSON' };
    }
    const assetId: string = body.id !== undefined ? body.id : '';
    if (statusCode === 200 && body.ok === true) {
      return { ok: true, statusCode: statusCode, assetId: assetId, error: '' };
    }
    const error: string = body.error !== undefined && body.error.length > 0
      ? body.error
      : 'HTTP ' + statusCode;
    return { ok: false, statusCode: statusCode, assetId: assetId, error: error };
  }
}
