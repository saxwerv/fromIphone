/**
 * Tint.ets — 配色系统，照搬 Poki 的设计语言。
 *
 * 来源：poki/native/ios-app/Poki/App/Theme.swift
 * 蓝属于 Poki（品牌、链接、主按钮），琥珀是你的回合，绿是完成，红是出问题。
 * 表面、文字、分隔线跟随系统语义色，自动适配深浅色。
 */

export class Tint {
  // 品牌蓝：浅色用加深值保证小字号 4.5:1，深色用提亮值
  static readonly blue: ResourceColor = $r('app.color.tint_blue');
  static readonly blueSoft: ResourceColor = $r('app.color.tint_blue_soft');
  static readonly blueText: ResourceColor = $r('app.color.tint_blue_text');
  static readonly blueLine: ResourceColor = $r('app.color.tint_blue_line');

  // 琥珀：轮到你确认
  static readonly amber: ResourceColor = $r('app.color.tint_amber');
  static readonly amberSoft: ResourceColor = $r('app.color.tint_amber_soft');
  static readonly amberInk: ResourceColor = $r('app.color.tint_amber_ink');

  // 绿：完成
  static readonly green: ResourceColor = $r('app.color.tint_green');
  static readonly greenSoft: ResourceColor = $r('app.color.tint_green_soft');
  static readonly greenInk: ResourceColor = $r('app.color.tint_green_ink');

  // 红：出问题
  static readonly red: ResourceColor = $r('app.color.tint_red');
  static readonly redSoft: ResourceColor = $r('app.color.tint_red_soft');
  static readonly redInk: ResourceColor = $r('app.color.tint_red_ink');

  // 页面底色：冷调纸白
  static readonly page: ResourceColor = $r('app.color.tint_page');
  static readonly pageTop: ResourceColor = $r('app.color.tint_page_top');
  static readonly pageMid: ResourceColor = $r('app.color.tint_page_mid');
  static readonly pageBottom: ResourceColor = $r('app.color.tint_page_bottom');
  // 首页：Poki 的雾蓝光束，自下而上
  static readonly homeTop: ResourceColor = $r('app.color.tint_home_top');
  static readonly homeMid: ResourceColor = $r('app.color.tint_home_mid');
  static readonly homeSky: ResourceColor = $r('app.color.tint_home_sky');
  static readonly homeBlue: ResourceColor = $r('app.color.tint_home_blue');
  static readonly homeDeep: ResourceColor = $r('app.color.tint_home_deep');
  // 首页玻璃胶囊
  static readonly pill: ResourceColor = $r('app.color.tint_pill');
  static readonly pillBorder: ResourceColor = $r('app.color.tint_pill_border');
  static readonly composer: ResourceColor = $r('app.color.tint_composer');
  // 卡片白
  static readonly card: ResourceColor = $r('app.color.tint_card');
  // 次级填充（你的气泡、安静的底）
  static readonly fill: ResourceColor = $r('app.color.tint_fill');

  // 文字
  static readonly ink: ResourceColor = $r('app.color.tint_ink');             // 主文字
  static readonly secondary: ResourceColor = $r('app.color.tint_secondary'); // 次要说明
  static readonly faint: ResourceColor = $r('app.color.tint_faint');         // 更弱的提示，但仍满足小字号对比度

  // 分隔线
  static readonly line: ResourceColor = $r('app.color.tint_line');
  static readonly neutralDot: ResourceColor = $r('app.color.tint_neutral_dot');
  static readonly neutralDotSoft: ResourceColor = $r('app.color.tint_neutral_dot_soft');

  // 气泡阴影（浅色下才有）
  static readonly bubbleShadow: ResourceColor = $r('app.color.tint_bubble_shadow');
  static readonly blueShadow: ResourceColor = $r('app.color.tint_blue_shadow');
  static readonly shadow: ResourceColor = $r('app.color.tint_shadow');

  // 远程控制台「链路甲板」
  static readonly deck: ResourceColor = $r('app.color.tint_deck');
  static readonly deckElevated: ResourceColor = $r('app.color.tint_deck_elevated');
  static readonly deckLine: ResourceColor = $r('app.color.tint_deck_line');
  static readonly deckText: ResourceColor = $r('app.color.tint_deck_text');
  static readonly deckMuted: ResourceColor = $r('app.color.tint_deck_muted');
  static readonly deckNodeOuter: ResourceColor = $r('app.color.tint_deck_node_outer');
  static readonly deckNodeInner: ResourceColor = $r('app.color.tint_deck_node_inner');
  static readonly deckDivider: ResourceColor = $r('app.color.tint_deck_divider');
  static readonly deckScan: ResourceColor = $r('app.color.tint_deck_scan');
  static readonly signal: ResourceColor = $r('app.color.tint_signal');
  static readonly mint: ResourceColor = $r('app.color.tint_mint');
  static readonly mintSoft: ResourceColor = $r('app.color.tint_mint_soft');
  static readonly panelTint: ResourceColor = $r('app.color.tint_panel');

  // 沉浸材质与浮层
  static readonly glassStrong: ResourceColor = $r('app.color.tint_glass_strong');
  static readonly glassSoft: ResourceColor = $r('app.color.tint_glass_soft');
  static readonly glassBorder: ResourceColor = $r('app.color.tint_glass_border');
  static readonly glassMaterial: ResourceColor = $r('app.color.tint_glass_material');
  static readonly glassLight: ResourceColor = $r('app.color.tint_glass_light');
  static readonly glassGlow: ResourceColor = $r('app.color.tint_glass_glow');
  static readonly resultSuccessBorder: ResourceColor = $r('app.color.tint_result_success_border');
  static readonly resultErrorBorder: ResourceColor = $r('app.color.tint_result_error_border');
  static readonly resultPendingBorder: ResourceColor = $r('app.color.tint_result_pending_border');
  static readonly mediaBadge: ResourceColor = $r('app.color.tint_media_badge');
}
