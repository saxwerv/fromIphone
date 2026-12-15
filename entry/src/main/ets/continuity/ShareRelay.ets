import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0007;
const TAG: string = 'XHBR-SHARE-RELAY';
const APP_BUNDLE: string = 'com.example.blelive';

export const SHARE_PUSH_REQUEST_EVENT: string =
  'com.example.blelive.XHBR_SHARE_PUSH_REQUEST';
export const SHARE_PUSH_RESULT_EVENT: string =
  'com.example.blelive.XHBR_SHARE_PUSH_RESULT';
export const SHARE_PUSH_WAIT_MS: number = 1600;

export interface SharePushRequest {
  requestId: string;
  eventId: string;
  kind: string;
  value: string;
  title: string;
  createdAt: number;
}

export interface SharePushResult {
  requestId: string;
  delivered: boolean;
  message: string;
}

function publishEvent(event: string, payload: Object): Promise<void> {
  return new Promise<void>((resolve, reject) => {
    commonEventManager.publish(
      event,
      {
        bundleName: APP_BUNDLE,
        data: JSON.stringify(payload)
      },
      (error: BusinessError): void => {
        if (error) {
          reject(new Error(error.message));
          return;
        }
        resolve();
      }
    );
  });
}

export async function publishSharePush(
  request: SharePushRequest
): Promise<void> {
  await publishEvent(SHARE_PUSH_REQUEST_EVENT, request);
}

export async function publishShareResult(
  result: SharePushResult
): Promise<void> {
  await publishEvent(SHARE_PUSH_RESULT_EVENT, result);
}

export function parseSharePushRequest(
  raw: string | undefined
): SharePushRequest | null {
  if (raw === undefined || raw.length === 0) return null;
  try {
    const value = JSON.parse(raw) as Record<string, Object>;
    const requestId = `${value['requestId'] ?? ''}`.trim();
    const eventId = `${value['eventId'] ?? ''}`.trim();
    const kind = `${value['kind'] ?? ''}`.trim().toLowerCase();
    const text = `${value['value'] ?? ''}`.trim();
    const title = `${value['title'] ?? ''}`.trim();
    const createdAt = Number(`${value['createdAt'] ?? 0}`);
    if (requestId.length === 0 || eventId.length === 0 || text.length === 0 ||
      (kind !== 'url' && kind !== 'text')) {
      return null;
    }
    return {
      requestId,
      eventId,
      kind,
      value: text,
      title,
      createdAt: Number.isFinite(createdAt) ? createdAt : Date.now()
    };
  } catch {
    return null;
  }
}

export function waitForShareResult(
  requestId: string,
  timeoutMs: number = SHARE_PUSH_WAIT_MS
): Promise<boolean> {
  return new Promise<boolean>((resolve) => {
    let settled: boolean = false;
    let subscriber: commonEventManager.CommonEventSubscriber | null = null;
    let timer: number = -1;

    const finish = (delivered: boolean): void => {
      if (settled) return;
      settled = true;
      if (timer !== -1) clearTimeout(timer);
      if (subscriber !== null) {
        commonEventManager.unsubscribe(subscriber);
      }
      resolve(delivered);
    };

    commonEventManager.createSubscriber({
      events: [SHARE_PUSH_RESULT_EVENT]
    }).then((created: commonEventManager.CommonEventSubscriber): void => {
      subscriber = created;
      if (settled) {
        commonEventManager.unsubscribe(created);
        return;
      }
      commonEventManager.subscribe(created,
        (error: BusinessError, data: commonEventManager.CommonEventData): void => {
          if (error) {
            hilog.warn(DOMAIN, TAG,
              'result subscribe callback error: %{public}s', error.message);
            return;
          }
          try {
            const value = JSON.parse(data.data ?? '') as Record<string, Object>;
            if (`${value['requestId'] ?? ''}` !== requestId) return;
            finish(`${value['delivered'] ?? false}` === 'true');
          } catch {
            // Ignore unrelated malformed result events.
          }
        });
    }).catch((error: BusinessError): void => {
      hilog.warn(DOMAIN, TAG,
        'result subscriber create failed: %{public}s', error.message);
      finish(false);
    });

    timer = setTimeout((): void => {
      finish(false);
    }, timeoutMs);
  });
}
