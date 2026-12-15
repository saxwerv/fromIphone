/**
 * 中文日程命令解析器（星河桥日程命令帧 v1）。
 *
 * 纯函数、无 ArkUI / BLE 依赖。输出字段与
 * docs/reference/2026-12-14-schedule-bridge-protocol.md 的 0x40 帧对齐：
 * target 0 = 日历，1 = 提醒事项。
 */

export const CALENDAR_TARGET_CALENDAR: number = 0;
export const CALENDAR_TARGET_REMINDER: number = 1;

const DEFAULT_COMMAND: string = '帮我设置明天上午9点的会议日程';
const DEFAULT_TITLE: string = '会议';
const DEFAULT_DURATION_MINUTES: number = 60;
const CALENDAR_DEFAULT_ALARM_MINUTES: number = 10;
const REMINDER_DEFAULT_ALARM_MINUTES: number = 0;
const MAX_DURATION_MINUTES: number = 1440;
const MAX_ALARM_MINUTES: number = 10080;

export interface CalendarParseResult {
  target: number;
  startEpochSeconds: number;
  durationMinutes: number;
  alarmMinutesBefore: number;
  title: string;
  displayText: string;
  startLabel: string;
}

interface ParsedTime {
  found: boolean;
  hour: number;
  minute: number;
  phrase: string;
}

interface ParsedDate {
  offset: number;
  label: string;
  phrase: string;
}

interface ParsedCount {
  found: boolean;
  value: number;
  phrase: string;
}

const TIME_POINT_ALL: RegExp =
  /(上午|下午|晚上|中午|早上|凌晨)?\s*(\d{1,2})\s*[点點時时]\s*(半|(\d{1,2})\s*分)?/;
const TIME_POINT_CN_ALL: RegExp =
  /(上午|下午|晚上|中午|早上|凌晨)?\s*([零一二两三四五六七八九十]{1,3})\s*[点點時时]\s*(半|([零一二两三四五六七八九十]{1,3})\s*分)?/;
const TIME_HHMM_ALL: RegExp =
  /(上午|下午|晚上|中午|早上|凌晨)?\s*(\d{1,2})\s*:\s*(\d{2})/;
const TIME_POINT_G: RegExp =
  /(上午|下午|晚上|中午|早上|凌晨)?\s*\d{1,2}\s*[点點時时]\s*(半|\d{1,2}\s*分)?/g;
const TIME_POINT_CN_G: RegExp =
  /(上午|下午|晚上|中午|早上|凌晨)?\s*[零一二两三四五六七八九十]{1,3}\s*[点點時时]\s*(半|[零一二两三四五六七八九十]{1,3}\s*分)?/g;
const TIME_HHMM_G: RegExp =
  /(上午|下午|晚上|中午|早上|凌晨)?\s*\d{1,2}\s*:\s*\d{2}/g;
const DATE_ALL: RegExp = /大后天|后天|明天|今天/;
const DATE_G: RegExp = /大后天|后天|明天|今天/g;

const DURATION_HALF_HOURS: RegExp =
  /(\d+|[一二两三四五六七八九十]+)\s*个\s*半小时/;
const DURATION_HOURS: RegExp =
  /(\d+|[一二两三四五六七八九十]+)\s*个?\s*小时/;
const DURATION_MINUTES: RegExp =
  /(\d+|[一二两三四五六七八九十]+)\s*分钟/;
const DURATION_HALF: RegExp = /半\s*个?\s*小时/;

const ALARM_HALF_HOURS: RegExp =
  /提前\s*(\d+|[一二两三四五六七八九十]+)\s*个\s*半小时/;
const ALARM_HOURS: RegExp =
  /提前\s*(\d+|[一二两三四五六七八九十]+)\s*个?\s*小时/;
const ALARM_HALF: RegExp = /提前\s*半\s*个?\s*小时/;
const ALARM_MINUTES: RegExp =
  /提前\s*(\d+|[一二两三四五六七八九十]+)\s*分钟/;

function normalizeCommand(text: string): string {
  let out: string = '';
  for (let i = 0; i < text.length; i += 1) {
    const ch: string = text.charAt(i);
    const code: number = text.charCodeAt(i);
    if (code >= 0xFF10 && code <= 0xFF19) {
      // 全角数字转 ASCII，方便统一正则。
      out += `${code - 0xFF10}`;
    } else if (ch === '：') {
      out += ':';
    } else if (ch === '　') {
      out += ' ';
    } else if (code === 0) {
      // 丢弃 NUL，协议不允许标题含 NUL。
    } else {
      out += ch;
    }
  }
  return out;
}

function chineseDigit(ch: string): number {
  const table: string = '零一二三四五六七八九';
  const index: number = table.indexOf(ch);
  if (index >= 0) return index;
  if (ch === '两') return 2;
  return -1;
}

function parseCountToken(token: string): number {
  if (token.length === 0) return -1;
  let allAsciiDigits: boolean = true;
  for (let i = 0; i < token.length; i += 1) {
    const code: number = token.charCodeAt(i);
    if (code < 0x30 || code > 0x39) {
      allAsciiDigits = false;
      break;
    }
  }
  if (allAsciiDigits) {
    const value: number = Number(token);
    return Number.isFinite(value) ? value : -1;
  }
  if (token === '十') return 10;
  const tenIndex: number = token.indexOf('十');
  if (tenIndex >= 0) {
    let tens: number = 1;
    if (tenIndex > 0) {
      const tensValue: number = chineseDigit(token.substring(0, tenIndex));
      if (tensValue < 0) return -1;
      tens = tensValue;
    }
    let ones: number = 0;
    if (tenIndex + 1 < token.length) {
      const onesValue: number = chineseDigit(token.substring(tenIndex + 1));
      if (onesValue < 0) return -1;
      ones = onesValue;
    }
    return tens * 10 + ones;
  }
  if (token.length === 1) {
    return chineseDigit(token);
  }
  return -1;
}

function applyPeriod(period: string, hour: number): number {
  if (period === '下午' || period === '晚上') {
    return hour < 12 ? hour + 12 : hour;
  }
  if (period === '中午') {
    return hour < 11 ? hour + 12 : hour;
  }
  if (period === '上午' || period === '早上' || period === '凌晨') {
    return hour === 12 ? 0 : hour;
  }
  return hour;
}

function parseTime(text: string): ParsedTime {
  const hhmm: RegExpMatchArray | null = text.match(TIME_HHMM_ALL);
  if (hhmm !== null) {
    const period: string = hhmm[1] !== undefined ? hhmm[1] : '';
    const hourText: string = hhmm[2] !== undefined ? hhmm[2] : '';
    const minuteText: string = hhmm[3] !== undefined ? hhmm[3] : '';
    const hour: number = applyPeriod(period, Number(hourText));
    const minute: number = Number(minuteText);
    if (Number.isFinite(hour) && Number.isFinite(minute) &&
      hour >= 0 && hour <= 23 && minute >= 0 && minute <= 59) {
      return { found: true, hour: hour, minute: minute, phrase: hhmm[0] };
    }
  }
  const point: RegExpMatchArray | null = text.match(TIME_POINT_ALL);
  if (point !== null) {
    const period: string = point[1] !== undefined ? point[1] : '';
    const hourText: string = point[2] !== undefined ? point[2] : '';
    const minuteWord: string = point[3] !== undefined ? point[3] : '';
    let minute: number = 0;
    if (minuteWord === '半') {
      minute = 30;
    } else if (point[4] !== undefined) {
      minute = Number(point[4]);
    }
    const hour: number = applyPeriod(period, Number(hourText));
    if (Number.isFinite(hour) && Number.isFinite(minute) &&
      hour >= 0 && hour <= 23 && minute >= 0 && minute <= 59) {
      return { found: true, hour: hour, minute: minute, phrase: point[0] };
    }
  }
  const pointCN: RegExpMatchArray | null = text.match(TIME_POINT_CN_ALL);
  if (pointCN !== null) {
    const period: string = pointCN[1] !== undefined ? pointCN[1] : '';
    const hourText: string = pointCN[2] !== undefined ? pointCN[2] : '';
    const minuteWord: string = pointCN[3] !== undefined ? pointCN[3] : '';
    const parsedHour: number = parseCountToken(hourText);
    let minute: number = 0;
    if (minuteWord === '半') {
      minute = 30;
    } else if (pointCN[4] !== undefined) {
      minute = parseCountToken(pointCN[4]);
    }
    const hour: number = applyPeriod(period, parsedHour);
    if (parsedHour >= 0 && Number.isFinite(hour) &&
      Number.isFinite(minute) && hour >= 0 && hour <= 23 &&
      minute >= 0 && minute <= 59) {
      return { found: true, hour: hour, minute: minute, phrase: pointCN[0] };
    }
  }
  return { found: false, hour: 9, minute: 0, phrase: '' };
}

function parseDate(text: string): ParsedDate {
  const matched: RegExpMatchArray | null = text.match(DATE_ALL);
  if (matched !== null) {
    const phrase: string = matched[0];
    let offset: number = 1;
    if (phrase === '今天') {
      offset = 0;
    } else if (phrase === '后天') {
      offset = 2;
    } else if (phrase === '大后天') {
      offset = 3;
    }
    return { offset: offset, label: phrase, phrase: phrase };
  }
  return { offset: 1, label: '明天', phrase: '' };
}

function parseDuration(text: string): ParsedCount {
  const halfHours: RegExpMatchArray | null = text.match(DURATION_HALF_HOURS);
  if (halfHours !== null) {
    const countText: string = halfHours[1] !== undefined ? halfHours[1] : '';
    const count: number = parseCountToken(countText);
    if (count > 0) {
      return { found: true, value: count * 60 + 30, phrase: halfHours[0] };
    }
  }
  const hours: RegExpMatchArray | null = text.match(DURATION_HOURS);
  if (hours !== null) {
    const countText: string = hours[1] !== undefined ? hours[1] : '';
    const count: number = parseCountToken(countText);
    if (count > 0) {
      return { found: true, value: count * 60, phrase: hours[0] };
    }
  }
  const minutes: RegExpMatchArray | null = text.match(DURATION_MINUTES);
  if (minutes !== null) {
    const countText: string = minutes[1] !== undefined ? minutes[1] : '';
    const count: number = parseCountToken(countText);
    if (count > 0) {
      return { found: true, value: count, phrase: minutes[0] };
    }
  }
  const half: RegExpMatchArray | null = text.match(DURATION_HALF);
  if (half !== null) {
    return { found: true, value: 30, phrase: half[0] };
  }
  return { found: false, value: DEFAULT_DURATION_MINUTES, phrase: '' };
}

function parseAlarm(text: string): ParsedCount {
  const halfHours: RegExpMatchArray | null = text.match(ALARM_HALF_HOURS);
  if (halfHours !== null) {
    const countText: string = halfHours[1] !== undefined ? halfHours[1] : '';
    const count: number = parseCountToken(countText);
    if (count > 0) {
      return { found: true, value: count * 60 + 30, phrase: halfHours[0] };
    }
  }
  const hours: RegExpMatchArray | null = text.match(ALARM_HOURS);
  if (hours !== null) {
    const countText: string = hours[1] !== undefined ? hours[1] : '';
    const count: number = parseCountToken(countText);
    if (count > 0) {
      return { found: true, value: count * 60, phrase: hours[0] };
    }
  }
  const half: RegExpMatchArray | null = text.match(ALARM_HALF);
  if (half !== null) {
    return { found: true, value: 30, phrase: half[0] };
  }
  const minutes: RegExpMatchArray | null = text.match(ALARM_MINUTES);
  if (minutes !== null) {
    const countText: string = minutes[1] !== undefined ? minutes[1] : '';
    const count: number = parseCountToken(countText);
    if (count > 0) {
      return { found: true, value: count, phrase: minutes[0] };
    }
  }
  return { found: false, value: 0, phrase: '' };
}

function inferTarget(text: string): number {
  const hasReminder: boolean = text.indexOf('提醒') >= 0;
  const hasCalendar: boolean =
    text.indexOf('日历') >= 0 || text.indexOf('日程') >= 0;
  return hasReminder && !hasCalendar
    ? CALENDAR_TARGET_REMINDER
    : CALENDAR_TARGET_CALENDAR;
}

function cleanTitle(
  working: string,
  timePhrase: string,
  datePhrase: string
): string {
  let title: string = working;
  if (timePhrase.length > 0) {
    title = title.split(timePhrase).join(' ');
  }
  if (datePhrase.length > 0) {
    title = title.split(datePhrase).join(' ');
  }
  title = title.replace(TIME_POINT_G, ' ');
  title = title.replace(TIME_POINT_CN_G, ' ');
  title = title.replace(TIME_HHMM_G, ' ');
  title = title.replace(DATE_G, ' ');
  const commandWords: string[] = [
    '帮我设置', '帮我安排', '帮我添加', '帮我', '帮忙',
    '设置', '安排', '添加', '新建', '创建',
    '提醒我', '提醒事项', '提醒',
    '日程', '日历', '事项',
    '预计', '时长'
  ];
  for (let i = 0; i < commandWords.length; i += 1) {
    title = title.split(commandWords[i]).join(' ');
  }
  title = title.replace(/^请\s*/, '');
  title = title.replace(
    /[，。！？、,.!?;；:：\-—_~～()（）\[\]【】"“”'‘’]+/g,
    ' '
  );
  title = title.replace(/\s+/g, ' ').trim();
  title = title.replace(/^[的了吧啊呀哦嗯\s]+/, '');
  title = title.replace(/[的了吧啊呀哦嗯\s]+$/, '');
  if (title.length === 0) return DEFAULT_TITLE;
  return title;
}

function formatHHmm(hour: number, minute: number): string {
  const h: string = hour < 10 ? `0${hour}` : `${hour}`;
  const m: string = minute < 10 ? `0${minute}` : `${minute}`;
  return `${h}:${m}`;
}

export function calendarTargetLabel(target: number): string {
  return target === CALENDAR_TARGET_REMINDER ? '提醒事项' : '日历';
}

export class CalendarCommandParser {
  static defaultCommand(): string {
    return DEFAULT_COMMAND;
  }

  /**
   * 解析中文日程命令。forceTarget 传 0/1 时覆盖文本推断，
   * 传 -1（默认）时按协议推断：含“提醒”且不含“日历/日程” → 提醒事项。
   */
  static parse(text: string, forceTarget: number = -1): CalendarParseResult {
    const normalized: string = normalizeCommand(text);
    const inferredTarget: number = inferTarget(normalized);
    const target: number =
      (forceTarget === CALENDAR_TARGET_CALENDAR ||
        forceTarget === CALENDAR_TARGET_REMINDER)
        ? forceTarget
        : inferredTarget;

    let working: string = normalized;
    const alarm: ParsedCount = parseAlarm(working);
    if (alarm.found && alarm.phrase.length > 0) {
      working = working.split(alarm.phrase).join(' ');
    }
    const duration: ParsedCount = parseDuration(working);
    if (duration.found && duration.phrase.length > 0) {
      working = working.split(duration.phrase).join(' ');
    }
    const time: ParsedTime = parseTime(working);
    const date: ParsedDate = parseDate(working);

    let durationMinutes: number =
      duration.found ? duration.value : DEFAULT_DURATION_MINUTES;
    if (!Number.isFinite(durationMinutes) || durationMinutes < 1) {
      durationMinutes = DEFAULT_DURATION_MINUTES;
    }
    if (durationMinutes > MAX_DURATION_MINUTES) {
      durationMinutes = MAX_DURATION_MINUTES;
    }

    let alarmMinutes: number = alarm.found
      ? alarm.value
      : (target === CALENDAR_TARGET_REMINDER
        ? REMINDER_DEFAULT_ALARM_MINUTES
        : CALENDAR_DEFAULT_ALARM_MINUTES);
    if (!Number.isFinite(alarmMinutes) || alarmMinutes < 0) {
      alarmMinutes = 0;
    }
    if (alarmMinutes > MAX_ALARM_MINUTES) {
      alarmMinutes = MAX_ALARM_MINUTES;
    }

    const title: string = cleanTitle(working, time.phrase, date.phrase);

    const now: Date = new Date();
    const start: Date = new Date(
      now.getFullYear(),
      now.getMonth(),
      now.getDate() + date.offset,
      time.hour,
      time.minute,
      0,
      0
    );
    const startEpochSeconds: number = Math.floor(start.getTime() / 1000);

    const startLabel: string =
      `${date.label} ${formatHHmm(time.hour, time.minute)}`;
    const totalEndMinutes: number =
      time.hour * 60 + time.minute + durationMinutes;
    const endHour: number = Math.floor(totalEndMinutes / 60) % 24;
    const endMinute: number = totalEndMinutes % 60;
    const nextDaySuffix: string = totalEndMinutes >= 1440 ? '（次日）' : '';
    const targetLabel: string = calendarTargetLabel(target);
    const alarmSuffix: string =
      alarmMinutes > 0 ? ` · 提前${alarmMinutes}分钟` : '';
    const displayText: string =
      `${startLabel}–${formatHHmm(endHour, endMinute)}${nextDaySuffix}` +
      ` · ${title} · ${targetLabel}${alarmSuffix}`;

    return {
      target: target,
      startEpochSeconds: startEpochSeconds,
      durationMinutes: durationMinutes,
      alarmMinutesBefore: alarmMinutes,
      title: title,
      displayText: displayText,
      startLabel: startLabel
    };
  }
}
