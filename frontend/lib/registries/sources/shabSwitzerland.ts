// Switzerland (SOGC/SHAB): official notices of new commercial register entries. No key.
import type { Candidate, RegistrySource } from '../types';
import { NOT_A_BUSINESS, day, getJson } from '../util';

async function fetchShab(since: string, max: number): Promise<Candidate[]> {
  const today = new Date().toISOString().slice(0, 10);
  const page = Math.floor(Math.random() * 5);
  const json: any = await getJson(`https://www.amtsblattportal.ch/api/v1/publications?publicationStates=PUBLISHED&subRubrics=HR01&publicationDate.start=${since}&publicationDate.end=${today}&pageRequest.size=${Math.min(100, max * 2)}&pageRequest.page=${page}`);
  const out: Candidate[] = [];
  for (const p of json?.content || []) {
    const m = p?.meta || {};
    // Title reads "New entries <name>, <town>"
    const title = String(m?.title?.en || m?.title?.de || '').replace(/^(New entries|Neueintragung)\s*/i, '').trim();
    const cut = title.lastIndexOf(',');
    const name = (cut > 0 ? title.slice(0, cut) : title).trim();
    const town = cut > 0 ? title.slice(cut + 1).trim() : '';
    if (!name || NOT_A_BUSINESS.test(name)) continue;
    out.push({
      source: 'shab', external_id: `ch:${m.publicationNumber || m.id}`, company: name, country: 'CH', registered_on: day(m.publicationDate), website: '', industry_code: '',
      registry_url: `https://www.amtsblattportal.ch/#!/search/publications/detail/${m.id}`,
      facts: `New commercial register entry published ${day(m.publicationDate)} in Switzerland (SHAB ${m.publicationNumber || ''}, ${town}${(m.cantons || []).length ? `, canton ${m.cantons.join('/')}` : ''})`
    });
    if (out.length >= max) break;
  }
  return out;
}

export const shabSwitzerland: RegistrySource = {
  code: 'shab', name: 'Switzerland SHAB', countries: ['CH'], listsWebsites: false, industryCodes: 'none',
  fetch: ({ since, max }) => fetchShab(since, max)
};
