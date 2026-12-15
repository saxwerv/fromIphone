import { common, Want } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { HuaweiFileServer } from '../fs/HuaweiFileServer';
import { chooseLocalIP } from './LanAddress';
import {
  HuaweiContinuityStore,
  HuaweiShareEntry
} from './HuaweiContinuityStore';
import {
  publishSharePush,
  SharePushRequest,
  waitForShareResult
} from './ShareRelay';
import { compactShareUrl, firstHttpUrl } from './SharePayload';

const DOMAIN: number = 0x0007;
const TAG: string = 'XHBR-SHARE-PUSH';

export interface SharePushOutcome {
  entry: HuaweiShareEntry | null;
  connected: boolean;
  sent: boolean;
}

function safeFileName(name: string): string {
  const parts: string[] = name.split('/');
  const raw: string = parts.length > 0 ? parts[parts.length - 1] : 'file';
  const safe: string = raw.replace(/[\\/:*?"<>|]/g, '_').substring(0, 120);
  return safe.length > 0 ? safe : 'file';
}

/**
 * Shared by the main EntryAbility and the ShareExtensionAbility. The extension
 * runs outside the main app UI, so it starts the BLE link itself and waits
 * briefly for the iPhone before queueing the content.
 */
export async function pushSharedWant(
  want: Want,
  context: common.Context
): Promise<SharePushOutcome> {
  const entry: HuaweiShareEntry | null =
    HuaweiContinuityStore.shared.addFromWant(want, context);
  if (entry === null) {
    hilog.warn(DOMAIN, TAG, 'share payload not recognized');
    return {
      entry: null,
      connected: false,
      sent: false
    };
  }

  let value: string = '';
  let title: string = entry.title;
  let pushKind: string = entry.kind === 'file' ? 'url' : entry.kind;

  if (entry.kind === 'file') {
    const fileName: string = entry.fileName.length > 0
      ? entry.fileName
      : 'shared-file';
    const server: HuaweiFileServer = HuaweiFileServer.shared();
    server.prepareRoots(context);
    if (!server.isRunning()) {
      await server.start(context);
    }
    const sharedRoot: string = server.sharedRootPath();
    if (sharedRoot.length === 0) {
      throw new Error('shared root is unavailable');
    }
    const outbox: string = `${sharedRoot}/outbox`;
    if (!fs.accessSync(outbox)) {
      fs.mkdirSync(outbox, true);
    }
    const remoteName: string = `${Date.now()}-${safeFileName(fileName)}`;
    fs.copyFileSync(entry.filePath, `${outbox}/${remoteName}`);
    const ip: string = await chooseLocalIP();
    const url: string =
      `http://${ip}:${server.port()}/v1/fs/content` +
      `?t=${encodeURIComponent(server.token())}` +
      `&root=shared&path=${encodeURIComponent(`outbox/${remoteName}`)}`;
    value = url;
    if (title.length === 0) title = fileName;
  } else if (entry.kind === 'url') {
    value = compactShareUrl(entry.url);
  } else {
    const link: string = firstHttpUrl(entry.text);
    if (link.length > 0) {
      pushKind = 'url';
      value = compactShareUrl(link);
      title = '分享链接';
    } else {
      value = entry.text;
    }
  }

  const requestId: string = `${entry.id}-${Date.now()}`;
  const request: SharePushRequest = {
    requestId,
    eventId: entry.id,
    kind: pushKind,
    value,
    title,
    createdAt: entry.createdAt
  };
  const result: Promise<boolean> = waitForShareResult(requestId);
  await new Promise<void>((resolve: () => void): void => {
    setTimeout(resolve, 50);
  });
  try {
    await publishSharePush(request);
  } catch (error) {
    hilog.warn(DOMAIN, TAG,
      'share relay publish failed: %{public}s',
      (error as Error).message);
    return { entry, connected: false, sent: false };
  }
  const sent: boolean = await result;
  hilog.info(DOMAIN, TAG,
    'content shared id=%{public}s kind=%{public}s connected=%{public}s sent=%{public}s',
    entry.id, entry.kind, sent ? 'true' : 'false',
    sent ? 'true' : 'false');
  return { entry, connected: sent, sent };
}
