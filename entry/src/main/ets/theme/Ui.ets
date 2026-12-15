/**
 * Ui.ets — 版面 token。
 *
 * 与 docs/research/2026-12-04-ioscontrol-ux-references.md 的 token 表一致：
 * 页面左右 20，卡片 16，按钮/输入 20–24，行高 48，正文 15，说明 13。
 * 颜色仍走 Tint（自动适配深浅色），这里只放尺度。
 */
export class Ui {
  static readonly pagePadding: number = 20;
  static readonly cardPadding: number = 16;
  static readonly sectionGap: number = 20;

  static readonly cardRadius: number = 16;
  static readonly fieldRadius: number = 12;
  static readonly buttonRadius: number = 24;
  static readonly chipRadius: number = 18;
  static readonly sheetRadius: number = 32;

  static readonly rowHeight: number = 48;
  static readonly controlHeight: number = 44;
  static readonly iconHit: number = 44;

  static readonly displaySize: number = 28;
  static readonly titleSize: number = 22;
  static readonly bodySize: number = 15;
  static readonly captionSize: number = 13;
  static readonly smallSize: number = 12;
}
