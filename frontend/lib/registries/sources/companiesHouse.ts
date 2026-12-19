// United Kingdom: every new company with its SIC codes. Needs a free API key.
import type { Candidate, RegistrySource } from '../types';
import { NOT_A_BUSINESS, day, getJson } from '../util';

async function fetchCh(since: string, max: number, key: string): Promise<Candidate[]> {
  const auth = `Basic ${Buffer.from(`${key}:`).toString('base64')}`;
  const json: any = await getJson(`https://api.company-information.service.gov.uk/advanced-search/companies?incorporated_from=${since}&company_status=active&size=${Math.min(500, max * 4)}`, { Authorization: auth });
  const out: Candidate[] = [];
  for (const c of json?.items || []) {
    const sic: string[] = c?.sic_codes || [];
    if (!c?.company_name || NOT_A_BUSINESS.test(c.company_name) || sic.includes('99999') || sic.some((x) => /^64(20|30)/.test(x))) continue;
    out.push({
      source: 'ukch', external_id: `gb:${c.company_number}`, company: c.company_name, country: 'GB', registered_on: day(c.date_of_creation), website: '', industry_code: sic[0] ? `SIC ${sic[0]}` : '',
      registry_url: `https://find-and-update.company-information.service.gov.uk/company/${c.company_number}`,
      facts: `Incorporated ${day(c.date_of_creation)} in the UK (Companies House ${c.company_number}, SIC ${sic.join(', ') || 'not given'}, ${c?.registered_office_address?.locality || ''})`
    });
    if (out.length >= max) break;
  }
  return out;
}

export const companiesHouse: RegistrySource = {
  code: 'ukch', name: 'Companies House', countries: ['GB'], keyEnv: 'COMPANIES_HOUSE_API_KEY', listsWebsites: false, industryCodes: 'UK SIC',
  fetch: ({ since, max, key }) => fetchCh(since, max, key || '')
};
