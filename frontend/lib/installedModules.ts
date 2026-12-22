import { useEffect, useState } from 'react';
import { getSupabase } from './supabase';
import { productFor, type NavProduct } from './nav';

// Which modules a company has switched on (core.my_modules: its own switches, else its industry pack).
// Modules that are off leave the menu and search, and their pages say so. A company with no industry
// and no switches sees everything, and if the lookup fails everything shows rather than nothing.

export type ModuleState = {
  mode: 'all' | 'tailored';
  source: string;
  modules: string[];
  hidden: string[];
  pack: string | null;
  recommended: string[] | null;
  locked: string[];
  plan?: string;
  modules_limit?: number | null;
  plan_free?: string[];
  // Business modules a free company has set up but can't use now: kept, but locked until it upgrades
  plan_locked?: string[];
  // Free plan (8780): what it may use now, the module that is free for good, the picks still to choose,
  // each module on trial, the ones it asked ErpJoy for, and how it asked to be contacted
  allowed?: string[] | null;
  free_modules?: string[];
  trial_picks_left?: number;
  trial_modules?: { key: string; ends_at: string; active: boolean; days_left: number }[];
  requested?: string[];
  contact?: { channel: 'whatsapp' | 'call' | 'sms' | 'email'; phone: string | null } | null;
  trial?: { started_at: string; ends_at: string; active: boolean; days_left: number } | null;
};

const cache = new Map<string, ModuleState | null>();
const listeners = new Set<(tenantId: string) => void>();
// The command palette has no company of its own, so it reads the one the shell loaded last
let latest: ModuleState | null = null;

export const latestModules = () => latest;

export function setModuleState(tenantId: string, state: ModuleState | null) {
  cache.set(tenantId, state);
  latest = state;
  listeners.forEach((fn) => fn(tenantId));
}

export async function loadModules(tenantId: string): Promise<ModuleState | null> {
  const { data, error } = await getSupabase().schema('core').rpc('my_modules', { p_tenant: tenantId });
  const state = !error && data && Array.isArray(data.hidden) ? (data as ModuleState) : null;
  setModuleState(tenantId, state);
  return state;
}

export function useModuleState(tenantId: string): ModuleState | null {
  const [state, setState] = useState<ModuleState | null>(cache.get(tenantId) ?? null);
  useEffect(() => {
    const onChange = (id: string) => { if (id === tenantId) setState(cache.get(id) ?? null); };
    listeners.add(onChange);
    if (cache.has(tenantId)) { latest = cache.get(tenantId) ?? null; setState(latest); }
    else loadModules(tenantId).catch(() => setModuleState(tenantId, null));
    return () => { listeners.delete(onChange); };
  }, [tenantId]);
  return state;
}

// The module a menu item belongs to. Shortcut items (POS, Tax...) follow the module whose page they open.
export const moduleKeyOf = (product: Pick<NavProduct, 'key' | 'path' | 'alias' | 'within'>): string | undefined =>
  product.within || (product.alias ? productFor(product.path)?.key : product.key);

export { fitsIndustry } from './moduleFit';

export function isOn(key: string | undefined, state: ModuleState | null): boolean {
  if (!key || !state || state.mode === 'all') return true;
  return !state.hidden.includes(key);
}

export const isProductOn = (product: Pick<NavProduct, 'key' | 'path' | 'alias' | 'within'>, state: ModuleState | null) =>
  isOn(moduleKeyOf(product), state);

// Every company gets these (core.base_modules, migration 4500): no need to recommend or list them
export const BASICS = new Set(['access', 'analytics', 'assistant', 'backups', 'countries', 'discuss', 'docs', 'import', 'industries', 'integrations', 'mobile', 'morning', 'security', 'setup', 'team', 'templates', 'today']);

// Free plan, Odoo-style: business modules that are off still show in the menu with a lock, and
// their page opens as a greyed preview with a way to unlock it (use a trial pick, ask for a trial, or upgrade).
export const onFreePlan = (state: ModuleState | null): boolean => state?.plan === 'free';

export function isPlanLocked(key: string | undefined, state: ModuleState | null): boolean {
  if (!key || !state || !onFreePlan(state) || state.mode === 'all') return false;
  if (!state.hidden.includes(key)) return false;
  const free = new Set([...(state.plan_free || BASICS), ...state.locked]);
  return !free.has(key);
}

export const isProductPlanLocked = (product: Pick<NavProduct, 'key' | 'path' | 'alias' | 'within'>, state: ModuleState | null) =>
  isPlanLocked(moduleKeyOf(product), state);
