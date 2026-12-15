export type StructuredShareKind = 'markdown' | 'vcard' | 'ics';

export function structuredShareExtension(kind: StructuredShareKind): string {
  if (kind === 'vcard') {
    return '.vcf';
  }
  if (kind === 'ics') {
    return '.ics';
  }
  return '.md';
}

export function structuredShareFallbackName(kind: StructuredShareKind): string {
  if (kind === 'vcard') {
    return '星河桥联系人';
  }
  if (kind === 'ics') {
    return '星河桥日历';
  }
  return '星河桥备忘录';
}

export function structuredShareUtd(kind: StructuredShareKind): string {
  if (kind === 'vcard') {
    return 'general.vcard';
  }
  if (kind === 'ics') {
    return 'general.ics';
  }
  return 'general.markdown';
}

export function structuredShareLabel(kind: StructuredShareKind): string {
  return kind === 'markdown' ? 'TEXT' : 'FILE';
}
