// Visitor blocking (migration 8800): which company a public page belongs to.
export type ScopeKind = 'platform' | 'shop' | 'form' | 'booking' | 'field_booking' | 'chat' | 'landing' | 'site';

const COMPANY_PAGES: [RegExp, ScopeKind][] = [
  [/^\/(?:shop|store)\/([a-z0-9-]{3,40})(?:\/|$)/i, 'shop'],
  [/^\/(?:api\/forms|form)\/([A-Za-z0-9_-]{8,80})(?:\/|$)/, 'form'],
  [/^\/book\/field\/([A-Za-z0-9_-]{8,80})\/?$/, 'field_booking'],
  [/^\/(?:api\/)?book\/([A-Za-z0-9_-]{8,80})(?:\/|$)/, 'booking'],
  [/^\/(?:api\/)?chat\/([A-Za-z0-9_-]{8,80})(?:\/|$)/, 'chat'],
  [/^\/lp\/([a-z0-9-]{1,120})\/?$/i, 'landing']
];
// Pages every company shares. A company whose shop or landing page has one of these names must not reach the others' visitors.
const SHARED: Partial<Record<ScopeKind, string[]>> = {
  shop: ['track', 'review', 'collect', 'display'], landing: ['preferences', 'unsubscribe'], booking: ['card-saved']
};

export function companyScope(pathname: string): { kind: ScopeKind; ref: string } | null {
  // The pages decode their address, so /shop/my%73hop is the same shop as /shop/myshop
  const path = pathname.split('/').map((part) => { try { return decodeURIComponent(part); } catch { return part; } }).join('/');
  for (const [pattern, kind] of COMPANY_PAGES) {
    const match = pattern.exec(path);
    if (!match) continue;
    const ref = kind === 'shop' || kind === 'landing' ? match[1].toLowerCase() : match[1];
    return SHARED[kind]?.includes(ref) ? null : { kind, ref };
  }
  return null;
}
