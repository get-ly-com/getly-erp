// Website visitor tracking (migration 8453): shared helpers for the beacon API route and the screens.
// The beacon's database function (marketing.crm_track_hit) needs the messaging server key, so only the route calls it.

export const SITE_KEY = /^ejs_[0-9a-f]{24}$/;
export const VISITOR_ID = /^[A-Za-z0-9_-]{16,64}$/;

// Cut a string to a length, drop control characters; '' for anything that is not a string
export const clip = (value: unknown, max: number): string =>
  typeof value === 'string' ? value.replace(/[\u0000-\u001f\u007f]/g, '').trim().slice(0, max) : '';

// The host name of an Origin or Referer header, lower case, without www.; '' when there is none
export const hostOf = (value: unknown): string => {
  try {
    const host = new URL(String(value || '')).hostname.toLowerCase();
    return host.replace(/^www\./, '');
  } catch { return ''; }
};

// True when host is one of the allowed domains or a sub-domain of one
export const hostAllowed = (host: string, domains: string[]): boolean =>
  !!host && domains.some((d) => host === d || host.endsWith(`.${d}`));

// A page address safe to keep: http(s) only, no fragment, no query string unless keepQuery
export const cleanUrl = (raw: unknown, keepQuery = false): string => {
  try {
    const url = new URL(clip(raw, 2000));
    if (url.protocol !== 'http:' && url.protocol !== 'https:') return '';
    url.hash = '';
    url.username = '';
    url.password = '';
    if (!keepQuery) url.search = '';
    return url.toString().slice(0, 1000);
  } catch { return ''; }
};

// The script tag a company pastes on its website
export const snippetFor = (appOrigin: string, siteKey: string, requireConsent: boolean, ignoreDnt: boolean): string =>
  `<script async src="${appOrigin.replace(/\/+$/, '')}/embed/t.js" data-site="${siteKey}"`
  + `${requireConsent ? ' data-require-consent' : ''}${ignoreDnt ? ' data-ignore-dnt="true"' : ''}></script>`;

// A page address shown short: host + path
export const shortUrl = (url: string): string => {
  try { const u = new URL(url); return `${u.hostname.replace(/^www\./, '')}${u.pathname === '/' ? '' : u.pathname}${u.search}`; }
  catch { return url; }
};
