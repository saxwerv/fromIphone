import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { NearFieldEvent } from './CalendarBridgeClient';

/**
 * 「看看我某天什么时间段有空」分析服务。
 *
 * 两步调用 DeepSeek（OpenAI 兼容 / deepseek-flash，强制 JSON 输出）：
 *  1) resolveDate：把用户一句话里的相对时间（明天/下周三/X月X日）解析成绝对日期；
 *  2) analyze：把 iPhone + 华为两端该日日程喂给模型，找出 09:00-21:00 的空闲时段。
 *
 * 分析只基于传入的日程，不编造；空闲时段以 15 分钟为最小粒度列出。
 */

const DEEPSEEK_URL = 'https://api.deepseek.com/chat/completions';
const MODEL = 'deepseek-flash';

/** 第一步：问题 → 目标日期。 */
export interface DateResolution {
  ok: boolean;
  message: string;
  /** YYYY-MM-DD */
  date: string;
  dateRaw: string;
  topic: string;
}

/** 一段空闲时段。 */
export interface FreeSlot {
  /** HH:mm */
  start: string;
  /** HH:mm */
  end: string;
  minutes: number;
  note: string;
}

/** 当日日程清单中的一条。 */
export interface AgendaItem {
  /** HH:mm */
  start: string;
  /** HH:mm */
  end: string;
  title: string;
  /** 来源：iPhone / 华为 */
  source: string;
}

/** 最终分析结果。 */
export interface FreeTimeResult {
  ok: boolean;
  message: string;
  date: string;
  dateRaw: string;
  topic: string;
  summary: string;
  slots: FreeSlot[];
  busyCount: number;
  iphoneCount: number;
  huaweiCount: number;
  /** 当日全部日程（按开始时间排序，含来源标记）。 */
  agenda: AgendaItem[];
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

/** DeepSeek 单次调用的返回封装。 */
interface CallResult {
  ok: boolean;
  message: string;
  text: string;
}

export class FreeTimeAnalyzer {
  private apiKey: string;

  constructor(apiKey: string) {
    this.apiKey = apiKey;
  }

  setApiKey(key: string): void {
    this.apiKey = key;
  }

  /** 第一步：解析用户想查哪一天。 */
  async resolveDate(question: string, now: string): Promise<DateResolution> {
    const fail: DateResolution = { ok: false, message: '', date: '', dateRaw: '', topic: '' };
    if (!this.apiKey.trim()) {
      fail.message = '请先填写 DeepSeek API Key';
      return fail;
    }
    if (!question.trim()) {
      fail.message = '请先输入你想问的问题';
      return fail;
    }
    const system = '你是中文日期解析器。只输出一个 JSON 对象，不要任何多余文字或解释。' +
      '今天的真实日期是 ' + now + '，这是唯一基准，不得自行改动。' +
      '把用户问题里的时间说法解析成目标日期：“今天/今日”=' + now + '，“明天/明日”=次日，' +
      '“后天”=后日，“大后天”=再后一日，“下周X/周X”=下一个对应星期X，“X月X日/X号”=今年该日（已过则明年）。' +
      '若用户没有说任何日期，默认取明天。年份用今天所在年，跨年才顺延。' +
      '输出 JSON 必须包含："date"（YYYY-MM-DD）、"dateRaw"（用户原始时间说法，如“明天”）、' +
      '"topic"（去掉时间词后用户想问的核心问题，如“我什么时间段有空”）、"ok"（true）。' +
      '例：今天是 2026-12-17，输入“小艺小艺 看看我明天什么时间段有时间”，' +
      '输出 {"date":"2026-12-18","dateRaw":"明天","topic":"看看我什么时间段有空","ok":true}。';
    const content = await this.call(system, question.trim(), 300);
    if (!content.ok) {
      fail.message = content.message;
      return fail;
    }
    let obj: Record<string, Object>;
    try {
      obj = JSON.parse(content.text) as Record<string, Object>;
    } catch (e) {
      fail.message = '模型未返回有效 JSON，请换个说法重试';
      return fail;
    }
    const date = this.str(obj['date']);
    if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) {
      fail.message = '没能识别出日期，请明确说“今天/明天/X月X日”';
      return fail;
    }
    return {
      ok: true,
      message: '',
      date: date,
      dateRaw: this.str(obj['dateRaw']),
      topic: this.str(obj['topic'])
    };
  }

  /** 第二步：结合两端日程分析空闲时段。 */
  async analyze(question: string, date: string, dateRaw: string, topic: string,
    iphone: NearFieldEvent[], huawei: NearFieldEvent[]): Promise<FreeTimeResult> {
    const fail: FreeTimeResult = {
      ok: false, message: '', date: date, dateRaw: dateRaw, topic: topic,
      summary: '', slots: [], busyCount: 0, iphoneCount: iphone.length,
      huaweiCount: huawei.length, agenda: []
    };
    // 当日日程清单先组装好：即使后续模型调用失败，也能把「拉到了哪些日程」显示出来。
    fail.agenda = this.buildAgenda(iphone, huawei, date);
    if (!this.apiKey.trim()) {
      fail.message = '请先填写 DeepSeek API Key';
      return fail;
    }
    const iphoneLines = this.serialize(iphone, date);
    const huaweiLines = this.serialize(huawei, date);
    const busyCount = iphone.length + huawei.length;
    fail.busyCount = busyCount;

    const system = '你是日程分析助手。只输出一个 JSON 对象，不要任何多余文字或解释。' +
      '目标日期是 ' + date + '（' + dateRaw + '）。下面是这一天 iPhone 日历和华为日历上的全部日程（24 小时制 HH:mm）：\n' +
      '【iPhone 日程】\n' + (iphoneLines.length > 0 ? iphoneLines : '（无）') + '\n' +
      '【华为日程】\n' + (huaweiLines.length > 0 ? huaweiLines : '（无）') + '\n' +
      '请找出这一天 09:00 到 21:00 之间没有被任何日程占用的空闲时间段。规则：' +
      '①范围严格限制在 09:00-21:00，含边界；②任何日程占用的时间都要剔除，重叠的合并；' +
      '③只列出时长 >= 15 分钟的空闲段，按开始时间升序；④不要编造上面没提供的日程；' +
      '⑤全天日程视为 09:00-21:00 全部占用；⑥note 用一句短语建议这段空档适合做什么（如“适合专注工作/午休/开会”）。' +
      '输出 JSON 必须包含："summary"（一句话概括当天安排，不超过 40 字）、' +
      '"slots"（数组，每项 {"start":"HH:mm","end":"HH:mm","minutes":数字,"note":"短语"}）、' +
      '"busyCount"（当天日程总条数，数字）。' +
      '若 09:00-21:00 全被占满，slots 输出空数组 []。' +
      '例：{"summary":"上午和下午各有一段空档","slots":[{"start":"10:00","end":"12:00","minutes":120,"note":"适合专注工作"}],"busyCount":2}。';
    const content = await this.call(system, question.trim(), 1200);
    if (!content.ok) {
      fail.message = content.message;
      return fail;
    }
    let obj: Record<string, Object>;
    try {
      obj = JSON.parse(content.text) as Record<string, Object>;
    } catch (e) {
      fail.message = '模型未返回有效 JSON，请重试';
      return fail;
    }
    fail.summary = this.str(obj['summary']);
    fail.slots = this.parseSlots(obj['slots']);
    fail.ok = true;
    fail.message = '分析完成';
    return fail;
  }

  /** 把日程压成 "HH:mm-HH:mm 标题" 行；只保留开始日等于目标日的事件。 */
  private serialize(events: NearFieldEvent[], date: string): string {
    const lines: string[] = [];
    for (let i = 0; i < events.length; i++) {
      const ev = events[i];
      const startMs = new Date(ev.start).getTime();
      const endMs = new Date(ev.end).getTime();
      if (isNaN(startMs) || isNaN(endMs)) {
        continue;
      }
      const day = this.formatDate(new Date(startMs));
      if (day !== date) {
        continue;
      }
      const line = this.hhmm(new Date(startMs)) + '-' + this.hhmm(new Date(endMs)) + ' ' + (ev.title ? ev.title : '（无标题）');
      lines.push(line);
    }
    return lines.join('\n');
  }

  /** 把两端日程合成"当天日程清单"：过滤出目标日、按开始时间排序、带来源。 */
  private buildAgenda(iphone: NearFieldEvent[], huawei: NearFieldEvent[], date: string): AgendaItem[] {
    const out: AgendaItem[] = [];
    this.appendAgenda(out, iphone, date, 'iPhone');
    this.appendAgenda(out, huawei, date, '华为');
    out.sort((a: AgendaItem, b: AgendaItem): number => a.start.localeCompare(b.start));
    return out;
  }

  private appendAgenda(out: AgendaItem[], events: NearFieldEvent[], date: string, source: string): void {
    for (let i = 0; i < events.length; i++) {
      const ev = events[i];
      const startMs = new Date(ev.start).getTime();
      const endMs = new Date(ev.end).getTime();
      if (isNaN(startMs) || isNaN(endMs)) { continue; }
      if (this.formatDate(new Date(startMs)) !== date) { continue; }
      out.push({
        start: this.hhmm(new Date(startMs)),
        end: this.hhmm(new Date(endMs)),
        title: ev.title ? ev.title : '（无标题）',
        source: source
      });
    }
  }

  private parseSlots(value: Object | undefined): FreeSlot[] {
    const result: FreeSlot[] = [];
    if (value === undefined) {
      return result;
    }
    let arr: Object[];
    try {
      arr = JSON.parse(JSON.stringify(value)) as Object[];
    } catch (e) {
      return result;
    }
    for (let i = 0; i < arr.length; i++) {
      const item = arr[i] as Record<string, Object>;
      const start = this.str(item['start']);
      const end = this.str(item['end']);
      if (!/^\d{2}:\d{2}$/.test(start) || !/^\d{2}:\d{2}$/.test(end)) {
        continue;
      }
      const num = item['minutes'];
      const minutes = typeof num === 'number' ? (num as number) : this.minutesBetween(start, end);
      result.push({
        start: start,
        end: end,
        minutes: minutes,
        note: this.str(item['note'])
      });
    }
    result.sort((a: FreeSlot, b: FreeSlot): number => a.start.localeCompare(b.start));
    return result;
  }

  private minutesBetween(start: string, end: string): number {
    const s = start.split(':');
    const e = end.split(':');
    const sm = Number.parseInt(s[0], 10) * 60 + Number.parseInt(s[1], 10);
    const em = Number.parseInt(e[0], 10) * 60 + Number.parseInt(e[1], 10);
    return em > sm ? em - sm : 0;
  }

  /** 统一的 DeepSeek Chat Completions 调用。 */
  private async call(system: string, user: string, maxTokens: number): Promise<CallResult> {
    const body: ChatRequestBody = {
      model: MODEL,
      messages: [
        { role: 'system', content: system },
        { role: 'user', content: user },
      ],
      response_format: { type: 'json_object' },
      temperature: 0.2,
      max_tokens: maxTokens,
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
      const text: string = typeof response.result === 'string'
        ? response.result
        : JSON.stringify(response.result);
      if (response.responseCode !== 200) {
        return { ok: false, message: 'DeepSeek HTTP ' + response.responseCode + '：' + text.substring(0, 120), text: '' };
      }
      const parsed = JSON.parse(text) as ChatResponseBody;
      if (!parsed.choices || parsed.choices.length === 0) {
        return { ok: false, message: 'DeepSeek 返回为空', text: '' };
      }
      let content: string = parsed.choices[0].message.content.trim();
      // 去掉可能的代码块围栏
      if (content.startsWith('```')) {
        content = content.replace(/^```(?:json)?\s*/i, '').replace(/\s*```$/, '').trim();
      }
      if (!content) {
        return { ok: false, message: '模型未返回有效内容，请换个说法重试', text: '' };
      }
      return { ok: true, message: '', text: content };
    } catch (e) {
      const err = e as BusinessError;
      const msg: string = err && err.message ? err.message : String(e);
      return { ok: false, message: '请求失败：' + msg, text: '' };
    } finally {
      request.destroy();
    }
  }

  private str(v: Object | undefined): string {
    if (typeof v === 'string') {
      return v as string;
    }
    return '';
  }

  private hhmm(d: Date): string {
    const pad = (n: number): string => (n < 10 ? '0' : '') + n;
    return pad(d.getHours()) + ':' + pad(d.getMinutes());
  }

  private formatDate(d: Date): string {
    const pad = (n: number): string => (n < 10 ? '0' : '') + n;
    return d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate());
  }
}
