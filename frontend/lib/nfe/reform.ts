import { El, el } from '@/lib/zatca/xml';

// Brazil's consumption tax reform (EC 132/2023, LC 214/2025): IBS (states + municipalities), CBS
// (federal) and IS (selective tax) on NF-e / NFC-e, as NT 2025.002-RTC v1.53 and schema package
// PL_010d define them (type TTribNFe and TIBSCBSMonoTot in DFeTiposBasicos_v1.00.xsd).
//
// Timetable (NT 2025.002 "Detalhamento do Cronograma"):
//  - Regime normal (CRT 3): the IBS/CBS group has legal effect from 01/01/2026 and is compulsory in
//    homologation from 01/07/2026; in production it is required by law although SEFAZ doesn't reject
//    its absence yet. 2026 is the test year: CBS 0.9% and IBS 0.1% (state), offset against PIS/COFINS.
//  - Simples Nacional and MEI (CRT 1, 2, 4): IBS/CBS start in 2027 (LC 214/2025 art. 348), so the
//    group is left out in 2026.
// Only the regular-taxation shapes are built here: full rate (CST 000), reduced rate (CST 200, gRed)
// and no tax due (CST 410 and other CSTs without a gIBSCBS group). Deferral, monophase, presumed
// credits and government purchases are not built yet.
// Server only.

export type IbsCbsRates = { year: number; pIBSUF: number; pIBSMun: number; pCBS: number };

// The rates for each year of the transition (LC 214/2025 arts. 343-346); later years are set by the Senate
export const REFORM_RATES: Record<number, IbsCbsRates> = {
  2026: { year: 2026, pIBSUF: 0.1, pIBSMun: 0, pCBS: 0.9 },
};

export const ratesFor = (year: number): IbsCbsRates | null => REFORM_RATES[year] || null;

export type IbsCbsLine = { cst: string; cClassTrib: string; reductionPct?: number | null };

// CSTs whose lines carry only CST + cClassTrib (no tax group): 410 immunity / not levied
const NO_GROUP = new Set(['410']);

const r2 = (n: number) => Math.round((n + Number.EPSILON) * 100) / 100;
const d2 = (n: number) => r2(n).toFixed(2);
const p4 = (n: number) => (Math.round(n * 10000) / 10000).toFixed(4);

export type IbsCbsValues = { base: number; vIBSUF: number; vIBSMun: number; vCBS: number };

export function ibscbsValues(line: IbsCbsLine, base: number, rates: IbsCbsRates): IbsCbsValues {
  if (NO_GROUP.has(line.cst)) return { base: 0, vIBSUF: 0, vIBSMun: 0, vCBS: 0 };
  const k = 1 - (line.reductionPct || 0) / 100;
  return { base: r2(base), vIBSUF: r2(base * rates.pIBSUF * k / 100), vIBSMun: r2(base * rates.pIBSMun * k / 100), vCBS: r2(base * rates.pCBS * k / 100) };
}

// <IBSCBS> inside <imposto> (UB12)
export function ibscbsItem(line: IbsCbsLine, base: number, rates: IbsCbsRates): { node: El; values: IbsCbsValues } {
  const v = ibscbsValues(line, base, rates);
  if (NO_GROUP.has(line.cst)) return { node: el('IBSCBS', null, el('CST', null, line.cst), el('cClassTrib', null, line.cClassTrib)), values: v };
  const red = line.reductionPct || 0;
  const gRed = (p: number) => (red ? el('gRed', null, el('pRedAliq', null, p4(red)), el('pAliqEfet', null, p4(p * (1 - red / 100)))) : null);
  const node = el('IBSCBS', null, el('CST', null, line.cst), el('cClassTrib', null, line.cClassTrib),
    el('gIBSCBS', null,
      el('vBC', null, d2(v.base)),
      el('gIBSUF', null, el('pIBSUF', null, p4(rates.pIBSUF)), gRed(rates.pIBSUF), el('vIBSUF', null, d2(v.vIBSUF))),
      el('gIBSMun', null, el('pIBSMun', null, p4(rates.pIBSMun)), gRed(rates.pIBSMun), el('vIBSMun', null, d2(v.vIBSMun))),
      el('vIBS', null, d2(v.vIBSUF + v.vIBSMun)),
      el('gCBS', null, el('pCBS', null, p4(rates.pCBS)), gRed(rates.pCBS), el('vCBS', null, d2(v.vCBS)))));
  return { node, values: v };
}

export type IbsCbsTotals = { vBCIBSCBS: number; vIBSUF: number; vIBSMun: number; vIBS: number; vCBS: number };

// <IBSCBSTot> inside <total> (W34a): the sums of the line values
export function ibscbsTotal(values: IbsCbsValues[]): { node: El; totals: IbsCbsTotals } {
  const s = values.reduce((a, v) => ({ base: a.base + v.base, uf: a.uf + v.vIBSUF, mun: a.mun + v.vIBSMun, cbs: a.cbs + v.vCBS }), { base: 0, uf: 0, mun: 0, cbs: 0 });
  const totals = { vBCIBSCBS: r2(s.base), vIBSUF: r2(s.uf), vIBSMun: r2(s.mun), vIBS: r2(s.uf + s.mun), vCBS: r2(s.cbs) };
  const node = el('IBSCBSTot', null,
    el('vBCIBSCBS', null, d2(totals.vBCIBSCBS)),
    el('gIBS', null,
      el('gIBSUF', null, el('vDif', null, '0.00'), el('vDevTrib', null, '0.00'), el('vIBSUF', null, d2(totals.vIBSUF))),
      el('gIBSMun', null, el('vDif', null, '0.00'), el('vDevTrib', null, '0.00'), el('vIBSMun', null, d2(totals.vIBSMun))),
      el('vIBS', null, d2(totals.vIBS)), el('vCredPres', null, '0.00'), el('vCredPresCondSus', null, '0.00')),
    el('gCBS', null, el('vDif', null, '0.00'), el('vDevTrib', null, '0.00'), el('vCBS', null, d2(totals.vCBS)),
      el('vCredPres', null, '0.00'), el('vCredPresCondSus', null, '0.00')));
  return { node, totals };
}
