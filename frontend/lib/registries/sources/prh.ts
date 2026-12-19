// Finland (PRH open data): new companies with TOL (NACE based) code and, for some, a website. No key.
import type { Candidate, RegistrySource } from '../types';
import { NOT_A_BUSINESS, day, getJson, site } from '../util';

const FI_SKIP = /^(asunto|kiinteist|as oy|koy )/i;
async function fetchPrh(since: string, max: number): Promise<Candidate[]> {
  const out: Candidate[] = [];
  const first = 1 + Math.floor(Math.random() * 15);
  for (let page = first; page < first + 12 && out.length < max; page++) {
    const json: any = await getJson(`https://avoindata.prh.fi/opendata-ytj-api/v3/companies?registrationDateStart=${since}&page=${page}`);
    const rows: any[] = json?.companies || [];
    if (!rows.length) break;
    for (const c of rows) {
      const name = String(c?.names?.[0]?.name || '').trim();
      const url = String(c?.website?.url || '').trim();
      if (!name || !url || FI_SKIP.test(name) || NOT_A_BUSINESS.test(name)) continue;
      const line = c?.mainBusinessLine || {};
      const what = (line.descriptions || []).find((d: any) => d.languageCode === '3')?.description || '';
      const id = c?.businessId?.value;
      const registered = day(c?.businessId?.registrationDate || c?.registrationDate);
      if (!registered || registered < since) continue; // the API's date filter also matches later changes to old companies
      out.push({
        source: 'prh', external_id: `fi:${id}`, company: name, country: 'FI', registered_on: registered, website: site(url),
        industry_code: line.type ? `NACE ${line.type}` : '',
        registry_url: `https://tietopalvelu.ytj.fi/yritys/${id}`,
        facts: `Registered ${registered} in Finland (business ID ${id}), ${what || 'activity not given'}`
      });
      if (out.length >= max) break;
    }
  }
  return out;
}

export const prh: RegistrySource = {
  code: 'prh', name: 'Finland register', countries: ['FI'], listsWebsites: true, industryCodes: 'NACE',
  fetch: ({ since, max }) => fetchPrh(since, max)
};
