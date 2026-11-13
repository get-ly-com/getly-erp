// The company profile the Setup Assistant saved (migration 178): website research, competitors,
// where-you-can-win moves and the modules the company chose to start with. Read by the sidebar,
// Today and Setup > Company profile. Cached per company for the page's life.
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { store } from '@/lib/ui';

export type Competitor = { name: string; domain: string; why: string; strength: string; weakness: string };
export type CompanyProfile = {
  website: string;
  profile: { name?: string; summary?: string; industry?: string; country?: string; city?: string; offerings?: string[]; customers?: string; business_model?: string; size_hint?: string; currency?: string; channels?: string[] };
  competitors: Competitor[];
  edge: { position?: string; gaps?: string[]; moves?: string[]; erp_focus?: string[] };
  sources: { title: string; url: string }[];
  modules: string[];
  team_size: string;
  updated_at?: string;
};

export const FOCUS_KEY = 'getly.focus-modules';
const cache = new Map<string, Promise<CompanyProfile | null>>();
const listeners = new Set<() => void>();

export const loadProfile = (tenant: string, fresh = false) => {
  if (fresh || !cache.has(tenant)) {
    cache.set(tenant, rpc<CompanyProfile | null>('accounting', 'company_profile', { p_tenant: tenant }).catch(() => null));
  }
  return cache.get(tenant)!;
};

export const saveProfile = async (tenant: string, data: Partial<CompanyProfile>) => {
  await rpc('accounting', 'save_company_profile', { p_tenant: tenant, p_data: data });
  if (data.modules) setFocusModules(tenant, data.modules);
  await loadProfile(tenant, true);
  listeners.forEach((fn) => fn());
};

// A profile counts as researched once it has a summary or competitors
export const hasResearch = (p: CompanyProfile | null) => !!(p && (p.profile?.summary || p.competitors?.length));

export function useCompanyProfile(tenant?: string) {
  const [state, setState] = useState<{ profile: CompanyProfile | null; loading: boolean }>({ profile: null, loading: true });
  const [tick, setTick] = useState(0);
  useEffect(() => {
    const fn = () => setTick((n) => n + 1);
    listeners.add(fn);
    return () => { listeners.delete(fn); };
  }, []);
  useEffect(() => {
    if (!tenant) return;
    let live = true;
    loadProfile(tenant).then((profile) => live && setState({ profile, loading: false }));
    return () => { live = false; };
  }, [tenant, tick]);
  return { ...state, reload: () => tenant && loadProfile(tenant, true).then(() => listeners.forEach((fn) => fn())) };
}

// The modules a company chose. This browser's choice first, then what the company saved.
export function useFocusModules(tenant?: string) {
  const { profile } = useCompanyProfile(tenant);
  const [local, setLocal] = useState<string[] | null>(null);
  useEffect(() => {
    if (!tenant) return;
    setLocal(store.get<string[] | null>(`${FOCUS_KEY}:${tenant}`, null) || store.get<string[] | null>(FOCUS_KEY, null));
  }, [tenant, profile]);
  const chosen = local?.length ? local : profile?.modules || [];
  return chosen;
}

export const setFocusModules = (tenant: string, modules: string[]) => {
  store.set(`${FOCUS_KEY}:${tenant}`, modules);
  store.set(FOCUS_KEY, modules);
};

// Ticks on the "where you can win" moves, per company, kept in this browser
export const movesKey = (tenant: string) => `getly.edge-moves:${tenant}`;
export const promptKey = (tenant: string) => `getly.research-prompt-hidden:${tenant}`;
