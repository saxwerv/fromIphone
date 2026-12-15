import { AbilityConstant, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { commonEventManager } from '@kit.BasicServicesKit';
import { BleLinkService } from '../BleLinkService';
import { FeatureId, ModuleManager } from '../ModuleManager';
import { ContinuityLaunchIntent } from '../continuity/ContinuityLaunchIntent';
import { ClipboardDirectServer } from '../continuity/ContinuityDirectServer';
import { pushSharedWant } from '../continuity/SharePushService';

const DOMAIN = 0x0007;

export default class EntryAbility extends UIAbility {
  private screenSyncSubscriber: commonEventManager.CommonEventSubscriber | null = null;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onCreate');
    this.logShareWant(want);
    ContinuityLaunchIntent.shared.publishFromWant(want);
    ModuleManager.shared.initialize(this.context).catch((error: Error) => {
      hilog.warn(DOMAIN, 'testTag', 'module init failed: %{public}s', error.message);
    });
    this.startScreenSyncTrigger();
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onDestroy');
    if (this.screenSyncSubscriber !== null) {
      commonEventManager.unsubscribe(this.screenSyncSubscriber, (err) => {
        if (err) {
          hilog.warn(DOMAIN, 'testTag', 'screen unsubscribe failed: %{public}s', err.message);
        }
      });
      this.screenSyncSubscriber = null;
    }
    ModuleManager.shared.onBackground();
    BleLinkService.shared.stop().catch((error: Error) => {
      hilog.warn(DOMAIN, 'testTag', 'ble stop failed: %{public}s', error.message);
    });
  }

  /**
   * 亮屏/解锁时主动向 iPhone 发一次同步触发。
   *
   * 这是“用户拿起华为手机准备粘贴”这个动作的零点击入口：
   * 屏幕亮起 → BLE 0x01（高位 nonce）→ iPhone 通知自动化读剪贴板。
   */
  private async startScreenSyncTrigger(): Promise<void> {
    try {
      const subscriber = await commonEventManager.createSubscriber({
        events: ['usual.event.SCREEN_ON', 'usual.event.USER_UNLOCKED']
      });
      this.screenSyncSubscriber = subscriber;
      commonEventManager.subscribe(subscriber, (err, data) => {
        if (err) {
          hilog.warn(DOMAIN, 'testTag', 'screen event callback error: %{public}s', err.message);
          return;
        }
        hilog.info(DOMAIN, 'testTag', 'screen/unlock event=%{public}s', data.event);
        if (ModuleManager.shared.active === FeatureId.CLIPBOARD) {
          ClipboardDirectServer.shared.requestSync().catch((error: Error) => {
            hilog.warn(DOMAIN, 'testTag', 'screen sync request failed: %{public}s', error.message);
          });
        }
      });
      hilog.info(DOMAIN, 'testTag', 'screen sync trigger subscribed');
    } catch (error) {
      hilog.warn(DOMAIN, 'testTag', 'screen sync subscribe failed: %{public}s', (error as Error).message);
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Main window is created, set main page for this ability
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'testTag', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'testTag', 'Succeeded in loading the content.');
    });

    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'testTag', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
  }

  onWindowStageDestroy(): void {
    // Main window is destroyed, release UI related resources
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onNewWant');
    this.logShareWant(want);
    ContinuityLaunchIntent.shared.publishFromWant(want);
  }

  private logShareWant(want: Want): void {
    const action: string = want.action ?? '';
    if (action !== 'ohos.want.action.sendData' &&
      action !== 'ohos.want.action.sendMultipleData') {
      return;
    }
    const parameters: Record<string, Object> = want.parameters ?? {};
    hilog.info(DOMAIN, 'XHBR-SHARE',
      'action=%{public}s uri=%{public}s type=%{public}s params=%{public}s',
      want.action, want.uri ?? '', want.type ?? '',
      JSON.stringify(parameters));
    pushSharedWant(want, this.context).catch((error: Error) => {
      hilog.warn(DOMAIN, 'XHBR-SHARE',
        'share push failed: %{public}s', error.message);
    });
  }

  onForeground(): void {
    // Ability has brought to foreground
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onForeground');
    ModuleManager.shared.onForeground(this.context).catch((error: Error) => {
      hilog.warn(DOMAIN, 'testTag', 'module foreground failed: %{public}s', error.message);
    });
  }

  onBackground(): void {
    // Ability has back to background
    hilog.info(DOMAIN, 'testTag', '%{public}s', 'Ability onBackground');
    ModuleManager.shared.onBackground();
  }
}
