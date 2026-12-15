export const SYSTEM_SHARE_TEXT_BUDGET_BYTES: number = 160 * 1024;

export function utf8TextByteLength(value: string): number {
  let bytes: number = 0;
  for (let index: number = 0; index < value.length; index++) {
    const code: number = value.charCodeAt(index);
    if (code <= 0x7F) {
      bytes += 1;
    } else if (code <= 0x7FF) {
      bytes += 2;
    } else if (code >= 0xD800 && code <= 0xDBFF &&
      index + 1 < value.length &&
      value.charCodeAt(index + 1) >= 0xDC00 &&
      value.charCodeAt(index + 1) <= 0xDFFF) {
      bytes += 4;
      index++;
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

export function normalizeShareTitle(rawTitle: string, fallback: string): string {
  let title: string = rawTitle
    .replace(/[\r\n\t]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  if (title.length === 0) {
    title = fallback.trim();
  }
  if (title.length > 120) {
    title = title.substring(0, 120).trim();
  }
  return title;
}

export function canShareText(content: string): boolean {
  return content.trim().length > 0 &&
    utf8TextByteLength(content) <= SYSTEM_SHARE_TEXT_BUDGET_BYTES;
}
