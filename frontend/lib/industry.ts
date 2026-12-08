import { useEffect, useState } from 'react';
import { rpc } from './db';
import { store } from './ui';

// The company's industry (migration 170): the words it uses, the numbers that matter to it,
// its go-live checklist and what it still needs that GET-LY doesn't do yet.
// Kept on this device so the app speaks the company's language from the first paint.

export type Words = { customer: string; customers: string; item: string; items: string; order: string; project: string };
export type Step = { step: number; title: string; done: boolean; href?: string | null; auto?: boolean; manual?: boolean };

export type IndustryKpi = {
  label: string; measure?: string | null; tracked: boolean; value: number | null; unit: 'money' | 'percent' | 'count' | 'days' | 'hours' | 'minutes' | 'number' | null;
  period: string | null; description: string | null; higher_is_better: boolean | null; note: string | null;
};

export const industryKpis = () => rpc<IndustryKpi[]>('core', 'industry_kpis');

// The company's own targets for those numbers, and each value from about a month ago (migration 1604).
export type KpiGoals = { can_edit: boolean; goals: Record<string, number>; month_ago: Record<string, number> };
export const industryKpiGoals = () => rpc<KpiGoals>('core', 'industry_kpi_goals_list');
export const setIndustryKpiGoal = (measure: string, target: number | null) =>
  rpc('core', 'set_industry_kpi_goal', { p_measure: measure, p_target: target });
export type MyIndustry = {
  code: string | null; name?: string; sector?: string; vocabulary?: Words; kpis?: string[]; roles?: string[];
  modules?: string[]; coming?: string[]; hidden?: boolean; checklist?: Step[];
  pack_name?: string; template?: string | null; practices?: string[];
};

export const DEFAULT_WORDS: Words = { customer: 'Customer', customers: 'Customers', item: 'Item', items: 'Items', order: 'Order', project: 'Project' };

const key = (tenant: string) => `getly.industry.v1:${tenant}`;
const listeners = new Set<(v: MyIndustry) => void>();

export function setIndustryCache(tenant: string, value: MyIndustry) {
  store.set(key(tenant), value);
  listeners.forEach((l) => l(value));
}

export function useIndustry(tenant: string) {
  const [industry, setIndustry] = useState<MyIndustry | null>(null);
  useEffect(() => {
    if (!tenant) return;
    const cached = store.get<MyIndustry | null>(key(tenant), null);
    if (cached) setIndustry(cached);
    let live = true;
    rpc<MyIndustry>('core', 'my_industry')
      .then((v) => { if (live) setIndustryCache(tenant, v); })
      .catch(() => null);
    const l = (v: MyIndustry) => { if (live) setIndustry(v); };
    listeners.add(l);
    return () => { live = false; listeners.delete(l); };
  }, [tenant]);
  return industry;
}

export function wordsOf(industry: MyIndustry | null | undefined): Words {
  return { ...DEFAULT_WORDS, ...(industry?.vocabulary || {}) };
}

// Words.project (and 'order', 'kpi' labels, etc.) has no plural counterpart like customer/item do,
// because the pack data only supplies the singular (Job, Property, Class, Programme...). Regular
// English pluralization, for the few words that need more than a trailing 's' (Property, Class, Batch).
export function pluralize(word: string): string {
  if (/[sxz]$|[cs]h$/i.test(word)) return `${word}es`;
  if (/[^aeiou]y$/i.test(word)) return `${word.slice(0, -1)}ies`;
  return `${word}s`;
}

export type CatalogIndustry = {
  code: string; name: string; sector: string; summary: string; readiness: 'ready' | 'core_ready';
  coming: string[]; modules: string[]; customers: string | null;
};
export type Catalog = { industries: CatalogIndustry[]; countries: number; industry_count: number; combinations: number };

export const industryCatalog = () => rpc<Catalog>('core', 'industry_catalog', {}, false);
