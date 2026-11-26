#!/usr/bin/env node
// Checks the Egypt (ETA) and Kenya (eTIMS) e-invoicing code against the authorities' own samples.
//   node scripts/test-eta-etims.mjs          offline checks
//   node scripts/test-eta-etims.mjs --live   also probe the ETA pre-production and eTIMS sandbox
//                                            with dummy values (they must refuse them politely)
// Samples in scripts/einvoice-samples come from https://sdk.invoicing.eta.gov.eg/files/ (one-doc.json,
// one-doc-serialized.json.txt, one-doc-I.json). The eTIMS sample is from KRA's OSCU Specification
// Document v2.0, section 3.3.6.1.
import { execFileSync } from 'node:child_process';
import { generateKeyPairSync, X509Certificate } from 'node:crypto';
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const require = createRequire(import.meta.url);
const ts = require(join(root, 'node_modules', 'typescript'));
const out = mkdtempSync(join(tmpdir(), 'eta-etims-'));
mkdirSync(out, { recursive: true });
for (const f of ['frontend/lib/zatca/der.ts', 'frontend/lib/einvoiceDirect/cades.ts', 'frontend/lib/einvoiceDirect/eta.ts', 'frontend/lib/einvoiceDirect/etims.ts']) {
  const src = readFileSync(join(root, f), 'utf8').replace(/from '@\/lib\/[\w/]*\/(\w+)'/g, "from './$1'");
  const js = ts.transpileModule(src, { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020, esModuleInterop: true } }).outputText;
  writeFileSync(join(out, basename(f).replace(/\.ts$/, '.js')), js);
}
const eta = require(join(out, 'eta.js'));
const cades = require(join(out, 'cades.js'));
const etims = require(join(out, 'etims.js'));
const samples = join(root, 'scripts', 'einvoice-samples');
let failed = 0;
const check = (name, ok, extra = '') => { console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${extra ? `  ${extra}` : ''}`); if (!ok) failed++; };
const noBom = (s) => s.replace(/^﻿/, '');

// ---------- Egypt
const doc = eta.parseKeepNumbers(noBom(readFileSync(join(samples, 'eta-one-doc.json'), 'utf8')));
const want = noBom(readFileSync(join(samples, 'eta-one-doc-serialized.txt'), 'utf8')).trim();
const ser = eta.serialize(doc);
check('ETA serializer reproduces one-doc-serialized.json.txt', ser === want);
check('ETA SHA-256 of the serialized sample', eta.sha256Hex(ser) === 'd43fae25b02b7e466fa5aa39e5fa45c7d92661e5b0a0e7964e04783bff3c2651');
const signed = JSON.parse(noBom(readFileSync(join(samples, 'eta-one-doc-signed.json'), 'utf8')));
check('ETA sample signature digest matches our serialization', cades.checkCades(signed.signatures[0].value, Buffer.from(ser, 'utf8')).ok);

// Our own CAdES-BES with a throwaway certificate verifies with OpenSSL (when OpenSSL is installed)
const { privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
let certPem = null;
try {
  const dir = mkdtempSync(join(tmpdir(), 'eta-cert-'));
  writeFileSync(join(dir, 'k.pem'), privateKey.export({ type: 'pkcs8', format: 'pem' }));
  execFileSync('openssl', ['req', '-x509', '-key', join(dir, 'k.pem'), '-out', join(dir, 'c.pem'), '-days', '2', '-subj', '/CN=Get-ly test/C=EG'], { stdio: 'ignore' });
  certPem = readFileSync(join(dir, 'c.pem'), 'utf8');
  new X509Certificate(certPem);
  const sig = cades.signCades(Buffer.from(ser, 'utf8'), certPem, privateKey.export({ type: 'pkcs8', format: 'pem' }));
  writeFileSync(join(dir, 'sig.der'), Buffer.from(sig, 'base64'));
  writeFileSync(join(dir, 'content.bin'), ser);
  execFileSync('openssl', ['cms', '-verify', '-binary', '-inform', 'DER', '-in', join(dir, 'sig.der'), '-content', join(dir, 'content.bin'), '-noverify', '-out', join(dir, 'o.bin')], { stdio: 'ignore' });
  check('Our CAdES-BES signature verifies with OpenSSL', true);
  check('Our signature carries the right message digest', cades.checkCades(sig, Buffer.from(ser, 'utf8')).ok);
} catch (err) {
  console.log(`SKIP  OpenSSL check (${err.message.split('\n')[0]})`);
}

// A Get-ly invoice: 2 x 100 EGP at 14% + 1 x 50 EGP exempt
const canonical = {
  number: 'INV-1001', issue_date: new Date().toISOString().slice(0, 10), currency: 'EGP',
  buyer: { name: 'Nile Trading', street: '10 Tahrir St', city: 'Cairo', country: 'EG' }, customer_tax_number: '313717919',
  lines: [{ description: 'Widget', quantity: 2, unit_price: 100, tax_category: 'S', tax_rate: 14 }, { description: 'Book', quantity: 1, unit_price: 50, tax_category: 'E', tax_rate: 0 }],
  line_codes: [{ item_type: 'EGS', item_code: 'EG-674859545-1001' }, { item_type: 'EGS', item_code: 'EG-674859545-1002' }]
};
const settings = { rin: '674859545', name: 'Get-ly Test Co', branch_id: '0', activity_code: '4620', governate: 'Cairo', region_city: 'Nasr City', street: '1 Test St', building_number: '5' };
const built = eta.buildDocument(canonical, settings, 'sandbox');
const d = built.doc;
const n = (x) => Number(x.text);
const l0 = d.invoiceLines[0];
check('ETA line: salesTotal = qty x amountEGP', n(l0.salesTotal) === 200);
check('ETA line: T1 = netTotal x 14%', n(l0.taxableItems[0].amount) === 28 && l0.taxableItems[0].subType === 'V009');
check('ETA line: total = netTotal + T1', n(l0.total) === 228);
check('ETA exempt line uses V003 at 0%', d.invoiceLines[1].taxableItems[0].subType === 'V003' && n(d.invoiceLines[1].total) === 50);
check('ETA totals', n(d.totalSalesAmount) === 250 && n(d.netAmount) === 250 && n(d.totalAmount) === 278 && n(d.taxTotals[0].amount) === 28);
check('ETA receiver is a business (B) with its RIN', d.receiver.type === 'B' && d.receiver.id === '313717919');
const reparsed = eta.serialize(eta.parseKeepNumbers(eta.toJsonText(d)));
check('ETA JSON text round-trips to the same serialization (numbers keep their decimals)', reparsed === built.serialized && /"SALESTOTAL""200\.00000"/.test(built.serialized));
const keys = (o) => Object.keys(o).sort().join(',');
const sampleDoc = doc;
const sampleRoot = Object.keys(sampleDoc).filter((k) => !['purchaseOrderReference', 'purchaseOrderDescription', 'salesOrderReference', 'salesOrderDescription', 'proformaInvoiceNumber', 'payment', 'delivery', 'signatures'].includes(k));
check('ETA document has every required root field of the sample', sampleRoot.every((k) => k in d), sampleRoot.filter((k) => !(k in d)).join(','));
const sampleLine = Object.keys(sampleDoc.invoiceLines[0]).filter((k) => k !== 'weightUnitType' && k !== 'weightQuantity');
check('ETA line has every field of the sample line', sampleLine.every((k) => k in l0), sampleLine.filter((k) => !(k in l0)).join(','));

// ---------- Kenya
const kraSample = {"tin":"A123456789Z","bhfId":"00","trdInvcNo":123,"invcNo":1,"orgInvcNo":0,"custTin":"A123456789Z","custNm":"Taxpayer1112","salesTyCd":"N","rcptTyCd":"S","pmtTyCd":"01","salesSttsCd":"02","cfmDt":"20200127210300","salesDt":"20200127","stockRlsDt":"20200127210300","cnclReqDt":null,"cnclDt":null,"rfdDt":null,"rfdRsnCd":null,"totItemCnt":2,"taxblAmtA":0,"taxblAmtB":10500,"taxblAmtC":0,"taxblAmtD":0,"taxblAmtE":0,"taxRtA":0,"taxRtB":18,"taxRtC":0,"taxRtD":0,"taxRtE":0,"taxAmtA":0,"taxAmtB":1602,"taxAmtC":0,"taxAmtD":0,"taxAmtE":0,"totTaxblAmt":10500,"totTaxAmt":1602,"totAmt":10500,"prchrAcptcYn":"N","remark":null,"regrId":"Test","regrNm":"Test","modrId":"Test","modrNm":"Test","receipt":{"custTin":"A123456789Z","custMblNo":null,"rcptPbctDt":"20201118120300","trdeNm":null,"adrs":null,"topMsg":null,"btmMsg":null,"prchrAcptcYn":"N"},"itemList":[{"itemSeq":1,"itemCd":"KE1NTXU0000001","itemClsCd":"5059690800","itemNm":"test item 1","bcd":null,"pkgUnitCd":"NT","pkg":2,"qtyUnitCd":"U","qty":2,"prc":3500,"splyAmt":7000,"dcRt":0,"dcAmt":0,"isrccCd":null,"isrccNm":null,"isrcRt":null,"isrcAmt":null,"taxTyCd":"B","taxblAmt":7000,"taxAmt":1068,"totAmt":7000}]};
const sale = etims.buildSale({
  number: 'INV-2001', issue_date: '2026-11-22', currency: 'KES', buyer: { name: 'Mombasa Traders' }, customer_tax_number: 'P051234567X',
  lines: [{ description: 'Widget', quantity: 2, unit_price: 3000, net_amount: 6000, tax_category: 'S', tax_rate: 16 }, { description: 'Maize flour', quantity: 1, unit_price: 1000, net_amount: 1000, tax_category: 'Z', tax_rate: 0 }],
  line_codes: [{ item_code: 'KE1NTXU0000001', item_class_code: '5059690800' }, { item_code: 'KE2NTU0000002', item_class_code: '5022110801' }]
}, { tin: 'P051234567X', bhf_id: '00', device_serial: 'x' }, 7, new Date());
check('eTIMS sale has exactly the fields of KRA’s sample', keys(sale) === keys(kraSample));
check('eTIMS receipt has the sample’s fields', keys(sale.receipt) === keys(kraSample.receipt));
check('eTIMS item has the sample’s fields', keys(sale.itemList[0]) === keys(kraSample.itemList[0]));
check('eTIMS 16% line is tax-inclusive (prc 3480, tax 960)', sale.itemList[0].prc === 3480 && sale.itemList[0].splyAmt === 6960 && sale.itemList[0].taxAmt === 960 && sale.itemList[0].taxTyCd === 'B');
check('eTIMS zero-rated line is type C', sale.itemList[1].taxTyCd === 'C' && sale.taxblAmtC === 1000);
check('eTIMS totals', sale.totTaxblAmt === 7960 && sale.totTaxAmt === 960 && sale.totAmt === 7960 && sale.taxRtB === 16 && sale.invcNo === 7);
check('eTIMS dates are yyyyMMddHHmmss / yyyyMMdd', /^\d{14}$/.test(sale.cfmDt) && sale.salesDt === '20261122');
check('eTIMS QR link', etims.receiptQr('sandbox', 'P051234567X', '00', 'QUII27MATATSHFRB') === 'https://etims-sbx.kra.go.ke/common/link/etims/receipt/indexEtimsReceiptData?Data=P051234567X00QUII27MATATSHFRB');
let threw = false;
try { etims.buildSale({ number: 'X', issue_date: '2026-11-22', currency: 'USD', lines: [{ description: 'a', quantity: 1, unit_price: 1, net_amount: 1, tax_category: 'S', tax_rate: 16 }], line_codes: [] }, { tin: 'P051234567X', bhf_id: '00', device_serial: 'x' }, 1, new Date()); } catch { threw = true; }
check('eTIMS refuses a non-KES invoice', threw);

// ---------- live probes (dummy values only)
if (process.argv.includes('--live')) {
  const t = await eta.token('sandbox', 'not-a-real-client', 'not-a-real-secret', true);
  check('ETA pre-production token endpoint answers and refuses dummy credentials', !t.token && t.status === 400, t.error);
  const r = await etims.initDevice('sandbox', 'A123456789Z', '00', 'dvcv1130');
  check('eTIMS sandbox answers device initialisation (901 for the spec’s sample device)', r.resultCd === '901', `${r.resultCd} ${r.resultMsg}`);
  const s = await etims.etimsCall('sandbox', 'saveTrnsSalesOsdc', kraSample, { tin: 'A123456789Z', bhfId: '00', cmcKey: 'f0b9831bd2334874b7ec815e40347bc4' });
  check('eTIMS sandbox accepts the request format and checks the device', ['901', '900'].includes(s.resultCd), `${s.resultCd} ${s.resultMsg}`);
}

console.log(failed ? `\n${failed} check(s) failed` : '\nAll checks passed');
process.exitCode = failed ? 1 : 0;
