import { common } from '@kit.AbilityKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { systemShare } from '@kit.ShareKit';
import { safeExportFileName } from './TextExportFileName';
import {
  normalizeShareTitle,
  SYSTEM_SHARE_TEXT_BUDGET_BYTES,
  utf8TextByteLength
} from './SystemSharePolicy';
import {
  structuredShareExtension,
  structuredShareFallbackName,
  structuredShareLabel,
  structuredShareUtd,
  StructuredShareKind
} from './StructuredSharePolicy';

export interface SystemShareResult {
  opened: boolean;
  message: string;
}

export type ShareFileKind = 'image' | 'video' | 'pdf' | 'file' | StructuredShareKind;

const STRUCTURED_SHARE_DIR: string = '/icloud_structured_share';
const STRUCTURED_SHARE_MAX_AGE_MS: number = 24 * 60 * 60 * 1000;
const STRUCTURED_SHARE_PREFIX: string = 'share_';

function utdForFileKind(kind: ShareFileKind): string {
  if (kind === 'image') {
    return uniformTypeDescriptor.UniformDataType.IMAGE;
  }
  if (kind === 'video') {
    return uniformTypeDescriptor.UniformDataType.VIDEO;
  }
  if (kind === 'pdf') {
    return uniformTypeDescriptor.UniformDataType.PDF;
  }
  if (kind === 'markdown' || kind === 'vcard' || kind === 'ics') {
    return structuredShareUtd(kind);
  }
  return uniformTypeDescriptor.UniformDataType.FILE;
}

function labelForFileKind(kind: ShareFileKind): string {
  if (kind === 'image') {
    return 'IMAGE';
  }
  if (kind === 'video') {
    return 'VIDEO';
  }
  if (kind === 'markdown' || kind === 'vcard' || kind === 'ics') {
    return structuredShareLabel(kind);
  }
  return 'FILE';
}

function pruneStructuredShareCache(directory: string, nowMs: number): void {
  try {
    const names: string[] = fs.listFileSync(directory);
    for (let index: number = 0; index < names.length; index++) {
      const name: string = names[index];
      if (!name.startsWith(STRUCTURED_SHARE_PREFIX)) {
        continue;
      }
      const path: string = directory + '/' + name;
      try {
        const stat: fs.Stat = fs.statSync(path);
        if (nowMs - stat.mtime > STRUCTURED_SHARE_MAX_AGE_MS) {
          fs.unlinkSync(path);
        }
      } catch (error) {
        // A file already removed by another cleanup is not a share failure.
      }
    }
  } catch (error) {
    // Cache pruning is best effort and must not block a new share.
  }
}

export async function showTextSharePanel(context: common.UIAbilityContext,
  rawTitle: string, content: string, markdown: boolean): Promise<SystemShareResult> {
  if (content.trim().length === 0) {
    return { opened: false, message: '没有可分享的内容' };
  }
  if (utf8TextByteLength(content) > SYSTEM_SHARE_TEXT_BUDGET_BYTES) {
    return { opened: false, message: '内容过大，请改用保存文件' };
  }
  try {
    const record: systemShare.SharedRecord = {
      utd: markdown
        ? uniformTypeDescriptor.UniformDataType.MARKDOWN
        : uniformTypeDescriptor.UniformDataType.PLAIN_TEXT,
      content: content,
      title: normalizeShareTitle(rawTitle, '星河桥内容'),
      label: 'TEXT'
    };
    const controller: systemShare.ShareController =
      new systemShare.ShareController(new systemShare.SharedData(record));
    await controller.show(context, {
      previewMode: systemShare.SharePreviewMode.DEFAULT
    });
    return { opened: true, message: '系统分享面板已打开' };
  } catch (error) {
    const code: number = (error as BusinessError).code;
    return {
      opened: false,
      message: code === 1003702002
        ? '内容过大，请改用保存文件'
        : '无法打开系统分享面板，请稍后重试'
    };
  }
}

export async function showMediaSharePanel(context: common.UIAbilityContext,
  rawTitle: string, uri: string, video: boolean): Promise<SystemShareResult> {
  return showFileSharePanel(context, rawTitle, uri, video ? 'video' : 'image');
}

export async function showFileSharePanel(context: common.UIAbilityContext,
  rawTitle: string, uri: string, kind: ShareFileKind): Promise<SystemShareResult> {
  if (uri.trim().length === 0) {
    return { opened: false, message: '没有可分享的文件' };
  }
  try {
    const record: systemShare.SharedRecord = {
      utd: utdForFileKind(kind),
      uri: uri,
      title: normalizeShareTitle(rawTitle, '星河桥文件'),
      label: labelForFileKind(kind)
    };
    const controller: systemShare.ShareController =
      new systemShare.ShareController(new systemShare.SharedData(record));
    await controller.show(context, {
      previewMode: kind === 'image' || kind === 'video'
        ? systemShare.SharePreviewMode.DETAIL
        : systemShare.SharePreviewMode.DEFAULT
    });
    return { opened: true, message: '系统分享面板已打开' };
  } catch (error) {
    const code: number = (error as BusinessError).code;
    return {
      opened: false,
      message: code === 1003702002
        ? '文件过大，无法打开分享面板'
        : '无法打开文件分享面板，请稍后重试'
    };
  }
}

export async function showStructuredSharePanel(context: common.UIAbilityContext,
  rawTitle: string, content: string, rawFileName: string,
  kind: StructuredShareKind): Promise<SystemShareResult> {
  if (content.trim().length === 0) {
    return { opened: false, message: '没有可分享的内容' };
  }
  const directory: string = context.cacheDir + STRUCTURED_SHARE_DIR;
  const nowMs: number = Date.now();
  try {
    if (!fs.accessSync(directory)) {
      fs.mkdirSync(directory, true);
    }
    pruneStructuredShareCache(directory, nowMs);
    const extension: string = structuredShareExtension(kind);
    const fileName: string = safeExportFileName(
      rawFileName,
      structuredShareFallbackName(kind),
      extension
    );
    const path: string = directory + '/' + STRUCTURED_SHARE_PREFIX +
      nowMs.toString() + '_' + fileName;
    const file: fs.File = fs.openSync(
      path,
      fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC
    );
    try {
      fs.writeSync(file.fd, content);
    } finally {
      fs.closeSync(file);
    }
    return await showFileSharePanel(
      context,
      rawTitle,
      fileUri.getUriFromPath(path),
      kind
    );
  } catch (error) {
    return { opened: false, message: '无法准备分享文件，请稍后重试' };
  }
}
