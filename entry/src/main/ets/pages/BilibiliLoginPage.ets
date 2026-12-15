import { common } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { BilibiliProgressService } from '../BilibiliProgressService';
import {
  FEATURE_BG,
  FEATURE_BLUE,
  FEATURE_BLUE_SOFT,
  FEATURE_CARD,
  FEATURE_GREEN,
  FEATURE_INK,
  FEATURE_LINE,
  FEATURE_RED,
  FEATURE_SECONDARY,
  PageHeader,
  StatusChip
} from '../components/FeatureChrome';

const LOGIN_URL: string = 'https://passport.bilibili.com/login';
const COOKIE_URL: string = 'https://www.bilibili.com';

@Entry
@Component
struct BilibiliLoginPage {
  @State loggedIn: boolean = false;
  @State busy: boolean = false;
  @State message: string = '';
  @State pageProgress: number = 0;
  private controller: webview.WebviewController = new webview.WebviewController();

  aboutToAppear(): void {
    const context =
      this.getUIContext().getHostContext() as common.UIAbilityContext;
    BilibiliProgressService.shared.init(context);
    this.refreshLogin();
  }

  private async refreshLogin(): Promise<void> {
    this.loggedIn = await BilibiliProgressService.shared.hasLogin();
  }

  private async completeLogin(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    this.message = '';
    try {
      const cookies: string[] = [];
      for (const url of [COOKIE_URL, 'https://passport.bilibili.com']) {
        try {
          const value: string =
            await webview.WebCookieManager.fetchCookie(url);
          if (value.length > 0) cookies.push(value);
        } catch {
          // The other domain may still carry SESSDATA.
        }
      }
      const cookieHeader: string = cookies.join('; ');
      const saved: boolean =
        await BilibiliProgressService.shared.saveCookieFromWeb(cookieHeader);
      if (saved) {
        this.loggedIn = true;
        this.message = '已保存 B 站登录态。打开视频时会读取官方历史进度。';
      } else {
        this.loggedIn = await BilibiliProgressService.shared.hasLogin();
        this.message = BilibiliProgressService.shared.lastError;
      }
    } catch (error) {
      this.message = '读取网页 Cookie 失败：' + (error as Error).message;
    }
    this.busy = false;
  }

  private async clearLogin(): Promise<void> {
    await BilibiliProgressService.shared.clearLogin();
    this.loggedIn = false;
    this.message = '已清除 B 站登录态，之后将按从头播放处理。';
  }

  private messageColor(): string {
    if (this.message.startsWith('已保存') ||
      this.message.startsWith('已清除')) {
      return FEATURE_GREEN;
    }
    return FEATURE_RED;
  }

  build() {
    Column() {
      PageHeader({
        title: 'B 站进度恢复',
        subtitle: '用你自己的 B 站账号读取官方观看历史'
      })

      Column({ space: 10 }) {
        Row() {
          Column({ space: 3 }) {
            Text('账号登录态')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(FEATURE_INK)
              .width('100%')
            Text('只在本机保存 SESSDATA，不保存账号密码')
              .fontSize(11)
              .fontColor(FEATURE_SECONDARY)
              .width('100%')
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          StatusChip({
            text: this.loggedIn ? '已登录' : '未登录',
            tone: this.loggedIn ? 'green' : 'amber'
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)

        Row({ space: 8 }) {
          Button(this.busy ? '正在读取…' : '完成登录')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .fontColor(Color.White)
            .backgroundColor(FEATURE_BLUE)
            .borderRadius(21)
            .enabled(!this.busy)
            .onClick(() => {
              this.completeLogin();
            })
          Button('清除登录')
            .layoutWeight(1)
            .height(42)
            .fontSize(14)
            .fontColor(this.loggedIn ? FEATURE_RED : FEATURE_SECONDARY)
            .backgroundColor(FEATURE_BLUE_SOFT)
            .borderRadius(21)
            .enabled(this.loggedIn && !this.busy)
            .onClick(() => {
              this.clearLogin();
            })
        }
        .width('100%')

        Text('登录后点“完成登录”，把 B 站官方网页的登录态保存到本机。之后打开分享链接时，只查询你自己的 /x/web-interface/history/cursor，未登录或查不到则从头播放。')
          .fontSize(11)
          .fontColor(FEATURE_SECONDARY)
          .lineHeight(17)
          .width('100%')
      }
      .width('100%')
      .padding(16)
      .margin({ left: 16, right: 16 })
      .backgroundColor(FEATURE_CARD)
      .borderRadius(16)
      .border({ width: 1, color: FEATURE_LINE })

      Row() {
        Text(this.pageProgress > 0 ? `登录页面 · ${this.pageProgress}%` : '登录页面')
          .fontSize(11)
          .fontColor(FEATURE_SECONDARY)
          .layoutWeight(1)
        Button('刷新')
          .height(28)
          .fontSize(11)
          .fontColor(FEATURE_BLUE)
          .backgroundColor(FEATURE_BLUE_SOFT)
          .borderRadius(14)
          .onClick(() => {
            try {
              this.controller.refresh();
            } catch (error) {
              this.message = '刷新失败：' + (error as Error).message;
            }
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 10, bottom: 8 })

      Web({ src: LOGIN_URL, controller: this.controller })
        .layoutWeight(1)
        .width('100%')
        .margin({ left: 16, right: 16 })
        .borderRadius(16)
        .clip(true)
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .onProgressChange((event) => {
          this.pageProgress = event.newProgress;
        })

      if (this.message.length > 0) {
        Text(this.message)
          .fontSize(12)
          .fontColor(this.messageColor())
          .width('100%')
          .padding(12)
          .margin({ left: 16, right: 16, top: 8, bottom: 12 })
          .backgroundColor(FEATURE_CARD)
          .borderRadius(12)
      } else {
        Text('')
          .height(12)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(FEATURE_BG)
  }
}
