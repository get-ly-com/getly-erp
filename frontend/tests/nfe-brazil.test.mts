// node --import ./tests/_alias.mjs tests/nfe-brazil.test.mts  (Node 22.6+ strips the types)
// Brazil NF-e / NFC-e / NFS-e (migrations 1080-1082):
//  - samples (Simples Nacional sale, regime-normal sale with IBS/CBS, devolução, NFC-e, NFS-e DPS,
//    cancellation and CC-e events, the SOAP batch) validated against the official XSDs
//    (tests/fixtures/nfe-xsd: PL_010d for NF-e 4.00, event packages, NFS-e 1.01) by lxml, and
//    their signatures checked by lxml C14N + the Python `cryptography` package, independently of our code
//  - the A1 .pfx reader on files made by OpenSSL in the three cipher styles
//  - access key check digit, CNPJ (incl. alphanumeric) and CPF checks
//  - the SEFAZ flow (authorise, status, query, cancel, CC-e) and the NFS-e flow against a local stand-in
// The Python checks are skipped (and say so) when python + lxml + cryptography aren't installed.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { generateKeyPairSync, createSign, X509Certificate } from 'node:crypto';
import { mkdtempSync, writeFileSync, existsSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { buildNfe, BuildError, NfeInput, nfeProc } from '../lib/nfe/build.ts';
import { verifyElement, NS_DSIG } from '../lib/nfe/dsig.ts';
import { chaveDv, isCnpj, isCpf, makeChave, readChave } from '../lib/nfe/ids.ts';
import { ratesFor } from '../lib/nfe/reform.ts';
import { parseXml, find, val } from '../lib/nfe/xmlread.ts';
import { danfePdf } from '../lib/nfe/danfe.ts';
import { selfSignedForTests } from './fixtures/nfe-cert.ts';

const tests: [string, () => unknown | Promise<unknown>][] = [];
export const test = (name: string, fn: () => unknown | Promise<unknown>) => tests.push([name, fn]);

const here = fileURLToPath(new URL('.', import.meta.url));
const XSD = (p: string) => join(here, 'fixtures', 'nfe-xsd', p);
const out = mkdtempSync(join(tmpdir(), 'nfe-'));
export const signer = selfSignedForTests();

const py = (() => {
  for (const cmd of ['python', 'python3']) {
    const r = spawnSync(cmd, ['-c', 'import lxml, cryptography'], { encoding: 'utf8' });
    if (r.status === 0) return cmd;
  }
  return null;
})();

export function xsdCheck(name: string, xml: string, xsd: string, sigEl?: string) {
  const file = join(out, name);
  writeFileSync(file, xml);
  if (!py) { console.log(`  (skipped XSD check for ${name}: python with lxml and cryptography not found)`); return; }
  const r = spawnSync(py, ['-I', join(here, 'nfe_xsd_check.py'), XSD(xsd), file, ...(sigEl ? ['--sig', sigEl] : [])], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  const res = JSON.parse(r.stdout.trim());
  assert.ok(res.valid, `${name} is not valid against ${xsd}:\n${res.errors.join('\n')}`);
  if (sigEl) assert.equal(res.signature, 'ok', `${name}: signature check says ${res.signature}`);
}

// ------------------------------------------------------------------ samples
const emitter = (crt: 1 | 3) => ({
  cnpj: '11222333000181', name: crt === 1 ? 'Padaria Exemplo Ltda' : 'Industria Exemplo S.A.', tradeName: 'Exemplo', ie: '123456789012', crt,
  address: { street: 'Rua das Flores', number: '100', district: 'Centro', cityCode: '3550308', city: 'São Paulo', uf: 'SP', cep: '01001000', phone: '1133334444' }
});
const buyer = { cnpj: '33000167000101', name: 'Comprador Exemplo Ltda', ie: '110042490114', indIEDest: 1 as const, email: 'compras@example.com',
  address: { street: 'Av. Brasil', number: '500', district: 'Jardim', cityCode: '3304557', city: 'Rio de Janeiro', uf: 'RJ', cep: '20040002' } };

export const simplesSale: NfeInput = {
  model: '55', environment: 2, serie: 1, number: 101, natOp: 'Venda de mercadoria', purpose: 1, finalConsumer: false, presence: 9,
  emitter: emitter(1), recipient: buyer,
  items: [
    { code: 'PAO-01', description: 'Pão francês kg', ncm: '19059090', cfop: '6102', unit: 'KG', quantity: 12.5, unitPrice: 18.9, icms: '102', pis: { cst: '49' }, cofins: { cst: '49' } },
    { code: 'BOLO-02', description: 'Bolo de cenoura', ncm: '19059090', cfop: '6102', unit: 'UN', quantity: 3, unitPrice: 35, discount: 5, icms: '101', creditRate: 1.25, pis: { cst: '49' }, cofins: { cst: '49' } }
  ],
  payments: [{ kind: '15', amount: 361.25 }], reformRates: ratesFor(2026)
};

export const normalSale: NfeInput = {
  model: '55', environment: 2, serie: 1, number: 2001, natOp: 'Venda de produção do estabelecimento', purpose: 1, finalConsumer: false, presence: 9,
  emitter: emitter(3), recipient: buyer,
  items: [
    { code: 'MOT-10', description: 'Motor elétrico 2 CV', ncm: '85015210', cfop: '6101', unit: 'UN', quantity: 2, unitPrice: 1450, icms: '00', icmsRate: 12,
      ipi: { cst: '50', rate: 5 }, pis: { cst: '01', rate: 1.65 }, cofins: { cst: '01', rate: 7.6 }, reform: { cst: '000', cClassTrib: '000001' } },
    { code: 'CAB-22', description: 'Cabo de cobre 4mm (rolo 100m)', ncm: '85444900', cfop: '6101', unit: 'RL', quantity: 5, unitPrice: 389.9, icms: '20', icmsRate: 12, icmsReduction: 33.33,
      ipi: { cst: '50', rate: 0 }, pis: { cst: '01', rate: 1.65 }, cofins: { cst: '01', rate: 7.6 }, reform: { cst: '200', cClassTrib: '200001', reductionPct: 60 } }
  ],
  reformRates: ratesFor(2026)
};

export const devolucao: NfeInput = {
  ...normalSale, number: 2002, natOp: 'Devolução de compra para industrialização', purpose: 4, direction: 1,
  recipient: { ...buyer },
  items: [{ ...normalSale.items[0], cfop: '6201', quantity: 1, returnedPct: 50 }],
  references: ['35261111222333000181550010000020011123456780']
};

export const nfce: NfeInput = {
  model: '65', environment: 2, serie: 1, number: 55, natOp: 'Venda ao consumidor', purpose: 1, finalConsumer: true, presence: 1,
  emitter: emitter(1), recipient: { cpf: '52998224725' },
  items: [{ code: '7891000100103', description: 'Café torrado 500g', gtin: '7891000100103', ncm: '09012100', cfop: '5102', unit: 'UN', quantity: 2, unitPrice: 21.9, icms: '102', pis: { cst: '49' }, cofins: { cst: '49' } }],
  payments: [{ kind: '01', amount: 43.8 }],
  nfce: { cscId: '000001', csc: 'TESTE-CSC-0000000000000000000000000000', qrUrl: 'https://www.homologacao.nfce.fazenda.sp.gov.br/qrcode', consultUrl: 'https://www.homologacao.nfce.fazenda.sp.gov.br/consulta' }
};

const fixedDate = new Date('2026-11-20T13:30:00Z');

// ------------------------------------------------------------------ identifiers
test('CNPJ, CPF and the alphanumeric CNPJ check digits', () => {
  assert.ok(isCnpj('11.222.333/0001-81'));
  assert.ok(!isCnpj('11.222.333/0001-82'));
  assert.ok(isCnpj('12ABC34501DE35'), 'example alphanumeric CNPJ from the Receita Federal leaflet');
  assert.ok(isCpf('529.982.247-25'));
  assert.ok(!isCpf('111.111.111-11'));
});

test('access key: layout and modulo-11 check digit', () => {
  // Example key from MOC 7.0 (dv 5 rules: remainder 0 or 1 gives 0)
  const { chave } = makeChave({ uf: 'SP', issued: '2026-11-20T10:30:00-03:00', cnpj: '11222333000181', model: '55', serie: 1, numero: 101, tpEmis: 1, cNF: '12345670' });
  assert.equal(chave.length, 44);
  assert.equal(chave.slice(0, 6), '352611');
  const r = readChave(chave)!;
  assert.equal(r.numero, 101);
  assert.equal(r.serie, 1);
  // The check digit of a key whose weighted sum leaves remainder 0 or 1 is 0
  let zeroFound = false;
  for (let i = 0; i < 50 && !zeroFound; i++) {
    const body = `35261111222333000181550010000001${String(i).padStart(2, '0')}11234567`.slice(0, 43);
    if (chaveDv(body) === 0) zeroFound = true;
  }
  assert.ok(zeroFound);
});

// ------------------------------------------------------------------ NF-e samples
for (const [name, input] of [['simples-sale', simplesSale], ['normal-sale-ibscbs', normalSale], ['devolucao', devolucao], ['nfce', nfce]] as const) {
  test(`NF-e ${name}: valid against PL_010d nfe_v4.00.xsd, signature verifies`, () => {
    const b = buildNfe({ ...input, issuedAt: fixedDate, cnf: '12345678' }, signer);
    const xml = `<?xml version="1.0" encoding="UTF-8"?>${b.xml}`;
    // our own verifier
    const tree = parseXml(b.xml);
    assert.ok(verifyElement(find(tree, 'infNFe')!, 'http://www.portalfiscal.inf.br/nfe', find(tree, 'Signature')!).ok);
    xsdCheck(`${name}.xml`, xml, 'nfe/nfe_v4.00.xsd', 'infNFe');
    writeFileSync(join(out, `${name}.pdf`), danfePdf(b.xml));
  });
}

test('regime-normal sale: IBS/CBS group with 2026 test rates and totals that add up', () => {
  const b = buildNfe({ ...normalSale, issuedAt: fixedDate }, signer);
  const t = parseXml(b.xml);
  const tot = find(t, 'IBSCBSTot')!;
  // line 1: base 2900 - ICMS 348 - PIS 47.85 - COFINS 220.40 = 2283.75; CBS 0.9% = 20.55; IBS UF 0.1% = 2.28
  assert.equal(val(t, 'det/imposto/IBSCBS/gIBSCBS/vBC'), '2283.75');
  assert.equal(val(t, 'det/imposto/IBSCBS/gIBSCBS/gCBS/vCBS'), '20.55');
  assert.equal(val(t, 'det/imposto/IBSCBS/gIBSCBS/gIBSUF/vIBSUF'), '2.28');
  assert.ok(Number(val(tot, 'gCBS/vCBS')) > 20.55, 'the second line adds its reduced CBS');
  // vNF = products + IPI (ICMS, PIS, COFINS are inside the price; IBS/CBS not charged in 2026)
  assert.equal(val(t, 'ICMSTot/vNF'), (2900 + 1949.5 + 145).toFixed(2));
});

test('Simples Nacional leaves IBS/CBS out in 2026 (starts 2027)', () => {
  const b = buildNfe({ ...simplesSale, issuedAt: fixedDate }, signer);
  assert.ok(!b.xml.includes('<IBSCBS>'));
});

test('homologation texts: first item and recipient name', () => {
  const b = buildNfe({ ...simplesSale, issuedAt: fixedDate }, signer);
  const t = parseXml(b.xml);
  assert.equal(val(t, 'det/prod/xProd'), 'NOTA FISCAL EMITIDA EM AMBIENTE DE HOMOLOGACAO - SEM VALOR FISCAL');
  assert.equal(val(t, 'dest/xNome'), 'NF-E EMITIDA EM AMBIENTE DE HOMOLOGACAO - SEM VALOR FISCAL');
});

test('devolução: refNFe, finNFe 4, tPag 90 and the returned IPI in impostoDevol', () => {
  const b = buildNfe({ ...devolucao, issuedAt: fixedDate }, signer);
  const t = parseXml(b.xml);
  assert.equal(val(t, 'ide/finNFe'), '4');
  assert.equal(val(t, 'NFref/refNFe'), '35261111222333000181550010000020011123456780');
  assert.equal(val(t, 'detPag/tPag'), '90');
  assert.equal(val(t, 'impostoDevol/IPI/vIPIDevol'), '72.50');
  assert.equal(val(t, 'ICMSTot/vIPIDevol'), '72.50');
});

test('missing data comes back as plain-English problems', () => {
  try {
    buildNfe({ ...simplesSale, emitter: { ...simplesSale.emitter, cnpj: '123' }, items: [{ ...simplesSale.items[0], ncm: '12' }] }, signer);
    assert.fail('should not build');
  } catch (e: any) {
    assert.ok(e instanceof BuildError);
    assert.ok(e.problems.some((p: string) => p.includes('CNPJ')));
    assert.ok(e.problems.some((p: string) => p.includes('NCM')));
  }
});

// ------------------------------------------------------------------ run (other files add tests through `test`)
export async function run() {
  let failed = 0;
  for (const [name, fn] of tests) {
    try { await fn(); console.log(`ok - ${name}`); }
    catch (err: any) { failed++; console.log(`not ok - ${name}\n  ${String(err?.stack || err).split('\n').slice(0, 6).join('\n  ')}`); }
  }
  console.log(`\n${tests.length - failed}/${tests.length} passed. Samples in ${out}`);
  if (failed) process.exitCode = 1;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) await run();
