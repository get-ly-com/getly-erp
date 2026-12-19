// Worldwide: companies that took a Legal Entity Identifier. No key. No websites, no industry codes.
import type { Candidate, RegistrySource } from '../types';
import { NOT_A_BUSINESS, day, getJson } from '../util';

async function fetchGleif(countries: string[], since: string, perCountry: number): Promise<Candidate[]> {
  const out: Candidate[] = [];
  for (const cc of countries) {
    const url = `https://api.gleif.org/api/v1/lei-records?filter[entity.legalAddress.country]=${cc}`
      + `&filter[entity.creationDate]=%3E${since}&filter[entity.category]=GENERAL&page[size]=${Math.min(100, perCountry * 2)}`;
    const json: any = await getJson(url, { Accept: 'application/vnd.api+json' });
    for (const r of json?.data || []) {
      const e = r?.attributes?.entity || {};
      const name = String(e?.legalName?.name || '').trim();
      if (!name || NOT_A_BUSINESS.test(name)) continue;
      const city = e?.legalAddress?.city || '';
      out.push({
        source: 'gleif', external_id: `lei:${r.id}`, company: name, country: cc, registered_on: day(e.creationDate), website: '', industry_code: '',
        registry_url: `https://search.gleif.org/#/record/${r.id}`,
        facts: `Registered ${day(e.creationDate)} in ${city ? `${city}, ` : ''}${cc} (GLEIF, LEI ${r.id}, legal form ${e?.legalForm?.id || 'not given'})`
      });
      if (out.filter((c) => c.country === cc).length >= perCountry) break;
    }
  }
  return out;
}

export const gleif: RegistrySource = {
  code: 'gleif', name: 'GLEIF', countries: 'all', listsWebsites: false, industryCodes: 'none',
  fetch: ({ countries, since, max }) => fetchGleif(countries, since, Math.max(3, Math.ceil(max / Math.max(1, countries.length))))
};
