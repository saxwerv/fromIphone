import {
  AbilityConstant,
  ShareExtensionAbility,
  UIExtensionContentSession,
  Want
} from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { pushSharedWant } from '../continuity/SharePushService';

const DOMAIN: number = 0x0007;
const TAG: string = 'XHBR-SHARE-EXT';
const STATUS_KEY: string = 'xhbrShareStatus';
const DETAIL_KEY: string = 'xhbrShareDetail';

export default class ShareAbility extends ShareExtensionAbility {
  onCreate(launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, 'ShareAbility onCreate');
  }

  onSessionCreate(
    want: Want,
    session: UIExtensionContentSession
  ): void {
    hilog.info(DOMAIN, TAG, 'ShareAbility session created');
    AppStorage.setOrCreate(STATUS_KEY, '正在发送到 iPhone…');
    AppStorage.setOrCreate(DETAIL_KEY, '正在通过 BLELive 后台连接发送');
    session.loadContent('pages/SharePage');
    this.handleShare(want, session).catch((error: Error) => {
      hilog.warn(DOMAIN, TAG,
        'share failed: %{public}s', error.message);
    });
  }

  private async handleShare(
    want: Want,
    session: UIExtensionContentSession
  ): Promise<void> {
    try {
      const result = await pushSharedWant(want, this.context);
      if (result.entry === null) {
        AppStorage.setOrCreate(STATUS_KEY, '未识别分享内容');
        AppStorage.setOrCreate(DETAIL_KEY, '请尝试分享链接、文本或文件');
      } else if (result.sent) {
        AppStorage.setOrCreate(STATUS_KEY, '已发送到 iPhone');
        AppStorage.setOrCreate(
          DETAIL_KEY,
          result.connected
            ? '内容已通过蓝牙发送'
            : '内容已加入队列，连接后会自动发送'
        );
      } else if (result.connected) {
        AppStorage.setOrCreate(STATUS_KEY, '已交给 BLELive');
        AppStorage.setOrCreate(DETAIL_KEY, '内容正在后台发送');
      } else {
        AppStorage.setOrCreate(STATUS_KEY, '已加入发送队列');
        AppStorage.setOrCreate(
          DETAIL_KEY,
          'iPhone 暂未连接，打开 BLELive 后会自动发送'
        );
      }
      hilog.info(DOMAIN, TAG,
        'share finished recognized=%{public}s connected=%{public}s sent=%{public}s',
        result.entry !== null ? 'true' : 'false',
        result.connected ? 'true' : 'false',
        result.sent ? 'true' : 'false');
      await new Promise<void>((resolve: () => void) => {
        setTimeout(resolve, 250);
      });
    } finally {
      await session.terminateSelf();
    }
  }
}
