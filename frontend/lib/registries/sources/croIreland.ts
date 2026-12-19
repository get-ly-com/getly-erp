// Ireland (CRO open data): every new company with its NACE code and address, refreshed daily. No key.
import type { Candidate, RegistrySource } from '../types';
import { NOT_A_BUSINESS, ckanSql, day } from '../util';

const TABLE = '3fef41bc-b8f4-4b10-8434-ce51c29b1bba';

async function fetchCro(since: string, max: number): Promise<Candidate[]> {
  const offset = Math.floor(Math.random() * 10) * max; // spreads repeated runs over different companies
  const rows = await ckanSql('https://opendata.cro.ie', `SELECT company_num, company_name, company_type, company_reg_date, company_address_1, company_address_2, company_address_3, nace_v2_code FROM "${TABLE}" WHERE company_reg_date >= '${since}' AND company_status_code = '1151' ORDER BY company_reg_date DESC LIMIT ${max * 2} OFFSET ${offset}`);
  const out: Candidate[] = [];
  for (const r of rows) {
    const name = String(r.company_name || '').trim();
    if (!name || NOT_A_BUSINESS.test(name)) continue;
    const place = [r.company_address_2, r.company_address_3].filter(Boolean).join(', ');
    out.push({
      source: 'cro', external_id: `ie:${r.company_num}`, company: name, country: 'IE', registered_on: day(r.company_reg_date), website: '',
      industry_code: r.nace_v2_code ? `NACE ${r.nace_v2_code}` : '',
      registry_url: `https://core.cro.ie/company/${r.company_num}`,
      facts: `Registered ${day(r.company_reg_date)} in Ireland (CRO ${r.company_num}, ${r.company_type || 'company'}${r.nace_v2_code ? `, NACE ${r.nace_v2_code}` : ''}${place ? `, ${place}` : ''})`
    });
    if (out.length >= max) break;
  }
  return out;
}

export const croIreland: RegistrySource = {
  code: 'cro', name: 'Ireland register', countries: ['IE'], listsWebsites: false, industryCodes: 'NACE',
  fetch: ({ since, max }) => fetchCro(since, max)
};
