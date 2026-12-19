// Norway (Brønnøysund): every new company, often with its website and NACE code. No key.
import type { Candidate, RegistrySource } from '../types';
import { NOT_A_BUSINESS, day, getJson, site } from '../util';

async function fetchBrreg(since: string, max: number): Promise<Candidate[]> {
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

export const brreg: RegistrySource = {
  code: 'brreg', name: 'Norway register', countries: ['NO'], listsWebsites: true, industryCodes: 'NACE',
  fetch: ({ since, max }) => fetchBrreg(since, max)
};
