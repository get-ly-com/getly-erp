import { getSupabase } from './supabase';

// Country and industry packs (migration 116). The full pack JSON lives in reference
// tables every signed-in user can read; the format is data/country-packs/SCHEMA.md.

export type CountryRow = { country: string; name: string; status: 'starter' | 'verified'; verified_by: string | null; version: number; currency: string | null };
export type IndustryRow = { code: string; name: string; summary: string | null; version: number };
export type Installed = { kind: 'country' | 'industry'; code: string; version: number; installed_at: string; result: Record<string, any> };
export type CheckItem = { key: string; title: string; href: string; done: boolean };
export type Overview = {
  company: { name: string; base_currency: string | null } | null;
  countries: CountryRow[];
  industries: IndustryRow[];
  installed: Installed[];
  checklist: CheckItem[];
};

export type CountryPack = {
  country: string; name: string; status: string; verified_by: string | null;
  locale?: { currency?: string | null; languages?: string[]; date_format?: string | null; fiscal_year_start?: string | null; timezone?: string | null };
  gaap?: { framework?: string | null; ifrs_status?: string | null; local_book_needed?: boolean | null };
  coa?: { code: string; name: string; type: string; ifrs_code: string }[];
  taxes?: { code: string; name: string; kind: string; rates: { category: string; rate: number | null; from?: string | null }[];
    registration_threshold?: number | null; filing_frequency?: string | null }[];
  withholding?: { service: string; rate: number | null; note?: string | null }[];
  corporate_tax?: { rate: number | null; threshold?: number | null; note?: string | null };
  einvoicing?: { mandate?: string | null; system?: string | null; from?: string | null; format?: string | null };
  invoice_requirements?: string[];
  payroll?: { social_security?: { name: string; employer_pct: number | null; employee_pct: number | null }[]; end_of_service?: string | null; income_tax?: string | null };
  holidays?: { date: string; name: string }[];
  sources?: string[];
  verify_notes?: string[];
};

export type IndustryPack = {
  summary?: string;
  modules?: string[];
  accounts?: { code: string; name: string; type: string }[];
  workflows?: string[];
  workflow_links?: { title: string; href: string }[];
  kpis?: string[];
  items?: { sku: string; name: string; price?: number; unit?: string }[];
  sector?: string;
  vocabulary?: { customer: string; customers: string; item: string; items: string; order: string; project: string };
  roles?: string[];
  coming?: string[];
  readiness?: 'ready' | 'core_ready';
};

export async function countryPack(country: string): Promise<CountryPack | null> {
  const { data, error } = await getSupabase().schema('accounting').from('country_packs').select('pack').eq('country', country).maybeSingle();
  if (error) throw new Error(error.message);
  return (data?.pack as CountryPack) || null;
}

export async function industryPack(code: string): Promise<IndustryPack | null> {
  const { data, error } = await getSupabase().schema('accounting').from('industry_packs').select('pack').eq('code', code).maybeSingle();
  if (error) throw new Error(error.message);
  return (data?.pack as IndustryPack) || null;
}

export const pct = (n: number | null | undefined) => (n === null || n === undefined ? 'Not known' : `${Number(n)}%`);
