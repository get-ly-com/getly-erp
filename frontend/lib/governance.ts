// Shapes of what the Governance database functions return (grc schema)
import type { Person } from '@/components/GovKit';

export type Framework = { id: string; name: string; library_key: string | null; items: number; applicable: number; met: number; partial: number; gaps: number; pct: number; target_date: string | null; about: string; source_url: string | null; publisher: string | null };
export type Item = { id: string; framework_id: string; ref: string; section: string; title: string; applicable: boolean; note: string; controls: string[] };
export type Control = {
  id: string; ref: number; title: string; description: string; owner_id: string | null; owner: string | null; frequency: string; auto_check: string | null;
  status: string; last_tested_on: string | null; last_result: string | null; state: string; auto: { pass: boolean; summary: string; detail: any } | null;
  evidence_current: number; evidence_expired: number; next_test_on: string | null; items: string[];
};
export type ComplianceData = {
  library: { key: string; name: string; publisher: string; about: string; source_url: string; items: number; adopted: boolean }[];
  frameworks: Framework[]; items: Item[]; controls: Control[];
  due: { id: string; control_id: string; ref: number; control: string; title: string; review_by: string }[];
  people: Person[]; checks: { key: string; name: string }[];
};


export type GovEntity = {
  id: string; name: string; legal_form: string; country: string; registration_no: string; tax_id: string; incorporated_on: string | null; address: string;
  year_end: string; parent_id: string | null; parent: string | null; status: string; notes: string;
  officers: { id: string; name: string; role: string; email: string; appointed_on: string | null; ceased_on: string | null; current: boolean }[];
  shareholders: { id: string; holder: string; holder_entity_id: string | null; share_class: string; shares: number; since: string | null; pct: number }[];
};
export type GovBoard = {
  id: string; name: string; kind: string; purpose: string; quorum: number; entity_id: string | null; entity: string | null;
  members: { id: string; name: string; role: string }[]; next_meeting: string | null;
};
export type GovMeeting = {
  id: string; board_id: string; board: string; title: string; starts_at: string; location: string; status: string; minutes_done: boolean;
  minutes_approved_on: string | null; agenda: number; resolutions: number; actions_open: number;
};
export type KeyDate = {
  id: string; entity_id: string | null; entity: string | null; title: string; kind: string; due_on: string; repeats: string; remind_days: number;
  owner_id: string | null; owner: string | null; done_on: string | null; note: string;
};
export type Gov = {
  entities: GovEntity[]; boards: GovBoard[]; meetings: GovMeeting[];
  actions: { id: string; meeting_id: string; meeting: string; title: string; owner: string; due_on: string | null }[];
  dates: KeyDate[]; people: Person[];
};

export const COUNTRIES: [string, string][] = [
  ['US', 'United States'], ['GB', 'United Kingdom'], ['SA', 'Saudi Arabia'], ['AE', 'United Arab Emirates'], ['CA', 'Canada'], ['IE', 'Ireland'],
  ['DE', 'Germany'], ['FR', 'France'], ['NL', 'Netherlands'], ['ES', 'Spain'], ['IT', 'Italy'], ['AU', 'Australia'], ['NZ', 'New Zealand'],
  ['SG', 'Singapore'], ['IN', 'India'], ['PK', 'Pakistan'], ['EG', 'Egypt'], ['QA', 'Qatar'], ['KW', 'Kuwait'], ['BH', 'Bahrain'], ['OM', 'Oman'],
  ['ZA', 'South Africa'], ['NG', 'Nigeria'], ['KE', 'Kenya'], ['BR', 'Brazil'], ['MX', 'Mexico'], ['JP', 'Japan'], ['HK', 'Hong Kong'], ['CH', 'Switzerland'], ['SE', 'Sweden']
];
export const countryName = (c: string) => COUNTRIES.find(([k]) => k === c)?.[1] || c;
