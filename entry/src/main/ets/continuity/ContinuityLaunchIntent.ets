import { Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0007;
const TAG: string = 'XHBR-CONTINUITY-LAUNCH';

export const XHBR_CONTINUITY_ID_PARAM: string = 'xhbrContinuityId';
export const XHBR_AUTO_OPEN_PARAM: string = 'xhbrAutoOpen';

export interface ContinuityLaunchRequest {
  id: string;
  autoOpen: boolean;
}

export type ContinuityLaunchListener =
  (request: ContinuityLaunchRequest) => void;

/**
 * Carries a notification click across the UIAbility -> ArkUI page boundary.
 * The pending item is intentionally kept until a page consumes it, so a cold
 * start that publishes before Index exists is not lost.
 */
export class ContinuityLaunchIntent {
  private static instance: ContinuityLaunchIntent =
    new ContinuityLaunchIntent();

  static get shared(): ContinuityLaunchIntent {
    return ContinuityLaunchIntent.instance;
  }

  private pending: ContinuityLaunchRequest | null = null;
  private listeners: ContinuityLaunchListener[] = [];

  private constructor() {
  }

  addListener(listener: ContinuityLaunchListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  removeListener(listener: ContinuityLaunchListener): void {
    this.listeners = this.listeners.filter(
      (item: ContinuityLaunchListener) => item !== listener
    );
  }

  publishFromWant(want: Want): void {
    const parameters: Record<string, Object> | undefined = want.parameters;
    if (parameters === undefined) return;
    const rawId: Object | undefined = parameters[XHBR_CONTINUITY_ID_PARAM];
    if (typeof rawId !== 'string' || rawId.trim().length === 0) return;
    const rawAutoOpen: Object | undefined = parameters[XHBR_AUTO_OPEN_PARAM];
    const autoOpen: boolean = rawAutoOpen === true ||
      rawAutoOpen === 1 || `${rawAutoOpen ?? ''}` === '1';
    this.publish({
      id: rawId.trim(),
      autoOpen
    });
  }

  publish(request: ContinuityLaunchRequest): void {
    if (request.id.trim().length === 0) return;
    this.pending = {
      id: request.id.trim(),
      autoOpen: request.autoOpen
    };
    hilog.info(DOMAIN, TAG, 'continuity launch pending id=%{public}s auto=%{public}s',
      this.pending.id, `${this.pending.autoOpen}`);
    for (const listener of this.listeners) {
      listener(this.pending);
    }
  }

  takePending(): ContinuityLaunchRequest | null {
    const request: ContinuityLaunchRequest | null = this.pending;
    this.pending = null;
    return request;
  }
}
