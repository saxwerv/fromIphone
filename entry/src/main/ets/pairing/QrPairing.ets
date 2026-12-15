export interface PairInfo {
  ok: boolean;
  ip: string;
  port: string;
  token: string;
  feature: string;
}

export const FEATURE_CONTINUITY: string = 'continuity';
export const FEATURE_CLIPBOARD: string = 'clipboard';
export const FEATURE_GALLERY: string = 'gallery';
export const FEATURE_FILES: string = 'files';

export function featurePort(feature: string): string {
  if (feature === FEATURE_CONTINUITY) return '18081';
  if (feature === FEATURE_CLIPBOARD) return '18082';
  if (feature === FEATURE_GALLERY) return '18080';
  if (feature === FEATURE_FILES) return '18083';
  return '';
}

export function featureLabel(feature: string): string {
  if (feature === FEATURE_CONTINUITY) return '接续';
  if (feature === FEATURE_CLIPBOARD) return '剪贴板';
  if (feature === FEATURE_GALLERY) return '图库';
  if (feature === FEATURE_FILES) return '文管';
  return feature;
}

function fail(): PairInfo {
  return { ok: false, ip: '', port: '', token: '', feature: '' };
}

function queryValue(query: string, key: string): string {
  if (query.length === 0) return '';
  const parts: string[] = query.split('&');
  for (let i = 0; i < parts.length; i += 1) {
    const eq: number = parts[i].indexOf('=');
    if (eq < 0) continue;
    if (parts[i].substring(0, eq) !== key) continue;
    const value: string = parts[i].substring(eq + 1);
    try {
      return decodeURIComponent(value);
    } catch {
      return value;
    }
  }
  return '';
}

/**
 * Parse both the v3 per-feature QR and the legacy v2 multi-feature QR.
 *
 * v3: xhbr://connect?v=3&feature=continuity&port=18081&ip=...&t=...
 * v2: xhbr://connect?ip=...&fs=18081&gallery=18080&t=...
 */
export function parsePair(raw: string): PairInfo {
  const text: string = raw.trim();
  if (text.length === 0) return fail();

  if (text.startsWith('xhbr://connect')) {
    const question: number = text.indexOf('?');
    if (question < 0) return fail();
    const query: string = text.substring(question + 1);
    const ip: string = queryValue(query, 'ip');
    const token: string = queryValue(query, 't');
    if (ip.length === 0 || token.length === 0) return fail();

    const feature: string = queryValue(query, 'feature');
    if (feature === FEATURE_CONTINUITY || feature === FEATURE_CLIPBOARD ||
      feature === FEATURE_GALLERY || feature === FEATURE_FILES) {
      const fallback: string = featurePort(feature);
      const port: string = queryValue(query, 'port');
      return {
        ok: true,
        ip: ip,
        port: port.length > 0 ? port : fallback,
        token: token,
        feature: feature
      };
    }

    // Legacy v2 codes have no feature; fs is the continuity/files service,
    // gallery is the photo service.
    const fsPort: string = queryValue(query, 'fs');
    const galleryPort: string = queryValue(query, 'gallery');
    const legacyPort: string = queryValue(query, 'port');
    if (fsPort.length > 0) {
      return {
        ok: true,
        ip: ip,
        port: fsPort,
        token: token,
        feature: FEATURE_CONTINUITY
      };
    }
    if (galleryPort.length > 0) {
      return {
        ok: true,
        ip: ip,
        port: galleryPort,
        token: token,
        feature: FEATURE_GALLERY
      };
    }
    if (legacyPort.length > 0) {
      return {
        ok: true,
        ip: ip,
        port: legacyPort,
        token: token,
        feature: ''
      };
    }
    return fail();
  }

  const lower: string = text.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    const schemeEnd: number = text.indexOf('://');
    let rest: string = text.substring(schemeEnd + 3);
    let query: string = '';
    const question: number = rest.indexOf('?');
    if (question >= 0) {
      query = rest.substring(question + 1);
      rest = rest.substring(0, question);
    }
    const slash: number = rest.indexOf('/');
    if (slash >= 0) rest = rest.substring(0, slash);
    if (rest.length === 0) return fail();
    let host: string = rest;
    let port: string = queryValue(query, 'port');
    const colon: number = rest.lastIndexOf(':');
    if (colon > 0) {
      host = rest.substring(0, colon);
      if (port.length === 0) port = rest.substring(colon + 1);
    }
    let token: string = queryValue(query, 't');
    if (token.length === 0) token = queryValue(query, 'token');
    if (host.length === 0 || token.length === 0) return fail();
    return { ok: true, ip: host, port: port, token: token, feature: '' };
  }

  return fail();
}

/** Strict one-feature parser used by each feature page. */
export function parseFeaturePair(raw: string, feature: string): PairInfo {
  const info: PairInfo = parsePair(raw);
  if (!info.ok) return info;
  if (info.feature !== feature) {
    return fail();
  }
  const expected: string = featurePort(feature);
  if (expected.length === 0 || info.port !== expected) {
    return fail();
  }
  return info;
}
