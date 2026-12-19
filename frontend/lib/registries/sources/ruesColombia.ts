// Colombia (RUES on datos.gov.co): new businesses with their CIIU (ISIC based) activity code. No key.
import type { Candidate, RegistrySource } from '../types';
import { NOT_A_BUSINESS, getJson } from '../util';

const ymd = (s: string) => s.replace(/-/g, '');
const iso = (s: string) => `${s.slice(0, 4)}-${s.slice(4, 6)}-${s.slice(6, 8)}`;

async function fetchRues(since: string, max: number): Promise<Candidate[]> {
  const today = ymd(new Date().toISOString().slice(0, 10));
  // Companies only (not sole traders); a bounded date range skips the junk dates in the data set
  const where = `fecha_matricula between '${ymd(since)}' and '${today}' AND organizacion_juridica != 'PERSONA NATURAL' AND estado_matricula = 'ACTIVA'`;
  const offset = Math.floor(Math.random() * 20) * max;
  const rows: any[] = await getJson(`https://www.datos.gov.co/resource/c82u-588k.json?$where=${encodeURIComponent(where)}&$order=fecha_matricula DESC&$limit=${max * 2}&$offset=${offset}`);
  const out: Candidate[] = [];
  for (const r of rows || []) {
    const name = String(r.razon_social || '').trim();
    if (!name || NOT_A_BUSINESS.test(name) || !/^\d{8}$/.test(r.fecha_matricula || '')) continue;
    out.push({
      source: 'rues', external_id: `co:${r.nit || r.matricula}`, company: name, country: 'CO', registered_on: iso(r.fecha_matricula), website: '',
      industry_code: r.cod_ciiu_act_econ_pri ? `ISIC ${r.cod_ciiu_act_econ_pri}` : '',
      registry_url: 'https://www.rues.org.co/',
      facts: `Registered ${iso(r.fecha_matricula)} in Colombia (chamber of commerce ${r.camara_comercio || ''}, NIT ${r.nit || 'not given'}, ${r.organizacion_juridica || ''}, CIIU ${r.cod_ciiu_act_econ_pri || 'not given'})`
    });
    if (out.length >= max) break;
  }
  return out;
}

export const ruesColombia: RegistrySource = {
  code: 'rues', name: 'Colombia register', countries: ['CO'], listsWebsites: false, industryCodes: 'CIIU (ISIC)',
  fetch: ({ since, max }) => fetchRues(since, max)
};
