import { bundleManager, common, Want } from '@kit.AbilityKit';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { petalMaps } from '@kit.MapKit';
import { filePreview } from '@kit.PreviewKit';
import { systemShare } from '@kit.ShareKit';
import { call } from '@kit.TelephonyKit';
import { http } from '@kit.NetworkKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  HUAWEI_BILIBILI_ABILITY,
  HUAWEI_BILIBILI_BUNDLE,
  RouteContentKind,
  RouteDecision,
  RouteKind,
  SharedItem,
  SharedItemKind,
  extractOtpCode,
  normalizePublicHttpsUrl
} from './ContentRouter';
import { ContinuitySource } from './ContinuityRecord';

const DOMAIN: number = 0x0007;
const TAG: string = 'XHBR-CONTENT-ACTION';
const MAX_FILE_BYTES: number = 32 * 1024 * 1024;

export enum ContentActionOutcome {
  SUCCESS = 'success',
  FALLBACK = 'fallback',
  COPY_REQUIRED = 'copy_required',
  ERROR = 'error',
  UNSUPPORTED = 'unsupported'
}

export enum ContentActionState {
  READY = 'ready',
  CONFIRM = 'confirm',
  RUNNING = 'running',
  SUCCESS = 'success',
  FALLBACK = 'fallback',
  COPY_REQUIRED = 'copy_required',
  UNSUPPORTED = 'unsupported',
  ERROR = 'error',
  EXPIRED = 'expired'
}

export interface ContentActionConfig {
  directHost: string;
  directPort: number;
  directToken: string;
}

export interface ContentActionResult {
  ok: boolean;
  outcome: ContentActionOutcome;
  message: string;
  localPath: string;
  fileUri: string;
  fileName: string;
  fileMime: string;
}

export class ContentActionService {
  private static instance: ContentActionService = new ContentActionService();

  static get shared(): ContentActionService {
    return ContentActionService.instance;
  }

  private constructor() {
  }

  async execute(
    context: common.UIAbilityContext,
    decision: RouteDecision,
    item: SharedItem | null,
    source: ContinuitySource,
    config: ContentActionConfig,
    routeOverride: RouteKind | null = null
  ): Promise<ContentActionResult> {
    const route: RouteKind = routeOverride !== null ? routeOverride : decision.route;
    try {
      switch (route) {
        case RouteKind.CONTINUE:
        case RouteKind.OPEN_APP:
          return await this.openAppOrFallback(context, decision, item);
        case RouteKind.BROWSER:
          return await this.openBrowserResult(
            context,
            decision.uri.length > 0 ? decision.uri : decision.fallbackUrl
          );
        case RouteKind.TRACK:
          return await this.openBrowserResult(
            context,
            decision.uri.length > 0 ? decision.uri : decision.fallbackUrl
          );
        case RouteKind.MAP:
          return await this.openMap(context, decision.uri);
        case RouteKind.DIAL:
          return await this.dial(context, decision.uri);
        case RouteKind.SMS:
          return await this.composeSms(context, decision.uri, item);
        case RouteKind.COPY_OTP:
          return await this.copyOtp(item, decision);
        case RouteKind.SAVE_FILE:
          return await this.prepareFile(context, decision, item, source, config);
        case RouteKind.UNSUPPORTED:
          return await this.copyUnsupported(item);
        default:
          return failed('当前内容没有可执行动作');
      }
    } catch (error) {
      const message: string = this.errorMessage(error);
      hilog.warn(DOMAIN, TAG, 'action route=%{public}s failed: %{public}s',
        route, message);
      return failed(message);
    }
  }

  async copyValue(value: string, label: string = '内容已复制'): Promise<ContentActionResult> {
    try {
      const data = pasteboard.createData(
        pasteboard.MIMETYPE_TEXT_PLAIN,
        value
      );
      await pasteboard.getSystemPasteboard().setData(data);
      return success(label);
    } catch (error) {
      return failed('复制失败：' + this.errorMessage(error));
    }
  }

  async saveDownloadedFile(
    context: common.UIAbilityContext,
    localPath: string,
    fileName: string
  ): Promise<ContentActionResult> {
    if (localPath.length === 0) return failed('没有可保存的本地文件');
    try {
      const documentPicker = new picker.DocumentViewPicker(context);
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [fileName];
      const uris: string[] = await documentPicker.save(options);
      if (uris.length === 0 || uris[0].length === 0) {
        return failed('已取消保存');
      }
      const src = await fs.open(localPath, fs.OpenMode.READ_ONLY);
      const dst = await fs.open(uris[0], fs.OpenMode.READ_WRITE);
      try {
        await fs.copyFile(src.fd, dst.fd);
      } finally {
        await fs.close(src);
        await fs.close(dst);
      }
      return success('文件已保存');
    } catch (error) {
      return failed('保存失败：' + this.errorMessage(error));
    }
  }

  async shareDownloadedFile(
    context: common.UIAbilityContext,
    fileUriValue: string,
    mime: string,
    title: string
  ): Promise<ContentActionResult> {
    if (fileUriValue.length === 0) return failed('没有可分享的本地文件');
    try {
      const record: systemShare.SharedRecord = {
        utd: this.uniformTypeForMime(mime),
        uri: fileUriValue,
        title
      };
      const data = new systemShare.SharedData(record);
      const controller = new systemShare.ShareController(data);
      await controller.show(context, {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DEFAULT
      });
      return success('已打开系统分享');
    } catch (error) {
      return failed('分享失败：' + this.errorMessage(error));
    }
  }

  async shareText(
    context: common.UIAbilityContext,
    text: string,
    title: string
  ): Promise<ContentActionResult> {
    if (text.length === 0) return failed('没有可分享的文本');
    try {
      const data = new systemShare.SharedData({
        utd: utd.UniformDataType.PLAIN_TEXT,
        content: text,
        title
      });
      const controller = new systemShare.ShareController(data);
      await controller.show(context, {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DEFAULT
      });
      return success('已打开系统分享');
    } catch (error) {
      return failed('分享失败：' + this.errorMessage(error));
    }
  }

  private async openAppOrFallback(
    context: common.UIAbilityContext,
    decision: RouteDecision,
    item: SharedItem | null
  ): Promise<ContentActionResult> {
    const uri: string = decision.uri.trim();
    if (uri.length === 0) return this.copyFallback(decision, item);

    if (decision.bundleName !== undefined &&
      decision.bundleName.length > 0) {
      try {
        await this.startViewIntent(
          context,
          uri,
          false,
          decision.bundleName,
          decision.abilityName ?? ''
        );
        return success(decision.label + '：已打开目标 App');
      } catch (error) {
        hilog.warn(DOMAIN, TAG,
          'native app failed bundle=%{public}s: %{public}s',
          decision.bundleName, this.errorMessage(error));
      }
    }

    // HTTPS App Linking can miss when the target manifest only registered a
    // custom scheme. Keep the original URL for the final browser fallback, but
    // try the verified app-home scheme before giving up on native launch.
    const nativeUri: string = (decision.nativeUri ?? '').trim();
    if (nativeUri.length > 0 && nativeUri !== uri &&
      !nativeUri.startsWith('http://') && !nativeUri.startsWith('https://')) {
      try {
        await this.startViewIntent(
          context,
          nativeUri,
          false,
          decision.bundleName ?? '',
          decision.abilityName ?? ''
        );
        return success(decision.label + '：已打开目标 App');
      } catch (error) {
        hilog.warn(DOMAIN, TAG,
          'native scheme failed bundle=%{public}s: %{public}s',
          decision.bundleName ?? '', this.errorMessage(error));
      }
    }

    if (uri.startsWith('http://') || uri.startsWith('https://')) {
      try {
        await context.openLink(normalizePublicHttpsUrl(uri), {
          appLinkingOnly: true
        });
        return success(decision.label + '：已交给系统打开');
      } catch (error) {
        hilog.warn(DOMAIN, TAG, 'app linking failed: %{public}s',
          this.errorMessage(error));
        try {
          await context.openLink(normalizePublicHttpsUrl(uri), {
            appLinkingOnly: false
          });
          return success(decision.label + '：已交给系统打开');
        } catch (fallbackError) {
          hilog.warn(DOMAIN, TAG, 'openLink failed: %{public}s',
            this.errorMessage(fallbackError));
          return this.openBrowserFallback(context, decision, item);
        }
      }
    }

    if (!this.canOpenLink(uri)) {
      return this.openBrowserFallback(context, decision, item);
    }
    try {
      await this.startViewIntent(context, uri, false);
      return success(decision.label + '：已打开目标 App');
    } catch (error) {
      const code: number = this.errorCode(error);
      hilog.warn(DOMAIN, TAG,
        'app uri failed code=%{public}d message=%{public}s',
        code, this.errorMessage(error));
      return this.openBrowserFallback(context, decision, item);
    }
  }

  private async openBrowserFallback(
    context: common.UIAbilityContext,
    decision: RouteDecision,
    item: SharedItem | null
  ): Promise<ContentActionResult> {
    const fallback: string = normalizePublicHttpsUrl(decision.fallbackUrl);
    if (fallback.length === 0) return this.copyFallback(decision, item);
    const opened: ContentActionResult = await this.openBrowserResult(
      context,
      fallback
    );
    if (opened.ok) {
      opened.outcome = ContentActionOutcome.FALLBACK;
      opened.message = '目标 App 不可用，已在浏览器打开';
    }
    return opened;
  }

  private async openBrowserResult(
    context: common.UIAbilityContext,
    uri: string
  ): Promise<ContentActionResult> {
    const url: string = normalizePublicHttpsUrl(uri);
    if (url.length === 0) return failed('当前没有可打开的公开链接');
    try {
      await this.startViewIntent(context, url, true);
      return success('已在浏览器打开');
    } catch (error) {
      return failed('浏览器打开失败：' + this.errorMessage(error));
    }
  }

  private async openMap(
    context: common.UIAbilityContext,
    address: string
  ): Promise<ContentActionResult> {
    const text: string = address.trim();
    if (text.length === 0) return failed('地址为空');
    try {
      const params: petalMaps.TextSearchParams = {
        destinationName: text
      };
      await petalMaps.openMapTextSearch(context, params);
      return success('已在地图中搜索地址');
    } catch (error) {
      const code: number = this.errorCode(error);
      if (code === 801) return failed('当前设备不支持地图应用');
      return failed('地图打开失败：' + this.errorMessage(error));
    }
  }

  private async dial(
    context: common.UIAbilityContext,
    phone: string
  ): Promise<ContentActionResult> {
    const number: string = phone.trim();
    if (number.length === 0) return failed('电话号码为空');
    try {
      await call.makeCall(context, number);
      return success('已打开拨号盘');
    } catch (error) {
      return failed('拨号盘打开失败：' + this.errorMessage(error));
    }
  }

  private async composeSms(
    context: common.UIAbilityContext,
    phone: string,
    item: SharedItem | null
  ): Promise<ContentActionResult> {
    const number: string = phone.trim();
    if (number.length === 0) return failed('电话号码为空');
    const content: string = item !== null && item.kind === SharedItemKind.TEXT &&
      item.value.indexOf(number) < 0 ? item.value : '';
    const uri: string = `smsto:${number}`;
    const want: Want = {
      bundleName: 'com.ohos.mms',
      abilityName: 'com.ohos.mms.MainAbility',
      action: 'ohos.want.action.sendData',
      uri
    };
    if (content.length > 0) {
      want.parameters = { content };
    }
    try {
      await context.startAbility(want);
      return success('已打开短信编辑界面');
    } catch (error) {
      const code: number = this.errorCode(error);
      hilog.warn(DOMAIN, TAG,
        'sms compose failed code=%{public}d message=%{public}s',
        code, this.errorMessage(error));
      return failed('短信编辑界面不可用；号码可复制后手动发送');
    }
  }

  private async copyOtp(
    item: SharedItem | null,
    decision: RouteDecision
  ): Promise<ContentActionResult> {
    const sourceText: string = item !== null ? item.value : decision.uri;
    const code: string = extractOtpCode(sourceText);
    if (code.length === 0) return failed('没有识别到有效验证码');
    const copied: ContentActionResult = await this.copyValue(
      code,
      '验证码已复制，120 秒内有效'
    );
    return copied;
  }

  private async copyUnsupported(item: SharedItem | null): Promise<ContentActionResult> {
    if (item === null || item.value.length === 0) {
      return failed('当前内容没有可复制的正文');
    }
    return this.copyValue(item.value, '内容已复制');
  }

  private async copyFallback(
    decision: RouteDecision,
    item: SharedItem | null
  ): Promise<ContentActionResult> {
    const value: string = item !== null ? item.value : decision.uri;
    if (value.length === 0) return failed('没有可复制的回退内容');
    const copied: ContentActionResult = await this.copyValue(
      value,
      '已复制，可手动打开'
    );
    copied.outcome = ContentActionOutcome.COPY_REQUIRED;
    return copied;
  }

  private async prepareFile(
    context: common.UIAbilityContext,
    decision: RouteDecision,
    item: SharedItem | null,
    source: ContinuitySource,
    config: ContentActionConfig
  ): Promise<ContentActionResult> {
    if (item === null || item.kind !== SharedItemKind.FILE) {
      return failed('文件元数据不完整');
    }
    if (source !== ContinuitySource.DIRECT) {
      return metadataOnly(
        '中继只提供文件元数据；请回到同一局域网后重新分享'
      );
    }
    if (item.id.length === 0 || item.value.length === 0) {
      return metadataOnly('当前只有文件元数据，没有可下载正文');
    }
    if (item.size > MAX_FILE_BYTES) {
      return metadataOnly('文件超过 32 MB，已停止局域网下载');
    }
    if (config.directHost.length === 0 || config.directToken.length === 0) {
      return metadataOnly('未配置 iPhone 局域网文件地址');
    }

    const fileName: string = this.safeFileName(item);
    const localPath: string = `${context.cacheDir}/continuity_${fileName}`;
    try {
      const bytes: ArrayBuffer = await this.downloadDirectFile(item, config);
      if (bytes.byteLength === 0 || bytes.byteLength > MAX_FILE_BYTES) {
        return metadataOnly('文件为空或超过 32 MB，未打开');
      }
      const file = await fs.open(
        localPath,
        fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC
      );
      try {
        fs.writeSync(file.fd, bytes);
      } finally {
        await fs.close(file);
      }
    } catch (error) {
      return metadataOnly('文件下载失败：' + this.errorMessage(error));
    }

    const uri: string = fileUri.getUriFromPath(localPath);
    const mime: string = item.mime.length > 0 ? item.mime : 'application/octet-stream';
    let message: string = '文件已下载';
    if (decision.contentKind === RouteContentKind.DOCUMENT) {
      try {
        const previewInfo: filePreview.PreviewInfo = {
          title: fileName,
          uri,
          mimeType: mime
        };
        await filePreview.openPreview(context, previewInfo);
        message = '文件已下载并打开预览';
      } catch (error) {
        message = '文件已下载，但预览失败：' + this.errorMessage(error);
      }
    } else {
      try {
        const shared: ContentActionResult =
          await this.shareDownloadedFile(context, uri, mime, fileName);
        if (!shared.ok) {
          message = '文件已下载，可手动保存或分享';
        } else {
          message = '文件已下载并打开系统分享';
        }
      } catch (error) {
        message = '文件已下载，可手动保存或分享';
      }
    }
    const result: ContentActionResult = success(message);
    result.localPath = localPath;
    result.fileUri = uri;
    result.fileName = fileName;
    result.fileMime = mime;
    return result;
  }

  private downloadDirectFile(
    item: SharedItem,
    config: ContentActionConfig
  ): Promise<ArrayBuffer> {
    return new Promise((resolve, reject) => {
      const req = http.createHttp();
      const explicit: string = item.value.trim();
      // The iPhone ticket already carries the exact listener URL. Prefer it
      // and fall back to the BLE-advertised endpoint for older tickets.
      const url: string =
        explicit.startsWith('http://') || explicit.startsWith('https://')
          ? explicit
          : `http://${config.directHost.trim()}:${config.directPort}` +
            `/v1/continuity/file?id=${encodeURIComponent(item.id)}` +
            `&t=${encodeURIComponent(config.directToken)}`;
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        connectTimeout: 6000,
        readTimeout: 30000,
        expectDataType: http.HttpDataType.ARRAY_BUFFER
      };
      req.request(url, options)
        .then((response) => {
          if (response.responseCode < 200 || response.responseCode >= 300) {
            reject(new Error(`HTTP ${response.responseCode}`));
            return;
          }
          if (!(response.result instanceof ArrayBuffer)) {
            reject(new Error('文件响应不是二进制'));
            return;
          }
          resolve(response.result);
        })
        .catch((error: Error) => reject(error))
        .finally(() => req.destroy());
    });
  }

  private canOpenLink(uri: string): boolean {
    // bundleManager.canOpenLink rejects some custom schemes even when the
    // system can launch them (verified with `aa start -U bilibili://...`),
    // which sent Bilibili links to the browser instead of the app.
    if (uri.startsWith('bilibili://')) return true;
    try {
      return bundleManager.canOpenLink(uri);
    } catch (error) {
      const code: number = this.errorCode(error);
      hilog.warn(DOMAIN, TAG,
        'canOpenLink unavailable code=%{public}d message=%{public}s',
        code, this.errorMessage(error));
      return false;
    }
  }

  private async startViewIntent(
    context: common.UIAbilityContext,
    uri: string,
    browsable: boolean,
    bundleName: string = '',
    abilityName: string = ''
  ): Promise<void> {
    const bilibiliNative: boolean = !browsable &&
      uri.trim().toLowerCase().startsWith('bilibili://');
    const targetBundle: string = bundleName.length > 0
      ? bundleName
      : (bilibiliNative ? HUAWEI_BILIBILI_BUNDLE : '');
    const want: Want = {
      action: 'ohos.want.action.viewData',
      uri
    };
    if (targetBundle.length > 0) want.bundleName = targetBundle;
    if (abilityName.length > 0) want.abilityName = abilityName;
    else if (bilibiliNative) want.abilityName = HUAWEI_BILIBILI_ABILITY;
    if (browsable) want.entities = ['entity.system.browsable'];
    await context.startAbility(want);
  }

  private safeFileName(item: SharedItem): string {
    let name: string = item.title.trim();
    if (name.length === 0) name = item.id;
    name = name.replace(/[\\/:*?"<>|]/g, '_');
    if (name.length > 120) name = name.substring(0, 120);
    if (name.indexOf('.') < 0) name += this.extensionForMime(item.mime);
    return name.length > 0 ? name : `continuity_${Date.now()}`;
  }

  private extensionForMime(mime: string): string {
    const lower: string = mime.toLowerCase();
    if (lower === 'application/pdf') return '.pdf';
    if (lower.indexOf('word') >= 0) return '.docx';
    if (lower.indexOf('sheet') >= 0) return '.xlsx';
    if (lower.indexOf('presentation') >= 0) return '.pptx';
    if (lower.startsWith('image/png')) return '.png';
    if (lower.startsWith('image/')) return '.jpg';
    if (lower.startsWith('video/')) return '.mp4';
    return '.bin';
  }

  private uniformTypeForMime(mime: string): string {
    try {
      const found: string = utd.getUniformDataTypeByMIMEType(mime);
      if (found.length > 0) return found;
    } catch {
      // Fall back to a generic file record.
    }
    return utd.UniformDataType.FILE;
  }

  private errorCode(error: Object): number {
    const code: number = (error as BusinessError).code;
    return typeof code === 'number' ? code : 0;
  }

  private errorMessage(error: Object): string {
    const message: string = (error as Error).message;
    return message !== undefined && message.length > 0 ? message : `${error}`;
  }
}

function success(message: string): ContentActionResult {
  return {
    ok: true,
    outcome: ContentActionOutcome.SUCCESS,
    message,
    localPath: '',
    fileUri: '',
    fileName: '',
    fileMime: ''
  };
}

function failed(message: string): ContentActionResult {
  return {
    ok: false,
    outcome: ContentActionOutcome.ERROR,
    message,
    localPath: '',
    fileUri: '',
    fileName: '',
    fileMime: ''
  };
}

function metadataOnly(message: string): ContentActionResult {
  return {
    ok: false,
    outcome: ContentActionOutcome.COPY_REQUIRED,
    message,
    localPath: '',
    fileUri: '',
    fileName: '',
    fileMime: ''
  };
}
