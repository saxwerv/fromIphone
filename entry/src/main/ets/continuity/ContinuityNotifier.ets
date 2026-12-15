import {
  bundleManager,
  common,
  wantAgent,
  Want,
  WantAgent
} from '@kit.AbilityKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ContinuityRecordV1 } from '../ContinuityRecord';
import {
  HUAWEI_BILIBILI_ABILITY,
  HUAWEI_BILIBILI_BUNDLE,
  RouteKind,
  RouteLegacyRecord,
  routeContent
} from '../ContentRouter';

const DOMAIN: number = 0x0007;
const TAG: string = 'XHBR-CONTINUITY-NOTIFY';

export function continuityNotificationId(value: string): number {
  let hash: number = 0x811c9dc5;
  for (let index: number = 0; index < value.length; index += 1) {
    hash ^= value.charCodeAt(index);
    hash = Math.imul(hash, 0x01000193);
  }
  const positive: number = hash & 0x7fffffff;
  return positive === 0 ? 1 : positive;
}

function resumeLabel(positionMs: number): string {
  const totalSeconds: number = Math.max(0, Math.floor(positionMs / 1000));
  const hours: number = Math.floor(totalSeconds / 3600);
  const minutes: number = Math.floor((totalSeconds % 3600) / 60);
  const seconds: number = totalSeconds % 60;
  const mm: string = minutes < 10 ? `0${minutes}` : `${minutes}`;
  const ss: string = seconds < 10 ? `0${seconds}` : `${seconds}`;
  return hours > 0 ? `${hours}:${mm}:${ss}` : `${minutes}:${ss}`;
}

export class ContinuityNotifier {
  private static instance: ContinuityNotifier = new ContinuityNotifier();

  static get shared(): ContinuityNotifier {
    return ContinuityNotifier.instance;
  }

  private permissionRequested: boolean = false;
  private slotReady: boolean = false;

  private constructor() {
  }

  async isEnabled(): Promise<boolean> {
    try {
      return await notificationManager.isNotificationEnabled();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'notification state unavailable: %{public}s',
        (error as Error).message);
      return false;
    }
  }

  async requestPermission(
    context: common.UIAbilityContext,
    force: boolean = false
  ): Promise<void> {
    if (!force && this.permissionRequested) return;
    if (await this.isEnabled()) return;
    this.permissionRequested = true;
    try {
      await notificationManager.requestEnableNotification(context);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'notification permission unavailable: %{public}s',
        (error as Error).message);
    }
  }

  async publish(
    context: common.UIAbilityContext,
    record: ContinuityRecordV1
  ): Promise<boolean> {
    const notificationId: number = continuityNotificationId(record.id);
    try {
      await this.ensureHighSlot();
      const direct: Want | null = this.directWant(record);
      // WantAgent.START_ABILITY rejects implicit Wants on this platform.
      // Only use a direct Want when it resolves to an explicit ability;
      // otherwise use the app's EntryAbility as a safe forwarder.
      const directIsExplicit: boolean = direct !== null &&
        direct.bundleName !== undefined &&
        direct.bundleName.length > 0 &&
        direct.abilityName !== undefined &&
        direct.abilityName.length > 0;
      const forwardWant: Want = {
        bundleName: context.abilityInfo.bundleName,
        abilityName: context.abilityInfo.name,
        parameters: {
          'xhbrContinuityId': record.id,
          'xhbrAutoOpen': 1
        }
      };
      const wants: Want[] = directIsExplicit
        ? [direct as Want]
        : [forwardWant];
      const info: wantAgent.WantAgentInfo = {
        wants,
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: notificationId,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent: WantAgent = await wantAgent.getWantAgent(info);
      const title: string = record.title.trim().length > 0
        ? record.title.trim()
        : (record.appId === 'bilibili' ? 'B 站内容' : '网页内容');
      const resume: string = record.positionMs !== null &&
        record.positionMs > 3000
        ? ` · 从 ${resumeLabel(record.positionMs)} 继续`
        : '';
      const request: notificationManager.NotificationRequest = {
        id: notificationId,
        content: {
          notificationContentType:
            notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: '星河桥 · 新接续',
            text: `${title}${resume}`,
            additionalText: '来自 iPhone，点击继续'
          }
        },
        notificationSlotType:
          notificationManager.SlotType.SOCIAL_COMMUNICATION,
        wantAgent: agent
      };
      await notificationManager.publish(request);
      hilog.info(DOMAIN, TAG,
        'published id=%{public}s notification=%{public}d explicit=%{public}s bundle=%{public}s ability=%{public}s',
        record.id, notificationId, directIsExplicit ? 'true' : 'false',
        wants[0].bundleName ?? '', wants[0].abilityName ?? '');
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'publish failed id=%{public}s error=%{public}s',
        record.id, (error as Error).message);
      return false;
    }
  }

  async publishClipboard(
    context: common.UIAbilityContext,
    eventId: string,
    preview: string
  ): Promise<boolean> {
    const notificationId: number = continuityNotificationId(`clipboard:${eventId}`);
    try {
      await this.ensureHighSlot();
      const text: string = preview.trim().length > 0
        ? preview.trim()
        : 'iPhone 剪贴板已同步到华为';
      const forwardWant: Want = {
        bundleName: context.abilityInfo.bundleName,
        abilityName: context.abilityInfo.name
      };
      const agent: WantAgent = await wantAgent.getWantAgent({
        wants: [forwardWant],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: notificationId,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      const request: notificationManager.NotificationRequest = {
        id: notificationId,
        content: {
          notificationContentType:
            notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: '星河桥 · 剪贴板已收到',
            text,
            additionalText: '已写入系统剪贴板，可直接粘贴'
          }
        },
        notificationSlotType:
          notificationManager.SlotType.SOCIAL_COMMUNICATION,
        wantAgent: agent
      };
      await notificationManager.publish(request);
      hilog.info(DOMAIN, TAG,
        'published clipboard event=%{public}s notification=%{public}d',
        eventId, notificationId);
      return true;
    } catch (error) {
      hilog.warn(DOMAIN, TAG,
        'clipboard notification failed event=%{public}s error=%{public}s',
        eventId, (error as Error).message);
      return false;
    }
  }

  private directWant(record: ContinuityRecordV1): Want | null {
    const decision = routeContent(
      record.sharedItem,
      record as RouteLegacyRecord
    );
    if (decision.route === RouteKind.SAVE_FILE) return null;
    let uri: string = decision.uri.trim();
    if (uri.length === 0 && record.sharedItem !== null) {
      const raw: string = record.sharedItem.value.trim();
      if (/^[a-z][a-z0-9+.-]*:\/\//i.test(raw)) {
        uri = raw;
      }
    }
    if (uri.length === 0) return null;
    if (decision.bundleName !== undefined &&
      decision.bundleName.length > 0) {
      if (decision.abilityName !== undefined &&
        decision.abilityName.length > 0 && this.canOpenLink(uri)) {
        return {
          action: 'ohos.want.action.viewData',
          uri,
          bundleName: decision.bundleName,
          abilityName: decision.abilityName
        };
      }
      // A known target with an unverified App Linking path must not be forced
      // into a browser. Return null so the notification opens BLELive and the
      // shared ContentActionService can try App Linking → native scheme →
      // browser with the same route decision.
      return null;
    }
    if (uri.startsWith('bilibili://')) {
      return {
        action: 'ohos.want.action.viewData',
        uri,
        bundleName: HUAWEI_BILIBILI_BUNDLE,
        abilityName: HUAWEI_BILIBILI_ABILITY
      };
    }
    if (uri.startsWith('http://') || uri.startsWith('https://')) {
      return this.browserWant(uri);
    }
    if (uri.indexOf('://') >= 0) {
      return this.canOpenLink(uri)
        ? { action: 'ohos.want.action.viewData', uri }
        : this.browserWant(decision.fallbackUrl);
    }
    return null;
  }

  private browserWant(url: string): Want | null {
    const value: string = url.trim();
    if (!value.startsWith('http://') && !value.startsWith('https://')) {
      return null;
    }
    return {
      action: 'ohos.want.action.viewData',
      uri: value,
      entities: ['entity.system.browsable']
    };
  }

  private canOpenLink(uri: string): boolean {
    try {
      return bundleManager.canOpenLink(uri);
    } catch {
      return false;
    }
  }

  /**
   * SOCIAL_COMMUNICATION defaults to LEVEL_HIGH (status bar + banner + sound),
   * but a slot auto-created by an older build can keep a lower level. Recreate
   * the slot once so the continuity notification is a heads-up reminder.
   */
  private async ensureHighSlot(): Promise<void> {
    if (this.slotReady) return;
    let existingLevel: number = -1;
    try {
      const existing = await notificationManager.getSlot(
        notificationManager.SlotType.SOCIAL_COMMUNICATION
      );
      existingLevel = existing.level !== undefined ? existing.level : -1;
    } catch {
      // The slot does not exist yet; create it below.
    }
    if (existingLevel >= notificationManager.SlotLevel.LEVEL_HIGH) {
      this.slotReady = true;
      hilog.info(DOMAIN, TAG,
        'continuity slot already high level=%{public}d', existingLevel);
      return;
    }
    // Only rebuild a missing or low-priority slot. Rebuilding an already
    // healthy slot would reset the user's notification preferences.
    try {
      await notificationManager.removeSlot(
        notificationManager.SlotType.SOCIAL_COMMUNICATION
      );
    } catch {
      // No existing slot is fine.
    }
    try {
      await notificationManager.addSlot(
        notificationManager.SlotType.SOCIAL_COMMUNICATION
      );
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'add slot failed: %{public}s',
        (error as Error).message);
    }
    this.slotReady = true;
    try {
      const slot = await notificationManager.getSlot(
        notificationManager.SlotType.SOCIAL_COMMUNICATION
      );
      hilog.info(DOMAIN, TAG, 'continuity slot level=%{public}d', slot.level);
    } catch {
      // Level logging is diagnostic only.
    }
  }
}
