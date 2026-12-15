import { BusinessError, commonEventManager } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BleContentPush, BleLinkService } from '../BleLinkService';
import {
  parseSharePushRequest,
  publishShareResult,
  SHARE_PUSH_REQUEST_EVENT,
  SharePushRequest
} from './ShareRelay';

const DOMAIN: number = 0x0007;
const TAG: string = 'XHBR-SHARE-RELAY';

/**
 * Runs in the long-lived BLELive process. The share extension only publishes
 * a request; this service forwards it through the already-established GATT
 * link instead of opening a second, competing BLE connection.
 */
export class ShareRelayService {
  private static instance: ShareRelayService = new ShareRelayService();

  static get shared(): ShareRelayService {
    return ShareRelayService.instance;
  }

  private subscriber: commonEventManager.CommonEventSubscriber | null = null;
  private starting: boolean = false;

  private constructor() {
  }

  async start(): Promise<void> {
    if (this.subscriber !== null || this.starting) return;
    this.starting = true;
    try {
      const subscriber = await commonEventManager.createSubscriber({
        events: [SHARE_PUSH_REQUEST_EVENT]
      });
      this.subscriber = subscriber;
      commonEventManager.subscribe(
        subscriber,
        (error: BusinessError,
          data: commonEventManager.CommonEventData): void => {
          if (error) {
            hilog.warn(DOMAIN, TAG,
              'request subscribe callback error: %{public}s', error.message);
            return;
          }
          const request = parseSharePushRequest(data.data);
          if (request === null) {
            hilog.warn(DOMAIN, TAG, 'ignored malformed share request');
            return;
          }
          this.handle(request).catch((failure: Error): void => {
            hilog.warn(DOMAIN, TAG,
              'relay failed request=%{public}s error=%{public}s',
              request.requestId, failure.message);
          });
        }
      );
      hilog.info(DOMAIN, TAG, 'main-process share relay ready');
    } catch (error) {
      hilog.warn(DOMAIN, TAG,
        'share relay subscribe failed: %{public}s',
        (error as Error).message);
    } finally {
      this.starting = false;
    }
  }

  private async handle(request: SharePushRequest): Promise<void> {
    const push: BleContentPush = {
      eventId: request.eventId,
      kind: request.kind,
      value: request.value,
      title: request.title,
      createdAt: request.createdAt
    };
    const delivered: boolean =
      await BleLinkService.shared.writeContentPushWithAck(push);
    await publishShareResult({
      requestId: request.requestId,
      delivered,
      message: delivered
        ? 'iPhone 已确认收到'
        : 'iPhone 暂未确认，已进入重试队列'
    });
    hilog.info(DOMAIN, TAG,
      'relay result request=%{public}s delivered=%{public}s',
      request.requestId, delivered ? 'true' : 'false');
  }
}
