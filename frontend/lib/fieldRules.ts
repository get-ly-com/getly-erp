import { getSupabase } from './supabase';

// Field security from the Access page: a role can hide or mask a field (salary, cost_price, account_number...).
// This applies the rules to what the app receives from database calls and table reads, so those fields do not
// appear on screen, in tables, or in exports made from what the screen shows. It is a display layer: the database
// still returns the value to the browser. Fields that must never leave the database belong in a view or a
// payroll/banking permission deny (which the database does enforce).

type Rule = { module: string; field: string; mode: 'hide' | 'mask' | 'read' };

const cache = new Map<string, { at: number; rules: Rule[] }>();
const TTL = 60_000;

// permission module(s) a database schema belongs to
const MODULES: Record<string, string[]> = {
  hr: ['hr', 'payroll', 'compensation'], comp: ['compensation', 'payroll'], mfg: ['manufacturing'], procure: ['spend'],
  grc: ['governance'], market: ['partners'], treasury: ['banking'], planning: ['finance'], discovery: ['crm'], learning: ['hr']
};
const modulesOf = (schema: string) => MODULES[schema] || [schema];

// Calls that start together share one lookup instead of each asking the database
const pending = new Map<string, Promise<Rule[]>>();

const load = async (tenantId: string): Promise<Rule[]> => {
  const hit = cache.get(tenantId);
  if (hit && Date.now() - hit.at < TTL) return hit.rules;
  const asking = pending.get(tenantId);
  if (asking) return asking;
  const ask = (async () => {
    try {
      const { data } = await getSupabase().schema('public').rpc('access_me', { p_tenant: tenantId });
      const rules: Rule[] = Array.isArray(data?.fields) ? data.fields : [];
      cache.set(tenantId, { at: Date.now(), rules });
      return rules;
    } catch {
      return [];
    } finally {
      pending.delete(tenantId);
    }
  })();
  pending.set(tenantId, ask);
  return ask;
};

// The shell's boot call already carries the rules, so the first screen needn't ask again
export const seedFieldRules = (tenantId: string, rules: unknown) => {
  if (tenantId && Array.isArray(rules)) cache.set(tenantId, { at: Date.now(), rules: rules as Rule[] });
};

export const clearFieldRules = () => cache.clear();

const MASK = '••••';

const apply = (value: any, rules: Map<string, 'hide' | 'mask'>): any => {
  if (Array.isArray(value)) return value.map((item) => apply(item, rules));
  if (value && typeof value === 'object' && !(value instanceof Date)) {
    const out: Record<string, any> = {};
    for (const [key, inner] of Object.entries(value)) {
      const mode = rules.get(key);
      if (mode === 'hide') continue;
      out[key] = mode === 'mask' && inner !== null && inner !== undefined ? MASK : apply(inner, rules);
    }
    return out;
  }
  return value;
};

// Returns the data with hidden fields removed and masked fields replaced. Unchanged when no rule applies.
export async function applyFieldRules<T>(schema: string, tenantId: string, data: T): Promise<T> {
  if (!tenantId || data === null || typeof data !== 'object') return data;
  const rules = await load(tenantId);
  if (!rules.length) return data;
  const modules = modulesOf(schema);
  const active = new Map<string, 'hide' | 'mask'>();
  for (const r of rules) {
    if (!modules.includes(r.module) || r.mode === 'read') continue;
    // hide beats mask when two roles disagree
    if (active.get(r.field) !== 'hide') active.set(r.field, r.mode);
  }
  return active.size ? apply(data, active) : data;
}
