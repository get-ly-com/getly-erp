// Server only. Newly registered companies from free public company registries.
// Each source returns plain registry facts; nothing here calls an AI model.
//   GLEIF        worldwide (companies that took a Legal Entity Identifier), no key
//   Brønnøysund  Norway, every new company, often with its website, no key
//   SEC Form D   United States, companies raising money, no key
//   Companies House  United Kingdom, only when COMPANIES_HOUSE_API_KEY is set (free key)

export type Candidate = {
  source: 'gleif' | 'brreg' | 'prh' | 'sec' | 'ukch';
  external_id: string;
  company: string;
  country: string;          // ISO 3166 alpha-2
  registered_on: string;    // YYYY-MM-DD
  website: string;          // '' when the registry has none
  registry_url: string;
  industry_code: string;    // 'NACE 56.101', 'SIC 47110', or '' when the registry gives none
  facts: string;            // one line of registry facts for the model and the evidence
};

const UA = 'ErpJoy Discovery support@erpjoy.com';
const TIMEOUT = 20000;
// Investment vehicles and shells: never buyers of business software
const NOT_A_BUSINESS = /\b(fund|funds|trust|spv|nominee|nominees|pension|foundation|feeder|master fund|co-?invest|carry|gp\b|l\.?p\.?$|lp\b|limited partnership|holdings? (ltd|limited|llc|inc)\b|investments? (ltd|limited|llc|inc|lp)\b|capital (partners|fund|lp)|reit|securiti[sz]ation|dormant)\b/i;

const NAME_TO_ISO: Record<string, string> = {
  'united arab emirates': 'AE', uae: 'AE', emirates: 'AE', dubai: 'AE', 'saudi arabia': 'SA', ksa: 'SA', saudi: 'SA',
  pakistan: 'PK', finland: 'FI', 'united kingdom': 'GB', uk: 'GB', 'great britain': 'GB', england: 'GB', britain: 'GB',
  'united states': 'US', usa: 'US', us: 'US', norway: 'NO', qatar: 'QA', oman: 'OM', bahrain: 'BH', kuwait: 'KW',
  egypt: 'EG', india: 'IN', ireland: 'IE', germany: 'DE', france: 'FR', netherlands: 'NL', singapore: 'SG',
  canada: 'CA', australia: 'AU', 'south africa': 'ZA', nigeria: 'NG', kenya: 'KE', turkey: 'TR', jordan: 'JO'
};

export const toIso = (raw: string) => {
  const v = raw.trim();
  if (/^[A-Za-z]{2}$/.test(v)) return v.toUpperCase() === 'UK' ? 'GB' : v.toUpperCase();
  return NAME_TO_ISO[v.toLowerCase()] || '';
};

async function getJson(url: string, headers: Record<string, string> = {}) {
  const response = await fetch(url, { headers: { 'User-Agent': UA, Accept: 'application/json', ...headers }, signal: AbortSignal.timeout(TIMEOUT) });
  if (!response.ok) throw new Error(`${new URL(url).hostname} answered ${response.status}`);
  return response.json();
}

const day = (s: unknown) => String(s || '').slice(0, 10);
const site = (s: unknown) => {
  const v = String(s || '').trim();
  if (!v) return '';
  return /^https?:\/\//i.test(v) ? v : `https://${v}`;
};

export async function gleif(countries: string[], since: string, perCountry: number): Promise<Candidate[]> {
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

export async function brreg(since: string, max: number): Promise<Candidate[]> {
  const out: Candidate[] = [];
  // A random first page spreads repeated runs over different new companies
  const first = Math.floor(Math.random() * 4);
  for (let page = first; page < first + 5 && out.length < max; page++) {
    const json: any = await getJson(`https://data.brreg.no/enhetsregisteret/api/enheter?fraRegistreringsdatoEnhetsregisteret=${since}&size=200&page=${page}`);
    for (const e of json?._embedded?.enheter || []) {
      if (!e?.hjemmeside || NOT_A_BUSINESS.test(e?.navn || '')) continue;
      if (!['AS', 'ASA', 'NUF', 'ENK', 'DA', 'ANS'].includes(e?.organisasjonsform?.kode)) continue;
      out.push({
        source: 'brreg', external_id: `no:${e.organisasjonsnummer}`, company: String(e.navn), country: 'NO',
        registered_on: day(e.registreringsdatoEnhetsregisteret), website: site(e.hjemmeside),
        industry_code: e?.naeringskode1?.kode ? `NACE ${e.naeringskode1.kode}` : '',
        registry_url: `https://data.brreg.no/enhetsregisteret/oppslag/enheter/${e.organisasjonsnummer}`,
        facts: `Registered ${day(e.registreringsdatoEnhetsregisteret)} in Norway (Brønnøysund ${e.organisasjonsnummer}), `
          + `${e?.naeringskode1?.beskrivelse || 'activity not given'}${e?.antallAnsatte ? `, ${e.antallAnsatte} staff` : ''}`
      });
      if (out.length >= max) break;
    }
  }
  return out;
}

// Finland (PRH open data, no key): new companies with their TOL industry code (NACE based) and, for some, a website
const FI_SKIP = /^(asunto|kiinteist|as oy|koy )/i;
export async function prh(since: string, max: number): Promise<Candidate[]> {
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

const xmlTag = (xml: string, name: string) => xml.match(new RegExp(`<${name}>\\s*([^<]*?)\\s*</${name}>`, 'i'))?.[1] || '';

export async function secFormD(since: string, max: number): Promise<Candidate[]> {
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

export async function companiesHouse(since: string, max: number): Promise<Candidate[]> {
  const key = process.env.COMPANIES_HOUSE_API_KEY;
  if (!key) return [];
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

// Pull from every registry that covers the chosen countries; one failing registry never stops the others.
export async function newlyRegistered(countries: string[], since: string, max: number) {
  const per = Math.max(3, Math.ceil(max / Math.max(1, countries.length)));
  const jobs: [string, Promise<Candidate[]>][] = [['GLEIF', gleif(countries, since, per)]];
  // Registries that list websites cost a tenth as much per company, so they get the larger share
  const rich = Math.max(per, Math.ceil(max / 2));
  if (countries.includes('NO')) jobs.push(['Norway register', brreg(since, rich)]);
  if (countries.includes('FI')) jobs.push(['Finland register', prh(since, rich)]);
  if (countries.includes('US')) jobs.push(['SEC Form D', secFormD(since, per)]);
  if (countries.includes('GB')) jobs.push(['Companies House', companiesHouse(since, per)]);
  const settled = await Promise.allSettled(jobs.map(([, p]) => p));
  const found: Candidate[] = [];
  const notes: string[] = [];
  settled.forEach((r, i) => {
    if (r.status === 'fulfilled') { found.push(...r.value); notes.push(`${jobs[i][0]}: ${r.value.length}`); }
    else notes.push(`${jobs[i][0]}: unavailable`);
  });
  if (countries.includes('GB') && !process.env.COMPANIES_HOUSE_API_KEY) notes.push('Companies House: add a free key to include all new UK companies');
  // Companies with a known website first: they need no web search, so they cost about a tenth as much
  const seen = new Set<string>();
  const unique = found.filter((c) => { const k = c.company.toLowerCase().replace(/[^a-z0-9]/g, ''); if (seen.has(k)) return false; seen.add(k); return true; });
  unique.sort((a, b) => Number(!!b.website) - Number(!!a.website) || b.registered_on.localeCompare(a.registered_on));
  return { candidates: unique, notes };
}
