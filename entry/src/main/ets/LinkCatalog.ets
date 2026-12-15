export enum LinkAppKind {
  BILIBILI = 'bilibili',
  DOUYIN = 'douyin',
  XIAOHONGSHU = 'xiaohongshu',
  TAOBAO = 'taobao',
  TMALL = 'tmall',
  JD = 'jd',
  PINDUODUO = 'pinduoduo',
  MEITUAN = 'meituan',
  DIANPING = 'dianping',
  CTRIP = 'ctrip',
  FLIGGY = 'fliggy',
  AMAP = 'amap',
  NETEASE_MUSIC = 'neteaseMusic',
  QQ_MUSIC = 'qqMusic',
  QQ = 'qq',
  WECHAT = 'wechat',
  YOUKU = 'youku',
  HONGGUO = 'hongguo',
  ALIPAY = 'alipay',
  QUARK = 'quark',
  WPS = 'wps',
  UNKNOWN = 'unknown'
}

export interface LinkHostRule {
  domain: string;
  pathPrefixes: string[];
}

export interface LinkAppRule {
  kind: LinkAppKind;
  bundleName: string | null;
  abilityName: string | null;
  scheme: string | null;
  label: string;
  hosts: LinkHostRule[];
}

function hostRule(domain: string, pathPrefixes: string[] = []): LinkHostRule {
  return {
    domain,
    pathPrefixes
  };
}

/**
 * Manifest-backed HarmonyOS app catalog.
 *
 * `bundleName`, `abilityName` and public navigation `scheme` come from the
 * 2026-12-14 Mate 80 manifest audit. Unconfirmed fields stay null; Tmall has
 * no independent HarmonyOS bundle evidence and therefore only keeps its host
 * rule so App Linking/browser fallback can still resolve it.
 *
 * A scheme here means "this app accepts the public scheme", not "every URL
 * can be converted to a content-preserving deep link". The router keeps the
 * original HTTPS URL as the primary URI and uses the scheme only after App
 * Linking fails. This avoids inventing detail paths while still preferring an
 * installed native app over the browser.
 */
export const LINK_APP_RULES: LinkAppRule[] = [
  {
    kind: LinkAppKind.BILIBILI,
    bundleName: 'yylx.danmaku.bili',
    abilityName: 'EntryAbility',
    scheme: 'bilibili://',
    label: '打开 B 站',
    hosts: [
      hostRule('bilibili.com'),
      hostRule('b23.tv'),
      hostRule('bili2233.cn'),
      hostRule('bili22.cn'),
      hostRule('bili33.cn'),
      hostRule('bili23.cn')
    ]
  },
  {
    kind: LinkAppKind.DOUYIN,
    bundleName: 'com.ss.hm.ugc.aweme',
    abilityName: 'MainAbility',
    scheme: 'snssdk1128://',
    label: '打开抖音',
    hosts: [
      hostRule('douyin.com')
    ]
  },
  {
    kind: LinkAppKind.XIAOHONGSHU,
    bundleName: 'com.xingin.xhs_hos',
    abilityName: 'EntryAbility',
    scheme: 'xhsdiscover://',
    label: '打开小红书',
    hosts: [
      hostRule('xiaohongshu.com'),
      hostRule('xhslink.com')
    ]
  },
  {
    kind: LinkAppKind.TAOBAO,
    bundleName: 'com.taobao.taobao4hmos',
    abilityName: 'Taobao_mainAbility',
    scheme: 'taobao://',
    label: '打开淘宝',
    hosts: [
      hostRule('taobao.com'),
      hostRule('tb.cn')
    ]
  },
  {
    kind: LinkAppKind.TMALL,
    bundleName: null,
    abilityName: null,
    scheme: null,
    label: '打开天猫',
    hosts: [
      hostRule('tmall.com')
    ]
  },
  {
    kind: LinkAppKind.JD,
    bundleName: 'com.jd.hm.mall',
    abilityName: 'EntryAbility',
    scheme: 'openApp.jdMobile://',
    label: '打开京东',
    hosts: [
      hostRule('jd.com'),
      hostRule('jd.cn'),
      hostRule('3.cn')
    ]
  },
  {
    kind: LinkAppKind.PINDUODUO,
    bundleName: 'com.xunmeng.pinduoduo.hos',
    abilityName: 'EntryAbility',
    scheme: 'pinduoduo://',
    label: '打开拼多多',
    hosts: [
      hostRule('pinduoduo.com'),
      hostRule('yangkeduo.com'),
      hostRule('4pn.cn')
    ]
  },
  {
    kind: LinkAppKind.MEITUAN,
    bundleName: 'com.sankuai.hmeituan',
    abilityName: 'EntryAbility',
    scheme: 'imeituan://',
    label: '打开美团',
    hosts: [
      hostRule('meituan.com')
    ]
  },
  {
    kind: LinkAppKind.DIANPING,
    bundleName: 'com.sankuai.dianping',
    abilityName: 'EntryAbility',
    scheme: 'dianping://',
    label: '打开大众点评',
    hosts: [
      hostRule('dianping.com')
    ]
  },
  {
    kind: LinkAppKind.CTRIP,
    bundleName: 'com.ctrip.harmonynext',
    abilityName: 'CTEntryAbility',
    scheme: 'ctrip://',
    label: '打开携程',
    hosts: [
      hostRule('ctrip.com'),
      hostRule('trip.com')
    ]
  },
  {
    kind: LinkAppKind.FLIGGY,
    bundleName: 'com.fliggy.hmos',
    abilityName: 'EntryAbility',
    scheme: 'taobaotravel://',
    label: '打开飞猪',
    hosts: [
      hostRule('fliggy.com'),
      hostRule('bcvbw.com'),
      hostRule('alitrip.com')
    ]
  },
  {
    kind: LinkAppKind.AMAP,
    bundleName: 'com.amap.hmapp',
    abilityName: 'EntryAbility',
    scheme: 'amapuri://',
    label: '打开高德地图',
    hosts: [
      hostRule('amap.com')
    ]
  },
  {
    kind: LinkAppKind.NETEASE_MUSIC,
    bundleName: 'com.netease.cloudmusic.hm',
    abilityName: 'EntryAbility',
    scheme: 'orpheus://',
    label: '打开网易云音乐',
    hosts: [
      hostRule('music.163.com')
    ]
  },
  {
    kind: LinkAppKind.QQ_MUSIC,
    bundleName: 'com.tencent.hm.qqmusic',
    abilityName: 'EntryAbility',
    scheme: 'qqmusic://',
    label: '打开 QQ 音乐',
    hosts: [
      hostRule('y.qq.com'),
      hostRule('music.qq.com')
    ]
  },
  {
    kind: LinkAppKind.QQ,
    bundleName: 'com.tencent.mqq',
    abilityName: 'EntryAbility',
    scheme: 'mqqapi://',
    label: '打开 QQ',
    hosts: [
      hostRule('qm.qq.com'),
      hostRule('im.qq.com'),
      hostRule('qun.qq.com')
    ]
  },
  {
    kind: LinkAppKind.WECHAT,
    bundleName: 'com.tencent.wechat',
    abilityName: 'EntryAbility',
    scheme: 'weixin://',
    label: '打开微信',
    hosts: [
      hostRule('mp.weixin.qq.com'),
      hostRule('weixin.qq.com')
    ]
  },
  {
    kind: LinkAppKind.YOUKU,
    bundleName: 'com.youku.next',
    abilityName: 'EntryAbility',
    scheme: 'youku://universal/arouse',
    label: '打开优酷',
    hosts: [
      hostRule('youku.com')
    ]
  },
  {
    kind: LinkAppKind.HONGGUO,
    bundleName: 'com.phoenix.read.next',
    abilityName: 'MainAbility',
    scheme: 'dragon8662://',
    label: '打开红果短剧',
    hosts: [
      hostRule('applink.changdunovel.com'),
      hostRule('novelquickapp.com')
    ]
  },
  {
    kind: LinkAppKind.ALIPAY,
    bundleName: 'com.alipay.mobile.client',
    abilityName: 'EntryAbility',
    scheme: 'alipays://',
    label: '打开支付宝',
    hosts: [
      hostRule('alipay.com'),
      hostRule('alipay.cn'),
      hostRule('macaupass.com')
    ]
  },
  {
    kind: LinkAppKind.QUARK,
    bundleName: 'com.quark.ohosbrowser',
    abilityName: 'EntryAbility',
    scheme: 'qklink://',
    label: '打开夸克',
    hosts: [
      hostRule('quark.cn'),
      hostRule('sm.cn')
    ]
  },
  {
    kind: LinkAppKind.WPS,
    bundleName: 'cn.wps.mobileoffice.hap',
    abilityName: 'EntryAbility',
    scheme: 'wpsoffice://wps.cn/root',
    label: '打开 WPS',
    hosts: [
      hostRule('wps.cn'),
      hostRule('kdocs.cn')
    ]
  }
];

export function findLinkAppRule(host: string, path: string): LinkAppRule | null {
  const normalizedHost: string = host.toLowerCase();
  for (const rule of LINK_APP_RULES) {
    for (const hostRuleItem of rule.hosts) {
      const domain: string = hostRuleItem.domain.toLowerCase();
      if (normalizedHost !== domain &&
        !normalizedHost.endsWith(`.${domain}`)) {
        continue;
      }
      if (hostRuleItem.pathPrefixes.length === 0) {
        return rule;
      }
      for (const prefix of hostRuleItem.pathPrefixes) {
        if (path.startsWith(prefix)) return rule;
      }
    }
  }
  return null;
}
