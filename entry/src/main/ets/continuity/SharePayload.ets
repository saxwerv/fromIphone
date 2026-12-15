/**
 * Pure share-payload helpers. Kept free of HarmonyOS imports so the router
 * tests can transpile and execute them on the host.
 */

export function firstHttpUrl(value: string): string {
  const match: RegExpMatchArray | null =
    value.match(/https?:\/\/[^\s"'<>]+/i);
  if (match === null || match.length === 0) return '';
  return match[0].replace(/[.,!?;:)]+$/g, '');
}

function safeDecode(value: string): string {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

function queryValue(value: string, key: string): string {
  const query: number = value.indexOf('?');
  if (query < 0) return '';
  const hash: number = value.indexOf('#', query);
  const parts: string[] = value.substring(
    query + 1,
    hash >= 0 ? hash : value.length
  ).split('&');
  for (const part of parts) {
    const equals: number = part.indexOf('=');
    const rawKey: string = equals >= 0
      ? part.substring(0, equals)
      : part;
    if (safeDecode(rawKey.replace(/\+/g, ' ')) !== key) continue;
    return safeDecode(
      (equals >= 0 ? part.substring(equals + 1) : '')
        .replace(/\+/g, ' ')
    );
  }
  return '';
}

export function compactShareUrl(value: string): string {
  const url: string = value.trim();
  const schemeEnd: number = url.indexOf('://');
  if (schemeEnd < 0) return url;
  const rest: string = url.substring(schemeEnd + 3);
  const slash: number = rest.indexOf('/');
  const host: string = (slash >= 0
    ? rest.substring(0, slash)
    : rest).toLowerCase();
  const pathAndQuery: string = slash >= 0 ? rest.substring(slash) : '/';
  const query: number = pathAndQuery.indexOf('?');
  const path: string = query >= 0
    ? pathAndQuery.substring(0, query)
    : pathAndQuery;
  const origin: string = `${url.substring(0, schemeEnd + 3)}${host}`;

  // These apps only need the content path; query is analytics/share metadata.
  if (host === 'v.douyin.com' || host === 'www.douyin.com' ||
    host === 'v.youku.com' || host === 'm.youku.com') {
    return `${origin}${path}`;
  }
  // The H5 share URL carries many tracking params; the app deep link needs
  // only vid (video_id is the fallback).
  if (host === 'novelquickapp.com' ||
    host.endsWith('.novelquickapp.com')) {
    const vid: string = queryValue(url, 'vid') ||
      queryValue(url, 'video_id');
    if (vid.length > 0) {
      // The current iPhone build only knows the public 红果 host, not this
      // H5 host. Send the already-verified native content URI instead.
      return `dragon8662://video?vid=${encodeURIComponent(vid)}`;
    }
    return `${origin}${path}`;
  }

  const kept: string[] = [];
  const parts: string[] = query >= 0
    ? pathAndQuery.substring(query + 1).split('&')
    : [];
  for (const part of parts) {
    if (part.length === 0) continue;
    const equals: number = part.indexOf('=');
    const key: string = safeDecode(
      (equals >= 0 ? part.substring(0, equals) : part)
        .replace(/\+/g, ' ')
    ).toLowerCase();
    if (key.startsWith('utm_') || key.startsWith('share_') ||
      key.startsWith('fx-') || key.startsWith('ts-') ||
      key === 'spm' || key === 'from' || key === 'source' ||
      key === 'scene' || key === 'sharetimestamp' ||
      key === 'shareid' || key === 'report_params' ||
      key === 'page_type' || key === 'did' ||
      key === 'encrypt_did' || key === 'encrypt_uid' ||
      key === 'user_id' || key === 'landing_source' ||
      key === 'entrance') {
      continue;
    }
    kept.push(part);
  }
  return `${origin}${path}${kept.length > 0
    ? `?${kept.join('&')}`
    : ''}`;
}
