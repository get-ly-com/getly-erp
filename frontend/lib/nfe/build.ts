import { createHash } from 'crypto';
import { El, el, serialize } from '@/lib/zatca/xml';
import { signElement, Signer } from './dsig';
import { brTime, isCnpj, isCpf, makeChave, onlyId, randomCnf, UF } from './ids';
import { ibscbsItem, ibscbsTotal, IbsCbsLine, IbsCbsRates, IbsCbsTotals, IbsCbsValues } from './reform';

// NF-e (model 55) and NFC-e (model 65), layout 4.00, built from an ERP invoice.
// Sources: Manual de Orientação do Contribuinte (MOC) 7.0 Anexo I (leiaute), schema package
// PL_010 (leiauteNFe_v4.00.xsd), NT 2025.002 (Reforma Tributária: IBS/CBS groups), NT 2025.001
// (NFC-e QR code). The element order below follows the xsd; checked by
// frontend/tests/nfe-brazil.test.mts against the official schema files.
// Server only.

export const NS_NFE = 'http://www.portalfiscal.inf.br/nfe';
export const VER_PROC = 'Get-ly 1.0';

export class BuildError extends Error {
  problems: string[];
  constructor(problems: string[]) { super(problems.join(' ')); this.name = 'BuildError'; this.problems = problems; }
}

export type Address = { street: string; number: string; complement?: string | null; district: string; cityCode: string; city: string; uf: string; cep?: string | null; phone?: string | null };

export type Emitter = {
  cnpj: string; name: string; tradeName?: string | null; ie: string; iest?: string | null; im?: string | null; cnae?: string | null;
  crt: 1 | 2 | 3 | 4;   // 1 Simples Nacional, 2 Simples over the limit, 3 regime normal, 4 MEI
  address: Address;
};

export type Recipient = {
  cnpj?: string | null; cpf?: string | null; foreignId?: string | null;
  name?: string | null; ie?: string | null;
  indIEDest?: 1 | 2 | 9;   // 1 pays ICMS (has IE), 2 exempt, 9 not a contributor
  email?: string | null; address?: (Address & { country?: string | null; countryCode?: string | null }) | null;
};

export type IcmsKind = '00' | '20' | '40' | '41' | '50' | '60' | '101' | '102' | '103' | '300' | '400' | '500' | '900';

export type Item = {
  code: string; description: string; gtin?: string | null; ncm: string; cest?: string | null; cfop: string;
  unit: string; quantity: number; unitPrice: number; discount?: number;
  origin?: number;                    // 0 national ... 8
  icms: IcmsKind; icmsRate?: number; icmsReduction?: number;       // % (pICMS, pRedBC)
  creditRate?: number;                // CSOSN 101: pCredSN
  ipi?: { cst: string; rate?: number; enq?: string } | null;      // IPI for manufacturers
  pis: { cst: string; rate?: number }; cofins: { cst: string; rate?: number };
  reform?: IbsCbsLine | null;         // IBS/CBS classification for this line
  returnedPct?: number;               // devolução: share returned, for impostoDevol
};

export type Payment = { kind: string; amount: number; description?: string | null };

export type NfeInput = {
  model: '55' | '65';
  environment: 1 | 2;                 // 1 produção, 2 homologação
  serie: number; number: number; issuedAt?: Date; cnf?: string;
  natOp: string;
  purpose: 1 | 2 | 3 | 4;              // finNFe: 1 normal, 2 complementar, 3 ajuste, 4 devolução
  direction?: 0 | 1;                   // tpNF: 0 entrada, 1 saída
  finalConsumer: boolean;
  presence: 0 | 1 | 2 | 3 | 4 | 5 | 9; // indPres
  emitter: Emitter; recipient?: Recipient | null;
  items: Item[];
  references?: string[];               // access keys of the invoices this one refers to (devolução)
  payments?: Payment[];
  freight?: 0 | 1 | 2 | 3 | 4 | 9;     // modFrete, 9 = no freight
  additionalInfo?: string | null;
  techResponsible?: { cnpj: string; contact: string; email: string; phone: string } | null;
  reformRates?: IbsCbsRates | null;    // CBS/IBS rates for the year; null leaves the groups out
  nfce?: { cscId: string; csc: string; qrUrl: string; consultUrl: string } | null;
};

export type Built = { chave: string; xml: string; nfe: El; totals: Totals; digest: string | null; qrCode: string | null };

export type Totals = {
  vBC: number; vICMS: number; vProd: number; vDesc: number; vIPI: number; vIPIDevol: number; vPIS: number; vCOFINS: number;
  vNF: number; vTotTrib: number; reform: IbsCbsTotals | null;
};

// ------------------------------------------------------------------ formatting
const r2 = (n: number) => Math.round((n + Number.EPSILON) * 100) / 100;
export const d2 = (n: number) => r2(n).toFixed(2);
const d4 = (n: number) => (Math.round((n + Number.EPSILON) * 10000) / 10000).toFixed(4);
const d10 = (n: number) => n.toFixed(10).replace(/(\.\d{2,}?)0+$/, '$1');
const pct = (n: number) => (Math.round(n * 10000) / 10000).toFixed(4);

// SEFAZ refuses leading/trailing spaces, double spaces and line breaks inside text fields
export const t = (s: string | null | undefined, max: number) => String(s ?? '').replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, max).trim();

const opt = (name: string, value: string | null | undefined) => (value === null || value === undefined || value === '' ? null : el(name, null, value));

const HOMOLOG_FIRST_ITEM = 'NOTA FISCAL EMITIDA EM AMBIENTE DE HOMOLOGACAO - SEM VALOR FISCAL';
const HOMOLOG_DEST = 'NF-E EMITIDA EM AMBIENTE DE HOMOLOGACAO - SEM VALOR FISCAL';

// ------------------------------------------------------------------ checks
export function check(input: NfeInput): string[] {
  const p: string[] = [];
  const e = input.emitter;
  if (!isCnpj(e.cnpj)) p.push('Add your company’s CNPJ (14 characters) in Setup.');
  if (!t(e.name, 60)) p.push('Add your company’s legal name (razão social) in Setup.');
  if (!/^(\d{2,14}|ISENTO)$/.test(onlyId(e.ie) || '')) p.push('Add your state registration (inscrição estadual) in Setup.');
  if (!UF[e.address?.uf]) p.push('Choose your company’s state (UF) in Setup.');
  if (!/^\d{7}$/.test(e.address?.cityCode || '')) p.push('Add your city’s 7-digit IBGE code in Setup.');
  if (!t(e.address?.street, 60) || !t(e.address?.number, 60) || !t(e.address?.district, 60)) p.push('Add your company’s full address (street, number, district) in Setup.');
  if (!/^\d{8}$/.test(onlyId(e.address?.cep))) p.push('Add your company’s CEP (8 digits) in Setup.');
  const r = input.recipient;
  if (input.model === '55') {
    if (!r || (!r.cnpj && !r.cpf && !r.foreignId)) p.push('An NF-e needs the customer’s CNPJ or CPF. Add it on the customer’s Brazil details.');
    if (r?.cnpj && !isCnpj(r.cnpj)) p.push('The customer’s CNPJ is not valid.');
    if (r?.cpf && !isCpf(r.cpf)) p.push('The customer’s CPF is not valid.');
    if (!r?.address || !UF[r.address.uf] && !r.foreignId) p.push('An NF-e needs the customer’s address with state (UF) and city code.');
    else if (!r.foreignId && !/^\d{7}$/.test(r.address.cityCode || '')) p.push('Add the customer’s city 7-digit IBGE code.');
    if (r?.indIEDest === 1 && !/^\d{2,14}$/.test(onlyId(r.ie))) p.push('The customer pays ICMS, so add their state registration (IE).');
  } else {
    if (r?.cpf && !isCpf(r.cpf)) p.push('The customer’s CPF is not valid.');
    if (r?.cnpj && !isCnpj(r.cnpj)) p.push('The customer’s CNPJ is not valid.');
    if (!input.nfce?.csc || !input.nfce?.cscId) p.push('NFC-e needs your CSC code and its ID from the state SEFAZ. Add them in Setup.');
  }
  if (!input.items.length) p.push('The invoice has no lines.');
  if (input.items.length > 990) p.push('An NF-e can have at most 990 lines.');
  input.items.forEach((it, i) => {
    const n = `Line ${i + 1}`;
    if (!/^(\d{8}|00)$/.test(it.ncm)) p.push(`${n}: add the 8-digit NCM code of the product.`);
    if (!/^[1-7]\d{3}$/.test(it.cfop)) p.push(`${n}: add the 4-digit CFOP.`);
    if (!(it.quantity > 0)) p.push(`${n}: the quantity must be more than zero.`);
    if (!(it.unitPrice >= 0)) p.push(`${n}: the price can’t be negative.`);
    const simples = input.emitter.crt === 1 || input.emitter.crt === 4;
    if (simples && Number(it.icms) < 100) p.push(`${n}: a Simples Nacional company uses a CSOSN (101, 102...), not CST ${it.icms}.`);
    if (!simples && Number(it.icms) >= 100) p.push(`${n}: a company in the normal regime uses an ICMS CST (00, 20, 40...), not CSOSN ${it.icms}.`);
    if (['00', '20'].includes(it.icms) && !(Number(it.icmsRate) > 0)) p.push(`${n}: add the ICMS rate.`);
    if (input.model === '65' && !['5', '6'].includes(it.cfop[0])) p.push(`${n}: an NFC-e sale uses a CFOP starting with 5.`);
  });
  if (input.purpose === 4 && !(input.references || []).length) p.push('A return (devolução) must point to the access key of the original NF-e.');
  return p;
}

// ------------------------------------------------------------------ taxes per line
function icmsEl(it: Item, base: number): { node: El; vBC: number; vICMS: number } {
  const orig = String(it.origin ?? 0);
  const k = it.icms;
  if (k === '00') {
    const vICMS = r2(base * (it.icmsRate || 0) / 100);
    return { node: el('ICMS00', null, el('orig', null, orig), el('CST', null, '00'), el('modBC', null, '3'), el('vBC', null, d2(base)), el('pICMS', null, pct(it.icmsRate || 0)), el('vICMS', null, d2(vICMS))), vBC: base, vICMS };
  }
  if (k === '20') {
    const red = it.icmsReduction || 0;
    const vBC = r2(base * (1 - red / 100));
    const vICMS = r2(vBC * (it.icmsRate || 0) / 100);
    return { node: el('ICMS20', null, el('orig', null, orig), el('CST', null, '20'), el('modBC', null, '3'), el('pRedBC', null, pct(red)), el('vBC', null, d2(vBC)), el('pICMS', null, pct(it.icmsRate || 0)), el('vICMS', null, d2(vICMS))), vBC, vICMS };
  }
  if (k === '40' || k === '41' || k === '50') return { node: el('ICMS40', null, el('orig', null, orig), el('CST', null, k)), vBC: 0, vICMS: 0 };
  if (k === '60') return { node: el('ICMS60', null, el('orig', null, orig), el('CST', null, '60')), vBC: 0, vICMS: 0 };
  if (k === '101') {
    const rate = it.creditRate || 0;
    return { node: el('ICMSSN101', null, el('orig', null, orig), el('CSOSN', null, '101'), el('pCredSN', null, pct(rate)), el('vCredICMSSN', null, d2(base * rate / 100))), vBC: 0, vICMS: 0 };
  }
  if (k === '102' || k === '103' || k === '300' || k === '400') return { node: el('ICMSSN102', null, el('orig', null, orig), el('CSOSN', null, k)), vBC: 0, vICMS: 0 };
  if (k === '500') return { node: el('ICMSSN500', null, el('orig', null, orig), el('CSOSN', null, '500')), vBC: 0, vICMS: 0 };
  // 900: Simples Nacional, others; with the ICMS worked out when a rate is given
  if (it.icmsRate) {
    const vICMS = r2(base * it.icmsRate / 100);
    return { node: el('ICMSSN900', null, el('orig', null, orig), el('CSOSN', null, '900'), el('modBC', null, '3'), el('vBC', null, d2(base)), el('pICMS', null, pct(it.icmsRate)), el('vICMS', null, d2(vICMS))), vBC: base, vICMS };
  }
  return { node: el('ICMSSN900', null, el('orig', null, orig), el('CSOSN', null, '900')), vBC: 0, vICMS: 0 };
}

// PIS and COFINS: taxed by rate (01, 02), not taxed (04-09), or "other operations" (49-99)
function pisCofins(tag: 'PIS' | 'COFINS', g: { cst: string; rate?: number }, base: number): { node: El; value: number } {
  const cst = g.cst.padStart(2, '0');
  const pTag = tag === 'PIS' ? 'pPIS' : 'pCOFINS';
  const vTag = tag === 'PIS' ? 'vPIS' : 'vCOFINS';
  if (cst === '01' || cst === '02') {
    const v = r2(base * (g.rate || 0) / 100);
    return { node: el(tag, null, el(`${tag}Aliq`, null, el('CST', null, cst), el('vBC', null, d2(base)), el(pTag, null, pct(g.rate || 0)), el(vTag, null, d2(v)))), value: v };
  }
  if (['04', '05', '06', '07', '08', '09'].includes(cst)) return { node: el(tag, null, el(`${tag}NT`, null, el('CST', null, cst))), value: 0 };
  const rate = g.rate || 0;
  const vb = rate ? base : 0;
  const v = r2(vb * rate / 100);
  return { node: el(tag, null, el(`${tag}Outr`, null, el('CST', null, cst), el('vBC', null, d2(vb)), el(pTag, null, pct(rate)), el(vTag, null, d2(v)))), value: v };
}

function ipiEl(g: NonNullable<Item['ipi']>, base: number): { node: El; value: number } {
  const cst = g.cst.padStart(2, '0');
  const enq = el('cEnq', null, g.enq || '999');
  if (['00', '49', '50', '99'].includes(cst)) {
    const v = r2(base * (g.rate || 0) / 100);
    return { node: el('IPI', null, enq, el('IPITrib', null, el('CST', null, cst), el('vBC', null, d2(base)), el('pIPI', null, pct(g.rate || 0)), el('vIPI', null, d2(v)))), value: v };
  }
  return { node: el('IPI', null, enq, el('IPINT', null, el('CST', null, cst))), value: 0 };
}

// ------------------------------------------------------------------ NFC-e QR code (NT 2025.001 / Manual de Especificações Técnicas do DANFE NFC-e)
export function nfceQr(chave: string, environment: 1 | 2, cscId: string, csc: string, qrUrl: string): string {
  // Version 2, online emission: chave|2|tpAmb|idCSC|hash, hash = SHA-1 hex (upper) of the same text with the CSC appended
  const id = String(Number(cscId));
  const p = `${chave}|2|${environment}|${id}`;
  const hash = createHash('sha1').update(p + csc, 'utf8').digest('hex').toUpperCase();
  return `${qrUrl}${qrUrl.includes('?') ? '' : '?p='}${p}|${hash}`;
}

// ------------------------------------------------------------------ the document
export function buildNfe(input: NfeInput, signer: Signer | null): Built {
  const problems = check(input);
  if (problems.length) throw new BuildError(problems);
  const e = input.emitter;
  const r = input.recipient || null;
  const homolog = input.environment === 2;
  const issued = input.issuedAt || new Date();
  const dhEmi = brTime(issued);
  const cNF = input.cnf || randomCnf(input.number);
  const { chave, dv } = makeChave({ uf: e.address.uf, issued: dhEmi, cnpj: e.cnpj, model: input.model, serie: input.serie, numero: input.number, tpEmis: 1, cNF });
  const destUf = r?.foreignId ? 'EX' : r?.address?.uf || e.address.uf;
  const idDest = destUf === 'EX' ? 3 : destUf === e.address.uf ? 1 : 2;

  const refs = (input.references || []).map((k) => el('NFref', null, el('refNFe', null, onlyId(k))));
  const ide = el('ide', null,
    el('cUF', null, UF[e.address.uf]), el('cNF', null, cNF), el('natOp', null, t(input.natOp, 60)), el('mod', null, input.model),
    el('serie', null, String(input.serie)), el('nNF', null, String(input.number)), el('dhEmi', null, dhEmi),
    input.model === '55' ? el('dhSaiEnt', null, dhEmi) : null,
    el('tpNF', null, String(input.direction ?? (input.purpose === 4 ? 0 : 1))), el('idDest', null, String(input.model === '65' ? 1 : idDest)),
    el('cMunFG', null, e.address.cityCode), el('tpImp', null, input.model === '65' ? '4' : '1'), el('tpEmis', null, '1'), el('cDV', null, String(dv)),
    el('tpAmb', null, String(input.environment)), el('finNFe', null, String(input.purpose)), el('indFinal', null, input.finalConsumer ? '1' : '0'),
    el('indPres', null, String(input.presence)),
    [2, 3, 4, 9].includes(input.presence) ? el('indIntermed', null, '0') : null,
    el('procEmi', null, '0'), el('verProc', null, VER_PROC), ...refs);

  const addr = (tag: string, a: Address, extra: El[] = []) => el(tag, null,
    el('xLgr', null, t(a.street, 60)), el('nro', null, t(a.number, 60)), opt('xCpl', t(a.complement, 60)), el('xBairro', null, t(a.district, 60)),
    el('cMun', null, a.cityCode), el('xMun', null, t(a.city, 60)), el('UF', null, a.uf), opt('CEP', onlyId(a.cep) || null), ...extra);

  const emit = el('emit', null, el('CNPJ', null, onlyId(e.cnpj)), el('xNome', null, t(e.name, 60)), opt('xFant', t(e.tradeName, 60)),
    addr('enderEmit', e.address, [el('cPais', null, '1058'), el('xPais', null, 'Brasil'), opt('fone', onlyId(e.address.phone) || null)].filter(Boolean) as El[]),
    el('IE', null, onlyId(e.ie)), opt('IEST', onlyId(e.iest) || null),
    ...(e.im ? [el('IM', null, onlyId(e.im)), opt('CNAE', onlyId(e.cnae) || null)].filter(Boolean) as El[] : []),
    el('CRT', null, String(e.crt)));

  let dest: El | null = null;
  if (r && (r.cnpj || r.cpf || r.foreignId)) {
    const name = homolog ? HOMOLOG_DEST : t(r.name, 60);
    const ind = r.foreignId ? 9 : input.model === '65' ? 9 : r.indIEDest ?? (onlyId(r.ie) ? 1 : 9);
    const ra = r.address;
    dest = el('dest', null,
      r.cnpj ? el('CNPJ', null, onlyId(r.cnpj)) : r.cpf ? el('CPF', null, onlyId(r.cpf)) : el('idEstrangeiro', null, t(r.foreignId, 20)),
      name ? el('xNome', null, name) : null,
      ra && (input.model === '55' || ra.cityCode) ? addr('enderDest', ra, [
        el('cPais', null, r.foreignId ? (ra.countryCode || '') : '1058'), el('xPais', null, r.foreignId ? t(ra.country, 60) : 'Brasil'),
        opt('fone', onlyId(ra.phone) || null)].filter(Boolean) as El[]) : null,
      el('indIEDest', null, String(ind)), ind === 1 ? el('IE', null, onlyId(r.ie)) : null,
      opt('email', t(r.email, 60)));
  }

  // Lines and taxes
  const tot = { vBC: 0, vICMS: 0, vProd: 0, vDesc: 0, vIPI: 0, vIPIDevol: 0, vPIS: 0, vCOFINS: 0 };
  const reformValues: IbsCbsValues[] = [];
  // IBS/CBS go on regime-normal NF-e; Simples Nacional and MEI start in 2027 (LC 214/2025 art. 348)
  const reformOn = !!input.reformRates && input.emitter.crt === 3;
  const dets = input.items.map((it, i) => {
    const vProd = r2(it.quantity * it.unitPrice);
    const vDesc = r2(it.discount || 0);
    const base = r2(vProd - vDesc);
    const icms = icmsEl(it, base);
    const ipi = it.ipi ? ipiEl(it.ipi, base) : null;
    const pis = pisCofins('PIS', it.pis, base);
    const cofins = pisCofins('COFINS', it.cofins, base);
    // NT 2025.002 rule UB16-10: base = vProd - vDesc - vPIS - vCOFINS - vICMS (+ freight, insurance, other, II, IS; none here)
    const reform = reformOn ? ibscbsItem(it.reform || { cst: '000', cClassTrib: '000001' }, r2(base - pis.value - cofins.value - icms.vICMS), input.reformRates!) : null;
    if (reform) reformValues.push(reform.values);
    tot.vBC += icms.vBC; tot.vICMS += icms.vICMS; tot.vProd += vProd; tot.vDesc += vDesc; tot.vPIS += pis.value; tot.vCOFINS += cofins.value;
    // On a return the IPI that is given back goes in impostoDevol, not in the IPI group
    const devol = input.purpose === 4 && ipi && ipi.value ? ipi.value : 0;
    if (!devol && ipi) tot.vIPI += ipi.value;
    tot.vIPIDevol += devol;
    const gtin = it.gtin && /^\d{8}$|^\d{12,14}$/.test(it.gtin) ? it.gtin : 'SEM GTIN';
    const xProd = homolog && i === 0 ? HOMOLOG_FIRST_ITEM : t(it.description, 120) || 'Item';
    const prod = el('prod', null,
      el('cProd', null, t(it.code, 60) || String(i + 1)), el('cEAN', null, gtin), el('xProd', null, xProd), el('NCM', null, it.ncm),
      opt('CEST', it.cest ? onlyId(it.cest) : null), el('CFOP', null, it.cfop), el('uCom', null, t(it.unit, 6) || 'UN'),
      el('qCom', null, d4(it.quantity)), el('vUnCom', null, d10(it.unitPrice)), el('vProd', null, d2(vProd)),
      el('cEANTrib', null, gtin), el('uTrib', null, t(it.unit, 6) || 'UN'), el('qTrib', null, d4(it.quantity)), el('vUnTrib', null, d10(it.unitPrice)),
      vDesc > 0 ? el('vDesc', null, d2(vDesc)) : null, el('indTot', null, '1'));
    const imposto = el('imposto', null,
      el('ICMS', null, icms.node),
      ipi && !devol ? ipi.node : null,
      pis.node, cofins.node,
      reform ? reform.node : null);
    const impostoDevol = devol ? el('impostoDevol', null, el('pDevol', null, (it.returnedPct ?? 100).toFixed(2)), el('IPI', null, el('vIPIDevol', null, d2(devol)))) : null;
    return el('det', { nItem: String(i + 1) }, prod, imposto, impostoDevol);
  });

  const vNF = r2(tot.vProd - tot.vDesc + tot.vIPI + tot.vIPIDevol);
  const reformTot = reformValues.length ? ibscbsTotal(reformValues) : null;
  const icmsTot = el('ICMSTot', null,
    el('vBC', null, d2(tot.vBC)), el('vICMS', null, d2(tot.vICMS)), el('vICMSDeson', null, '0.00'), el('vFCP', null, '0.00'),
    el('vBCST', null, '0.00'), el('vST', null, '0.00'), el('vFCPST', null, '0.00'), el('vFCPSTRet', null, '0.00'),
    el('vProd', null, d2(tot.vProd)), el('vFrete', null, '0.00'), el('vSeg', null, '0.00'), el('vDesc', null, d2(tot.vDesc)),
    el('vII', null, '0.00'), el('vIPI', null, d2(tot.vIPI)), el('vIPIDevol', null, d2(tot.vIPIDevol)), el('vPIS', null, d2(tot.vPIS)),
    el('vCOFINS', null, d2(tot.vCOFINS)), el('vOutro', null, '0.00'), el('vNF', null, d2(vNF)));
  // vNFTot / vItem are left out: their checks are 'implementação futura' in NT 2025.002 and 2026 IBS/CBS are not charged on top
  const total = el('total', null, icmsTot, reformTot ? reformTot.node : null);

  const transp = el('transp', null, el('modFrete', null, String(input.freight ?? 9)));
  // Returns and adjustments carry no payment (tPag 90). Sales default to "other" for the full amount.
  const pays = input.purpose === 3 || input.purpose === 4 ? [{ kind: '90', amount: 0 }] : (input.payments?.length ? input.payments : [{ kind: '99', amount: vNF, description: 'Conforme fatura' }]);
  const pag = el('pag', null, ...pays.map((p) => el('detPag', null, el('tPag', null, p.kind),
    p.kind === '99' ? el('xPag', null, t(p.description || 'Outros', 60)) : null, el('vPag', null, d2(p.kind === '90' ? 0 : p.amount)))));

  const info = t(input.additionalInfo, 5000);
  const infAdic = info ? el('infAdic', null, el('infCpl', null, info)) : null;
  const tr = input.techResponsible;
  const infRespTec = tr && isCnpj(tr.cnpj) ? el('infRespTec', null, el('CNPJ', null, onlyId(tr.cnpj)), el('xContato', null, t(tr.contact, 60)), el('email', null, t(tr.email, 60)), el('fone', null, onlyId(tr.phone))) : null;

  const infNFe = el('infNFe', { Id: `NFe${chave}`, versao: '4.00' }, ide, emit, dest, ...dets, total, transp, pag, infAdic, infRespTec);

  let qrCode: string | null = null;
  let supl: El | null = null;
  if (input.model === '65' && input.nfce) {
    qrCode = nfceQr(chave, input.environment, input.nfce.cscId, input.nfce.csc, input.nfce.qrUrl);
    supl = el('infNFeSupl', null, el('qrCode', null, qrCode), el('urlChave', null, input.nfce.consultUrl));
  }

  let signature: El | null = null;
  let digest: string | null = null;
  if (signer) { const s = signElement(infNFe, NS_NFE, signer); signature = s.signature; digest = s.digest; }
  const nfe = el('NFe', { xmlns: NS_NFE }, infNFe, supl, signature);
  return {
    chave, nfe, xml: serialize(nfe), digest, qrCode,
    totals: { ...Object.fromEntries(Object.entries(tot).map(([k, v]) => [k, r2(v)])) as any, vNF, vTotTrib: 0, reform: reformTot ? reformTot.totals : null }
  };
}

// The authorised file the buyer receives: <nfeProc> with the NF-e and SEFAZ's protocol
export function nfeProc(nfeXml: string, protNFeXml: string): string {
  return `<?xml version="1.0" encoding="UTF-8"?><nfeProc xmlns="${NS_NFE}" versao="4.00">${nfeXml}${protNFeXml}</nfeProc>`;
}
