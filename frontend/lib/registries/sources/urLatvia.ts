// Latvia (Enterprise Register open data): every new company with its address. No key. No industry codes.
import type { Candidate, RegistrySource } from '../types';
import { NOT_A_BUSINESS, ckanSql, day } from '../util';

const TABLE = '25e80bf3-f107-4ab4-89ef-251b5b9374e9';

async function fetchUr(since: string, max: number): Promise<Candidate[]> {
  // Commercial register only (SIA, AS, IK ...), not associations or foundations
  const rows = await ckanSql('https://data.gov.lv/dati', `SELECT regcode, name, type, registered, address FROM "${TABLE}" WHERE registered >= '${since}' AND regtype = 'K' AND terminated IS NULL ORDER BY registered DESC LIMIT ${max * 2}`);
  const out: Candidate[] = [];
  for (const r of rows) {
    const name = String(r.name || '').trim();
    if (!name || NOT_A_BUSINESS.test(name)) continue;
    out.push({
      source: 'ur', external_id: `lv:${r.regcode}`, company: name, country: 'LV', registered_on: day(r.registered), website: '', industry_code: '',
      registry_url: `https://info.ur.gov.lv/#/legal-entity/${r.regcode}`,
      facts: `Registered ${day(r.registered)} in Latvia (Enterprise Register ${r.regcode}, ${r.type || 'company'}${r.address ? `, ${r.address}` : ''})`
    });
    if (out.length >= max) break;
  }
  return out;
}

export const urLatvia: RegistrySource = {
  code: 'ur', name: 'Latvia register', countries: ['LV'], listsWebsites: false, industryCodes: 'none',
  fetch: ({ since, max }) => fetchUr(since, max)
};
