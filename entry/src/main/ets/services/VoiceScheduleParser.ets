import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

/**
 * 语音/文字 → 结构化日程字段 的公共解析服务（接入 DeepSeek）。
 *
 * 链路：一句话（语音识别或手工输入）→ DeepSeek Chat Completions → 结构化 JSON → 填表单槽。
 * 用 OpenAI 兼容接口，base_url = https://api.deepseek.com，model = deepseek-flash（V4 Flash）。
 * 强制 response_format=json_object，保证吐出来的是可直接 JSON.parse 的对象。
 *
 * 时间处理原则：让模型按「当前日期 + 时区」把相对时间算成绝对的 YYYY-MM-DD / HH:mm，
 * 同时保留 timeRaw（原始说法）便于人工核对。绝对时间的最终解释权在填槽后的用户确认。
 */

const DEEPSEEK_URL = 'https://api.deepseek.com/chat/completions';
const MODEL = 'deepseek-flash';

/** 解析出来、可直接填进表单的一条日程草稿。 */
export interface ScheduleDraft {
  title: string;
  /** YYYY-MM-DD */
  date: string;
  /** HH:mm */
  startTime: string;
  /** HH:mm */
  endTime: string;
  location: string;
  notes: string;
  calendarName: string;
  /** 原始时间说法，如“下周三下午三点”，供核对 */
  timeRaw: string;
  /** 提前多少分钟提醒；0 表示没提或不需要提醒 */
  reminderMinutes: number;
  /** 重复规则中文词：每天/每周/每两周/每月/每年；空表示不重复 */
  recurrence: string;
  /** create / query / update / delete */
  intent: string;
  /** 0~1，模型自评置信度 */
  confidence: number;
}

export interface ParseResult {
  ok: boolean;
  message: string;
  draft: ScheduleDraft | null;
}

interface ChatMessage {
  role: string;
  content: string;
}

interface ResponseFormat {
  type: string;
}

interface ChatRequestBody {
  model: string;
  messages: ChatMessage[];
  response_format: ResponseFormat;
  temperature: number;
  max_tokens: number;
  stream: boolean;
}

interface ChoiceMessage {
  content: string;
}

interface ChoiceItem {
  message: ChoiceMessage;
  finish_reason: string;
}

interface ChatResponseBody {
  choices: ChoiceItem[];
}

/** DeepSeek API Key 的本地持久化。 */
const PREF_NAME = 'ai_config';
const KEY_API_KEY = 'deepseekApiKey';

export class DeepSeekConfigStore {
  private static pref: preferences.Preferences | undefined;

  private static async getPref(context: common.Context): Promise<preferences.Preferences> {
    if (DeepSeekConfigStore.pref) {
      return DeepSeekConfigStore.pref;
    }
    DeepSeekConfigStore.pref = await preferences.getPreferences(context, PREF_NAME);
    return DeepSeekConfigStore.pref;
  }

  static async loadApiKey(context: common.Context): Promise<string> {
    const pref = await DeepSeekConfigStore.getPref(context);
    return await pref.get(KEY_API_KEY, '') as string;
  }

  static async saveApiKey(context: common.Context, key: string): Promise<void> {
    const pref = await DeepSeekConfigStore.getPref(context);
    await pref.put(KEY_API_KEY, key.trim());
    await pref.flush();
  }

  static async clearApiKey(context: common.Context): Promise<void> {
    const pref = await DeepSeekConfigStore.getPref(context);
    await pref.delete(KEY_API_KEY);
    await pref.flush();
  }
}

export class VoiceScheduleParser {
  private apiKey: string = '';

  constructor(apiKey: string) {
    this.apiKey = apiKey;
  }

  /** 更新 API Key（用户在页面上改了之后调用）。 */
  setApiKey(key: string): void {
    this.apiKey = key;
  }

  /**
   * 主入口：把一句话解析成日程草稿。
   * @param text 用户说的话（语音识别结果或手工输入）
   * @param now  当前日期，用于把“明天/下周三”等相对时间算成绝对日期，格式 YYYY-MM-DD
   */
  async parse(text: string, now: string): Promise<ParseResult> {
    if (!this.apiKey.trim()) {
      return { ok: false, message: '请先填写 DeepSeek API Key', draft: null };
    }
    if (!text.trim()) {
      return { ok: false, message: '没有可解析的文字，请先说话或输入', draft: null };
    }

    const systemContent = this.buildSystemPrompt(now);
    const body: ChatRequestBody = {
      model: MODEL,
      messages: [
        { role: 'system', content: systemContent },
        { role: 'user', content: text.trim() },
      ],
      response_format: { type: 'json_object' },
      temperature: 0.2,
      max_tokens: 800,
      stream: false,
    };

    const request = http.createHttp();
    try {
      const header: Record<string, string> = {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer ' + this.apiKey.trim(),
      };
      const response = await request.request(DEEPSEEK_URL, {
        method: http.RequestMethod.POST,
        header: header,
        extraData: JSON.stringify(body),
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 30000,
      });
      const bodyText: string = typeof response.result === 'string'
        ? response.result
        : JSON.stringify(response.result);
      if (response.responseCode !== 200) {
        return { ok: false, message: 'DeepSeek HTTP ' + response.responseCode + '：' + bodyText.substring(0, 120), draft: null };
      }
      const parsed = JSON.parse(bodyText) as ChatResponseBody;
      if (!parsed.choices || parsed.choices.length === 0) {
        return { ok: false, message: 'DeepSeek 返回为空', draft: null };
      }
      const content = parsed.choices[0].message.content.trim();
      // JSON mode 下若无法识别为 JSON，content 可能全是空格
      if (!content) {
        return { ok: false, message: '模型未返回有效 JSON，请换个说法重试', draft: null };
      }
      const draft = this.parseDraft(content);
      return { ok: true, message: '解析成功，请核对后发送', draft: draft };
    } catch (e) {
      const err = e as BusinessError;
      const msg: string = err && err.message ? err.message : String(e);
      return { ok: false, message: '请求失败：' + msg, draft: null };
    } finally {
      request.destroy();
    }
  }

  /**
   * 把模型输出的 JSON 字符串解析成 ScheduleDraft。
   * ArkTS 要求对象字面量有显式类型，这里逐字段取值、逐字段兜底，避免 any 字面量。
   */
  private parseDraft(content: string): ScheduleDraft {
    const obj = JSON.parse(content) as Record<string, Object>;
    const title = this.str(obj['title']);
    const date = this.str(obj['date']);
    const startTime = this.str(obj['startTime']);
    const endTime = this.str(obj['endTime']);
    const location = this.str(obj['location']);
    const notes = this.str(obj['notes']);
    const calendarName = this.str(obj['calendarName']);
    const timeRaw = this.str(obj['timeRaw']);
    const reminderMinutes = this.num(obj['reminderMinutes']);
    const recurrence = this.str(obj['recurrence']);
    const intent = this.str(obj['intent']);
    const confidence = this.num(obj['confidence']);

    // 标题兜底用原文的前 20 字；时间兜底为空，交给页面校验
    const finalTitle = title.length > 0 ? title : '（未命名日程）';
    return {
      title: finalTitle,
      date: date,
      startTime: startTime,
      endTime: endTime,
      location: location,
      notes: notes,
      calendarName: calendarName,
      timeRaw: timeRaw,
      reminderMinutes: reminderMinutes > 0 ? reminderMinutes : 0,
      recurrence: recurrence,
      intent: intent.length > 0 ? intent : 'create',
      confidence: confidence,
    };
  }

  private buildSystemPrompt(now: string): string {
    // prompt 里必须出现“json”字样，DeepSeek JSON Output 才稳定生效
    return '你是中文日程助手。把用户的一句话解析成日程字段，只输出一个 JSON 对象，不要输出任何多余文字或解释。' +
      '今天的真实日期是 ' + now + '，这是唯一基准，不得自行改动或顺延。' +
      '相对日期严格按此换算：“今天/今日/今早/今下午/今晚”= ' + now + '（就是今天，不是明天）；' +
      '“明天”= 次日；“后天”= 后日；“下周X/周X”= 下一个对应的星期X。年份用今天所在年，跨年才顺延。' +
      '24 小时制时间，格式 HH:mm。“今早/早上/上午”= 06:00-11:59，“下午”= 12:00-17:59，“晚上”= 18:00 之后。' +
      '没说结束时间的，按开始时间加 1 小时。没说的字段填空字符串。' +
      '输出 JSON 必须包含这些键："title"（日程标题，简短）、"date"（YYYY-MM-DD）、"startTime"（HH:mm）、' +
      '"endTime"（HH:mm）、"location"（地点，没有就空）、"notes"（备注，没有就空）、' +
      '"calendarName"（用户明确说了日历名才填，否则空）、"timeRaw"（原始时间说法，如“下周三下午三点”）、' +
      '"reminderMinutes"（提前提醒的分钟数，数字：说“提醒我一下”但没说多久=15；“提前半小时”=30；' +
      '“提前10分钟”=10；“提前一小时”=60；“提前一天”=1440；完全没提提醒=0）、' +
      '"recurrence"（重复规则，只能是这五个中文词之一或空：每天/每周/每两周/每月/每年；' +
      '“每周三开会”=每周，“每隔一周”=每两周，“工作日”不算重复留空；没说重复就空字符串）、' +
      '"intent"（新建=create，查询=query，修改=update，删除=delete，默认 create）、' +
      '"confidence"（0 到 1 的数字，你对解析把握的程度）。' +
      '例子：输入“明天下午三点和张三在星巴克开会，提前半小时提醒我”，若今天是 2026-12-15，则输出 ' +
      '{"title":"和张三开会","date":"2026-12-16","startTime":"15:00","endTime":"16:00",' +
      '"location":"星巴克","notes":"","calendarName":"","timeRaw":"明天下午三点",' +
      '"reminderMinutes":30,"recurrence":"","intent":"create","confidence":0.9}。' +
      '再例：输入“每周三晚上八点健身，提醒我一下”，若今天是 2026-12-15，则输出 ' +
      '{"title":"健身","date":"2026-12-16","startTime":"20:00","endTime":"21:00",' +
      '"location":"","notes":"","calendarName":"","timeRaw":"每周三晚上八点",' +
      '"reminderMinutes":15,"recurrence":"每周","intent":"create","confidence":0.9}。' +
      '再例：输入“今天下午和小张喝咖啡”，若今天是 2026-12-15，则输出 ' +
      '{"title":"和小张喝咖啡","date":"2026-12-15","startTime":"14:00","endTime":"15:00",' +
      '"location":"","notes":"","calendarName":"","timeRaw":"今天下午",' +
      '"reminderMinutes":0,"recurrence":"","intent":"create","confidence":0.9}。';
  }

  private str(v: Object | undefined): string {
    if (typeof v === 'string') {
      return v as string;
    }
    return '';
  }

  private num(v: Object | undefined): number {
    if (typeof v === 'number') {
      return v as number;
    }
    return 0;
  }
}
