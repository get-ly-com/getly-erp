import { useEffect, useState } from 'react';
import { getSupabase } from './supabase';

// The sidebar shows only modules the person's role can open (Access Brain, the Access page).
// This only tidies the menu: the database still refuses anything the role doesn't allow.
// Menu items that aren't tied to a permission module (Today, Setup, Assistant...) always show,
// and if the lookup fails the full menu shows rather than an empty one.

// Menu key -> permission module(s); any allowed action in one of them shows the item
const PERM_MODULES: Record<string, string[]> = {
  access: ['access'], accounting: ['accounting'], analytics: ['analytics'], brain: ['brain'], chat: ['chat'],
  compensation: ['compensation', 'payroll'], crm: ['crm'], discovery: ['crm'], discuss: ['discuss'], docs: ['docs'],
  ecommerce: ['commerce', 'shop'], shop: ['shop', 'commerce'], field: ['field'], finance: ['finance'],
  planning: ['finance'], forecasting: ['finance'], scenarios: ['finance'], tax: ['tax', 'accounting'],
  governance: ['governance'], compliance: ['governance'], audit: ['governance'],
  hr: ['hr', 'payroll'], learning: ['hr'], integrations: ['integrations'], inventory: ['inventory'], iot: ['iot'],
  manufacturing: ['manufacturing'], marketing: ['marketing'], partners: ['partners'], projects: ['projects'],
  revenue: ['revenue'], scheduler: ['scheduler'], social: ['social'], spend: ['spend'], procurement: ['spend'],
  subscriptions: ['subscriptions'], team: ['team'], travel: ['travel', 'spend'], workforce: ['workforce'],
  // menu items that got their own permission module in migration 478
  pos: ['pos'], contracts: ['contracts'], sustainability: ['sustainability'], meetings: ['meetings'],
  marketplace: ['marketplace'], school: ['school'], industries: ['records'],
  // admin pages ride on the module they manage (Security stays: it is everyone's own two-factor set-up)
  import: ['integrations'], countries: ['accounting', 'tax']
};

const cache = new Map<string, Set<string> | null>();

export function useAllowedModules(tenantId: string): Set<string> | null {
  const [allowed, setAllowed] = useState<Set<string> | null>(cache.get(tenantId) ?? null);
  useEffect(() => {
    if (cache.has(tenantId)) { setAllowed(cache.get(tenantId) ?? null); return; }
    let live = true;
    getSupabase().schema('public').rpc('access_me', { p_tenant: tenantId }).then(({ data, error }) => {
      const keys: unknown = data?.allowed;
      const set = !error && Array.isArray(keys) ? new Set(keys.map((k) => String(k).split('.')[0])) : null;
      cache.set(tenantId, set);
      if (live) setAllowed(set);
    }, () => { if (live) setAllowed(null); });
    return () => { live = false; };
  }, [tenantId]);
  return allowed;
}

export function canSee(navKey: string, allowed: Set<string> | null): boolean {
  if (!allowed) return true;
  const modules = PERM_MODULES[navKey];
  return !modules || modules.some((m) => allowed.has(m));
}
