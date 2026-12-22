// Visitor blocking (migration 8800): the rules themselves. No imports, so the proxy, the API routes and the
// screens all decide exactly the same way.

export type BlockKind = 'ip' | 'range' | 'country' | 'browser' | 'os' | 'isp' | 'referrer';
export type RuleKind = BlockKind | 'allow';
export type ShieldRule = { kind: RuleKind; value: string; redirect_url?: string | null; expires_at?: string | null };
export type Network = { holder: string; ranges?: string[]; refreshed_at: string };
export type PageText = { title?: string; message?: string };
export type ShieldConfig = {
  tenant?: string | null; enabled: boolean; country_mode: 'block' | 'allow'; redirect_url?: string | null;
  pages?: Partial<Record<BlockKind | 'default', PageText>>; domains?: string[]; rules: ShieldRule[]; networks?: Record<string, Network>;
};
export type Visit = { ip: string; country: string; browser: string; os: string; referrer: string };
export type Block = { kind: BlockKind; value: string; redirect: string | null };

export const BROWSERS = ['Chrome', 'Edge', 'Firefox', 'Safari', 'Opera', 'Samsung Internet', 'Internet Explorer', 'Yandex',
  'UC Browser', 'Vivaldi', 'DuckDuckGo', 'Script or bot', 'Unknown'];
export const SYSTEMS = ['Windows', 'macOS', 'Linux', 'Android', 'iOS', 'ChromeOS', 'Unknown'];

// ---------------------------------------------------------------- addresses

export type Span = { v: 4 | 6; from: bigint; to: bigint };

function parseV4(text: string): bigint | null {
  const parts = text.split('.');
  if (parts.length !== 4 || !parts.every((p) => /^\d{1,3}$/.test(p) && Number(p) <= 255)) return null;
  return parts.reduce((sum, p) => sum * BigInt(256) + BigInt(p), BigInt(0));
}

function parseV6(text: string): bigint | null {
  let t = text;
  const tail = /^(.*:)(\d+\.\d+\.\d+\.\d+)$/.exec(t);
  if (tail) {
    const v4 = parseV4(tail[2]);
    if (v4 === null) return null;
    t = `${tail[1]}${(v4 >> BigInt(16)).toString(16)}:${(v4 & BigInt(0xffff)).toString(16)}`;
  }
  const halves = t.split('::');
  if (halves.length > 2) return null;
  const groups = (s: string) => (s ? s.split(':') : []);
  const head = groups(halves[0]);
  const rest = halves.length === 2 ? groups(halves[1]) : [];
  const missing = 8 - head.length - rest.length;
  if (halves.length === 2 ? missing < 1 : missing !== 0) return null;
  const all = [...head, ...Array(halves.length === 2 ? missing : 0).fill('0'), ...rest];
  if (!all.every((g) => /^[0-9a-f]{1,4}$/i.test(g))) return null;
  return all.reduce((sum, g) => sum * BigInt(65536) + BigInt(parseInt(g, 16)), BigInt(0));
}

const V4_IN_V6 = BigInt(0xffff);

export function parseIp(text: string): { v: 4 | 6; n: bigint } | null {
  const t = text.trim();
  const v4 = parseV4(t);
  if (v4 !== null) return { v: 4, n: v4 };
  const v6 = t.includes(':') ? parseV6(t) : null;
  if (v6 === null) return null;
  // ::ffff:1.2.3.4 is the same visitor as 1.2.3.4
  return v6 >> BigInt(32) === V4_IN_V6 ? { v: 4, n: v6 & BigInt(0xffffffff) } : { v: 6, n: v6 };
}

// "1.2.3.4", "1.2.3.0/24", "1.2.3.4-1.2.3.9" or an IPv6 address or /range
export function parseSpan(text: string): Span | null {
  const dash = text.split('-');
  if (dash.length === 2) {
    const a = parseIp(dash[0]);
    const b = parseIp(dash[1]);
    return a && b && a.v === b.v && a.n <= b.n ? { v: a.v, from: a.n, to: b.n } : null;
  }
  const [address, bits, extra] = text.split('/');
  const ip = parseIp(address);
  if (!ip || extra !== undefined) return null;
  const size = ip.v === 4 ? 32 : 128;
  if (bits === undefined) return { v: ip.v, from: ip.n, to: ip.n };
  if (!/^\d{1,3}$/.test(bits) || Number(bits) > size) return null;
  const host = BigInt(size - Number(bits));
  const from = (ip.n >> host) << host;
  return { v: ip.v, from, to: from + (BigInt(1) << host) - BigInt(1) };
}

const inSpan = (ip: { v: 4 | 6; n: bigint }, s: Span) => ip.v === s.v && ip.n >= s.from && ip.n <= s.to;
const spanOrder = (a: Span, b: Span) => a.v - b.v || (a.from < b.from ? -1 : a.from > b.from ? 1 : 0);

// Sorted with overlapping and touching ranges joined, ready for a binary search
export function mergeSpans(spans: Span[]): Span[] {
  const out: Span[] = [];
  for (const s of [...spans].sort(spanOrder)) {
    const last = out[out.length - 1];
    if (last && last.v === s.v && s.from <= last.to + BigInt(1)) {
      if (s.to > last.to) out[out.length - 1] = { ...last, to: s.to };
    } else out.push(s);
  }
  return out;
}

export function spansContain(spans: Span[], ip: { v: 4 | 6; n: bigint }): boolean {
  let lo = 0;
  let hi = spans.length - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    const s = spans[mid];
    if (inSpan(ip, s)) return true;
    if (s.v < ip.v || (s.v === ip.v && s.to < ip.n)) lo = mid + 1; else hi = mid - 1;
  }
  return false;
}

// ---------------------------------------------------------------- browser and system

export function readAgent(ua: string): { browser: string; os: string } {
  const has = (re: RegExp) => re.test(ua);
  const browser =
    !ua.trim() || has(/\b(curl|wget|python|scrapy|httpclient|go-http|java|libwww|okhttp|axios|node-fetch|headless\w*|phantomjs|(?!cubot\b)\w*bot|\w*crawler|\w*spider)\b/i) ? 'Script or bot'
      : has(/\bEdg(e|A|iOS)?\//) ? 'Edge'
        : has(/\b(OPR|Opera|OPiOS|OPT)\b/) ? 'Opera'
          : has(/\bSamsungBrowser\//) ? 'Samsung Internet'
            : has(/\bYaBrowser\//) ? 'Yandex'
              : has(/\bUC ?Browser\b|\bUBrowser\//i) ? 'UC Browser'
                : has(/\bVivaldi\//) ? 'Vivaldi'
                  : has(/\b(DuckDuckGo|Ddg)\//) ? 'DuckDuckGo'
                    : has(/\bMSIE |\bTrident\//) ? 'Internet Explorer'
                      : has(/\b(Firefox|FxiOS)\//) ? 'Firefox'
                        : has(/\b(Chrome|CriOS|Chromium)\//) ? 'Chrome'
                          : has(/\bSafari\//) && has(/\bVersion\//) ? 'Safari' : 'Unknown';
  const os = has(/\b(iPhone|iPad|iPod)\b/) ? 'iOS' : has(/\bAndroid\b/) ? 'Android' : has(/\bCrOS\b/) ? 'ChromeOS'
    : has(/\bWindows\b/) ? 'Windows' : has(/\b(Macintosh|Mac OS X)\b/) ? 'macOS' : has(/\bLinux\b/) ? 'Linux' : 'Unknown';
  return { browser, os };
}

// The host name of a referring page, without www.; '' when there is none
export function referrerHost(value: string): string {
  try { return new URL(value).hostname.toLowerCase().replace(/^www\./, ''); } catch { return ''; }
}

// ---------------------------------------------------------------- deciding

export type Compiled = {
  config: ShieldConfig; allow: Span[];
  spans: { rule: ShieldRule; span: Span }[];
  isps: { rule: ShieldRule; spans: Span[] }[];
  named: Map<string, ShieldRule>; referrers: ShieldRule[]; countries: Set<string>;
};

export const toSpans = (ranges: string[]) => mergeSpans(ranges.flatMap((r) => { const s = parseSpan(r); return s ? [s] : []; }));

// providers: ranges already prepared by the server, by network number; otherwise they are read from the config
export function compile(config: ShieldConfig, providers?: Map<string, Span[]>): Compiled {
  const of = (...kinds: RuleKind[]) => config.rules.filter((r) => kinds.includes(r.kind));
  const span = (r: ShieldRule) => { const s = parseSpan(r.value); return s ? [{ rule: r, span: s }] : []; };
  return {
    config,
    allow: of('allow').flatMap(span).map((x) => x.span),
    spans: of('ip', 'range').flatMap(span),
    isps: of('isp').map((rule) => ({ rule, spans: providers?.get(rule.value) || toSpans(config.networks?.[rule.value]?.ranges || []) })),
    named: new Map(of('country', 'browser', 'os').map((r) => [`${r.kind}:${r.value}`, r])),
    referrers: of('referrer'),
    countries: new Set(of('country').map((r) => r.value))
  };
}

// Which rule stops this visit, or null to let it in. The allow list always wins.
// onlyAddress: for API calls, where payment providers and other servers call in and only an exact address should count.
export function decide(c: Compiled, visit: Visit, onlyAddress = false, now = Date.now()): Block | null {
  if (!c.config.enabled) return null;
  const live = (r: ShieldRule) => !r.expires_at || Date.parse(r.expires_at) > now;
  const block = (kind: BlockKind, value: string, rule?: ShieldRule): Block =>
    ({ kind, value, redirect: rule?.redirect_url || c.config.redirect_url || null });

  const ip = parseIp(visit.ip);
  if (ip) {
    if (c.allow.some((s) => inSpan(ip, s))) return null;
    const hit = c.spans.find((x) => inSpan(ip, x.span) && live(x.rule));
    if (hit) return block(hit.rule.kind as BlockKind, hit.rule.value, hit.rule);
  }
  if (onlyAddress) return null;

  // An unknown country is let in, and an empty "only these countries" list blocks nobody
  if (visit.country) {
    const rule = c.named.get(`country:${visit.country}`);
    if (c.config.country_mode === 'block' ? rule && live(rule) : c.countries.size > 0 && !(rule && live(rule))) {
      return block('country', visit.country, c.config.country_mode === 'block' ? rule : undefined);
    }
  }
  if (ip) {
    const isp = c.isps.find((x) => live(x.rule) && spansContain(x.spans, ip));
    if (isp) return block('isp', isp.rule.value, isp.rule);
  }
  for (const kind of ['os', 'browser'] as const) {
    const rule = c.named.get(`${kind}:${visit[kind]}`);
    if (rule && live(rule)) return block(kind, rule.value, rule);
  }
  const from = visit.referrer;
  const ref = from ? c.referrers.find((r) => live(r) && (from === r.value || from.endsWith(`.${r.value}`))) : undefined;
  return ref ? block('referrer', ref.value, ref) : null;
}

// ---------------------------------------------------------------- the block page

export const DEFAULT_PAGE = { title: 'You can’t open this page', message: 'Access from your connection has been blocked. If you think this is a mistake, contact the site owner.' };

export function pageText(config: Pick<ShieldConfig, 'pages'>, kind: BlockKind, ip: string): { title: string; message: string } {
  const own = config.pages?.[kind];
  const all = config.pages?.default;
  const fill = (s: string) => s.split('{ip}').join(ip);
  return { title: fill(own?.title || all?.title || DEFAULT_PAGE.title), message: fill(own?.message || all?.message || DEFAULT_PAGE.message) };
}

const escapeHtml = (s: string) => s.replace(/[&<>"']/g, (ch) => `&#${ch.charCodeAt(0)};`);

export const blockHtml = (text: { title: string; message: string }) => `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex">
<title>${escapeHtml(text.title)}</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#f7f7f5;color:#1b1b1b;font:16px/1.6 system-ui,sans-serif}
main{max-width:460px;margin:24px;padding:32px;background:#fff;border:1px solid #ddd;border-radius:10px}h1{margin:0 0 12px;font-size:22px;line-height:1.3}p{margin:0;white-space:pre-line;overflow-wrap:anywhere}
@media(prefers-color-scheme:dark){body{background:#141414;color:#eee}main{background:#1e1e1e;border-color:#383838}}</style></head>
<body><main><h1>${escapeHtml(text.title)}</h1><p>${escapeHtml(text.message)}</p></main></body></html>`;

// True when the visitor is already on the page we would send them to, so a redirect can't loop
export function sameplace(target: string, here: string): boolean {
  try {
    const a = new URL(target);
    const b = new URL(here);
    const path = (p: string) => p.replace(/\/+$/, '');
    return a.hostname.replace(/^www\./, '') === b.hostname.replace(/^www\./, '') && path(a.pathname) === path(b.pathname);
  } catch { return false; }
}
