// France (BODACC): official notices of new businesses, with what they do in words. No key.
import type { Candidate, RegistrySource } from '../types';
import { NOT_A_BUSINESS, day, getJson } from '../util';

const parse = (v: unknown) => { try { return typeof v === 'string' ? JSON.parse(v) : v || {}; } catch { return {}; } };

async function fetchBodacc(since: string, max: number): Promise<Candidate[]> {
  const where = `familleavis='creation' and dateparution>='${since}'`;
  const offset = Math.floor(Math.random() * 20) * max;
  const json: any = await getJson(`https://bodacc-datadila.opendatasoft.com/api/explore/v2.1/catalog/datasets/annonces-commerciales/records?where=${encodeURIComponent(where)}&order_by=dateparution desc&limit=${Math.min(100, max * 2)}&offset=${offset}`);
  const out: Candidate[] = [];
  for (const r of json?.results || []) {
    const person = parse(r.listepersonnes)?.personne || {};
    if (person.typePersonne && person.typePersonne !== 'pm') continue; // companies, not individuals
    if (/civile immobili|holding/i.test(String(person.formeJuridique || '') + ' ' + String(person.denomination || ''))) continue; // property and holding vehicles
    const name = String(person.denomination || r.commercant || '').trim();
    if (!name || NOT_A_BUSINESS.test(name)) continue;
    const activity = String(parse(r.listeetablissements)?.etablissement?.activite || '').slice(0, 200);
    const siren = String((r.registre || [])[0] || '').replace(/\s/g, '');
    out.push({
      source: 'bodacc', external_id: `fr:${siren || r.id}`, company: name, country: 'FR', registered_on: day(r.dateparution), website: '', industry_code: '',
      registry_url: siren ? `https://annuaire-entreprises.data.gouv.fr/entreprise/${siren}` : 'https://www.bodacc.fr/',
      facts: `New company published ${day(r.dateparution)} in France (BODACC, ${person.formeJuridique || 'company'}, ${r.ville || ''}${activity ? `, activity: ${activity}` : ''})`
    });
    if (out.length >= max) break;
  }
  return out;
}

export const bodaccFrance: RegistrySource = {
  code: 'bodacc', name: 'France BODACC', countries: ['FR'], listsWebsites: false, industryCodes: 'none (activity in words)',
  fetch: ({ since, max }) => fetchBodacc(since, max)
};
