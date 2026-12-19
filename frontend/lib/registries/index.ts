// Server only. Newly registered companies from public company registers, one module per register in ./sources.
// Nothing here calls an AI model. To add a country: add a source file and list it in SOURCES.
import type { Candidate, RegistrySource } from './types';
import { gleif } from './sources/gleif';
import { brreg } from './sources/brreg';
import { prh } from './sources/prh';
import { secFormD } from './sources/secFormD';
import { companiesHouse } from './sources/companiesHouse';
import { croIreland } from './sources/croIreland';
import { urLatvia } from './sources/urLatvia';
import { ruesColombia } from './sources/ruesColombia';
import { bodaccFrance } from './sources/bodaccFrance';
import { shabSwitzerland } from './sources/shabSwitzerland';

export type { Candidate, RegistrySource } from './types';
export { toIso } from './util';

export const SOURCES: RegistrySource[] = [
  gleif, brreg, prh, secFormD, companiesHouse, croIreland, urLatvia, ruesColombia, bodaccFrance, shabSwitzerland
];

const covers = (s: RegistrySource, countries: string[]) => (s.countries === 'all' ? countries : countries.filter((c) => (s.countries as string[]).includes(c)));

// Which registers a set of countries can use, for screens and notes
export function registryCatalogue(countries?: string[]) {
  return SOURCES.map((s) => ({
    code: s.code, name: s.name, countries: s.countries, listsWebsites: s.listsWebsites, industryCodes: s.industryCodes,
    needsKey: !!s.keyEnv, keySet: !s.keyEnv || !!process.env[s.keyEnv],
    usable: !countries || covers(s, countries).length > 0
  }));
}

// Pull from every register that covers the chosen countries; one failing register never stops the others.
export async function newlyRegistered(countries: string[], since: string, max: number) {
  const per = Math.max(3, Math.ceil(max / Math.max(1, countries.length)));
  // Registers that list websites cost a tenth as much per company, so they get the larger share
  const rich = Math.max(per, Math.ceil(max / 2));
  const notes: string[] = [];
  const jobs: [string, Promise<Candidate[]>][] = [];
  for (const s of SOURCES) {
    const mine = covers(s, countries);
    if (!mine.length) continue;
    const key = s.keyEnv ? process.env[s.keyEnv] : undefined;
    if (s.keyEnv && !key) { notes.push(`${s.name}: add a free key to include it`); continue; }
    const budget = s.countries === 'all' ? max : s.listsWebsites ? rich : per;
    jobs.push([s.name, s.fetch({ countries: mine, since, max: budget, key })]);
  }
  const settled = await Promise.allSettled(jobs.map(([, p]) => p));
  const found: Candidate[] = [];
  settled.forEach((r, i) => {
    if (r.status === 'fulfilled') { found.push(...r.value); notes.unshift(`${jobs[i][0]}: ${r.value.length}`); }
    else notes.unshift(`${jobs[i][0]}: unavailable`);
  });
  const seen = new Set<string>();
  const unique = found.filter((c) => { const k = c.company.toLowerCase().replace(/[^a-z0-9]/g, ''); if (seen.has(k)) return false; seen.add(k); return true; });
  // Take turns across registers so every country is checked each run; within a register, known websites and newest first
  const bySource = new Map<string, Candidate[]>();
  for (const c of unique) bySource.set(c.source, [...(bySource.get(c.source) || []), c]);
  const queues = Array.from(bySource.values()).map((q) => [...q].sort((a, b) => Number(!!b.website) - Number(!!a.website) || b.registered_on.localeCompare(a.registered_on)));
  const candidates: Candidate[] = [];
  for (let i = 0; queues.some((q) => i < q.length); i++) for (const q of queues) if (i < q.length) candidates.push(q[i]);
  return { candidates, notes };
}
