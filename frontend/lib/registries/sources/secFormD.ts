// United States: SEC Form D filings (companies raising money). No key. No websites.
import type { Candidate, RegistrySource } from '../types';
import { NOT_A_BUSINESS, TIMEOUT, UA, day, getJson } from '../util';

const xmlTag = (xml: string, name: string) => xml.match(new RegExp(`<${name}>\\s*([^<]*?)\\s*</${name}>`, 'i'))?.[1] || '';

async function fetchSec(since: string, max: number): Promise<Candidate[]> {
  const today = new Date().toISOString().slice(0, 10);
  const json: any = await getJson(`https://efts.sec.gov/LATEST/search-index?forms=D&dateRange=custom&startdt=${since}&enddt=${today}`);
  const hits: any[] = (json?.hits?.hits || []).slice(0, max * 3);
  const out: Candidate[] = [];
  for (const h of hits) {
    if (out.length >= max) break;
    const s = h?._source || {};
    const cik = String((s.ciks || [])[0] || '').replace(/^0+/, '');
    const adsh = String(s.adsh || h._id?.split(':')[0] || '').replace(/-/g, '');
    const name = String((s.display_names || [])[0] || '').replace(/\s*\(CIK.*$/, '').trim();
    if (!cik || !adsh || !name || NOT_A_BUSINESS.test(name)) continue;
    let xml = '';
    try {
      const r = await fetch(`https://www.sec.gov/Archives/edgar/data/${cik}/${adsh}/primary_doc.xml`, { headers: { 'User-Agent': UA }, signal: AbortSignal.timeout(TIMEOUT) });
      if (r.ok) xml = await r.text();
    } catch { continue; }
    const industry = xmlTag(xml, 'industryGroupType');
    if (!xml || /pooled investment fund|REITS|other real estate/i.test(industry)) continue;
    const young = /<withinFiveYears>\s*true/i.test(xml) || Number(xmlTag(xml, 'value')) >= new Date().getFullYear() - 2;
    if (!young) continue;
    const sold = xmlTag(xml, 'totalAmountSold');
    out.push({
      source: 'sec', external_id: `sec:${adsh}`, company: name, country: 'US', registered_on: day(s.file_date), website: '', industry_code: '',
      registry_url: `https://www.sec.gov/cgi-bin/browse-edgar?action=getcompany&CIK=${cik}&type=D`,
      facts: `Filed SEC Form D on ${day(s.file_date)} (${industry || 'industry not given'}${sold && sold !== '0' ? `, raised $${Number(sold).toLocaleString('en-US')}` : ''}), `
        + `${xmlTag(xml, 'stateOrCountryDescription') || xmlTag(xml, 'stateOrCountry') || 'US'}`
    });
  }
  return out;
}

export const secFormD: RegistrySource = {
  code: 'sec', name: 'SEC Form D', countries: ['US'], listsWebsites: false, industryCodes: 'SEC industry group',
  fetch: ({ since, max }) => fetchSec(since, max)
};
