// node --import ./tests/_alias.mjs tests/gst-irp.test.mts  (Node 22.6+ strips the types)
// India GST e-invoice (migration 1025): the INV-01 builder checked against the official e-invoice JSON
// schema from einvoice1.gst.gov.in (tests/fixtures/gst-inv01-schema.json) for intra-state, inter-state,
// export, SEZ and credit-note samples; the IRP encryption (RSA app key, AES-256-ECB SEK) checked against
// an IRP stand-in that does the server side with Node crypto; and the full sign-in -> generate IRN ->
// e-way bill -> cancel flow against that stand-in.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { constants, createCipheriv, createDecipheriv, generateKeyPairSync, privateDecrypt, randomBytes } from 'node:crypto';
import { BuildError, buildInv01, ewbValidDays, isInterState } from '../lib/gstIrp/build.ts';
import type { Settings, Source } from '../lib/gstIrp/build.ts';
import { checkGstin, gstinCheckChar } from '../lib/gstIrp/states.ts';
import { aesDecrypt, aesEncrypt, authBody, decryptData, decryptSek, encryptPayload, jwtPayload, newAppKey, normalisePem } from '../lib/gstIrp/crypto.ts';
import { authenticate, cancelIrn, ewbByIrn, generateIrn, irnByDoc, irpTime, PATHS, setFetch } from '../lib/gstIrp/api.ts';
import { tooOld, toSource } from '../lib/gstIrp/map.ts';

const tests: [string, () => unknown][] = [];
const test = (name: string, fn: () => unknown) => tests.push([name, fn]);

// ---------------------------------------------------------------- a small validator for the official schema
// The NIC schema keeps the root properties at the top level (not under "properties"), uses Java-style
// "(?i)" in some patterns, and has a few keys with stray spaces; all three are handled here.
const schema = JSON.parse(readFileSync(new URL('./fixtures/gst-inv01-schema.json', import.meta.url), 'utf8').replace(/^﻿/, ''));
const trimKeys = (o: any): any => Array.isArray(o) ? o.map(trimKeys) : o && typeof o === 'object'
  ? Object.fromEntries(Object.entries(o).map(([k, v]) => [k.trim(), typeof v === 'string' && k.trim() === 'type' ? v.trim() : trimKeys(v)])) : o;
const S = trimKeys(schema);
const root = { type: 'object', required: S.required, properties: Object.fromEntries(Object.entries(S).filter(([k, v]) => !['$schema', 'Title', 'Description', 'required'].includes(k) && v && typeof v === 'object')) };

function validate(node: any, value: any, path: string, out: string[]) {
  if (!node || typeof node !== 'object') return;
  const type = String(node.type || '').toLowerCase();
  if (type === 'object') {
    if (!value || typeof value !== 'object' || Array.isArray(value)) { out.push(`${path}: not an object`); return; }
    for (const r of (node.required || []).map((x: string) => x.trim())) if (!(r in value)) out.push(`${path}.${r}: required`);
    for (const [k, v] of Object.entries(value)) {
      const child = node.properties?.[k];
      if (!child) { out.push(`${path}.${k}: not in schema`); continue; }
      validate(child, v, `${path}.${k}`, out);
    }
    return;
  }
  if (type === 'array') {
    if (!Array.isArray(value)) { out.push(`${path}: not an array`); return; }
    const item = Array.isArray(node.items) ? node.items[0] : node.items;
    value.forEach((v, i) => validate(item, v, `${path}[${i}]`, out));
    return;
  }
  if (Array.isArray(node) ) { validate(node[0], value, path, out); return; }
  if (type === 'string') {
    if (typeof value !== 'string') { out.push(`${path}: should be a string, is ${JSON.stringify(value)}`); return; }
    if (node.minLength != null && value.length < node.minLength) out.push(`${path}: shorter than ${node.minLength}`);
    if (node.maxLength != null && value.length > node.maxLength) out.push(`${path}: longer than ${node.maxLength}`);
    if (node.enum && !node.enum.includes(value)) out.push(`${path}: not one of ${node.enum}`);
    if (node.pattern) {
      let p = String(node.pattern); let flags = '';
      if (p.startsWith('(?i)')) { p = p.slice(4); flags = 'i'; }
      if (!new RegExp(p, flags).test(value)) out.push(`${path}: "${value}" doesn't match ${node.pattern}`);
    }
  } else if (type === 'number') {
    if (typeof value !== 'number' || !Number.isFinite(value)) { out.push(`${path}: should be a number, is ${JSON.stringify(value)}`); return; }
    if (node.minimum != null && value < node.minimum) out.push(`${path}: below ${node.minimum}`);
    if (node.maximum != null && value > node.maximum) out.push(`${path}: above ${node.maximum}`);
  }
}
// The root's array-valued keys (ItemList, PrecDocDtls) are written as [schema] lists in the NIC file
const fixArrays = (n: any): any => {
  if (Array.isArray(n)) return { type: 'array', items: fixArrays(n[0]) };
  if (!n || typeof n !== 'object') return n;
  const out: any = { ...n };
  if (n.properties) out.properties = Object.fromEntries(Object.entries(n.properties).map(([k, v]) => [k, fixArrays(v)]));
  if (n.items) out.items = fixArrays(Array.isArray(n.items) ? n.items[0] : n.items);
  return out;
};
const ROOT = fixArrays(root);
// RefDtls lists "required" for PrecDocDtls inside its own properties: drop that stray key
if (ROOT.properties.RefDtls?.properties?.required) delete ROOT.properties.RefDtls.properties.required;
function schemaErrors(doc: unknown): string[] { const out: string[] = []; validate(ROOT, doc, '$', out); return out; }

// ---------------------------------------------------------------- sample data
const withCheck = (first14: string) => first14 + gstinCheckChar(first14);
const SELLER_GSTIN = withCheck('29AAACG1234A1Z');   // Karnataka
const BUYER_KA = withCheck('29AABCT1332L1Z');       // Karnataka (same state)
const BUYER_MH = withCheck('27AAACR5055K1Z');       // Maharashtra
const BUYER_SEZ = withCheck('33AAFCS4521M1Z');      // Tamil Nadu SEZ unit

const settings: Settings = {
  seller: { gstin: SELLER_GSTIN, legal_name: 'Get-ly Test Traders Private Limited', trade_name: 'Getly Traders', address1: '12 MG Road',
    address2: 'Ashok Nagar', location: 'Bengaluru', pincode: '560001', state_code: '29', phone: '9876543210', email: 'accounts@example.in' },
  default_hsn: '998314', default_unit: 'NOS'
};
const lines = [
  { description: 'Steel almirah 4 door', quantity: 2, unit_price: 12500, gst_rate: 18, hsn: '94031010', unit: 'NOS' },
  { description: 'Installation service', quantity: 1, unit_price: 1500, gst_rate: 18, hsn: '998719', is_service: true },
  { description: 'Packing material "heavy"', quantity: 10, unit_price: 45.5, gst_rate: 12, hsn: '48191010', unit: 'PCS', discount: 5 }
];
const intra: Source = {
  doc_type: 'INV', number: 'INV/2026/0042', date: '2026-11-20', supply_type: 'B2B',
  buyer: { gstin: BUYER_KA, legal_name: 'Bangalore Office Supplies LLP', address1: '45 Residency Road', location: 'Bengaluru', pincode: '560025', state_code: '29', email: 'buy@example.in' },
  lines, total: null
};
const inter: Source = { ...intra, number: 'INV/2026/0043',
  buyer: { gstin: BUYER_MH, legal_name: 'Mumbai Retail Private Limited', address1: 'Plot 7, Andheri East', location: 'Mumbai', pincode: '400069', state_code: '27' },
  ewb: { distance: 985, mode: '1', vehicle_no: 'KA 01 AB 1234', vehicle_type: 'R' } };
const exportSrc: Source = { ...intra, number: 'EXP-0007', supply_type: 'EXPWOP',
  buyer: { gstin: null, legal_name: 'Dubai Furniture Trading LLC', address1: 'Sheikh Zayed Road', location: 'Dubai', pincode: null, state_code: null },
  export: { country: 'AE', currency: 'AED', port: 'INMAA1', shipping_bill_no: '1234567', shipping_bill_date: '2026-11-21' } };

test('GSTIN check digit: built samples pass, a typo fails', () => {
  assert.equal(checkGstin(SELLER_GSTIN), 'ok');
  assert.equal(checkGstin('27AAPFU0939F1ZV'), 'ok');          // a real, published GSTIN
  assert.equal(checkGstin('29AAGCB7383J1Z4'), 'ok');
  assert.equal(checkGstin(SELLER_GSTIN.slice(0, 14) + (SELLER_GSTIN[14] === 'A' ? 'B' : 'A')), 'check');
  assert.equal(checkGstin('29AAACG1234'), 'format');
  assert.equal(checkGstin('00AAACG1234A1ZX'), 'state');
});

test('intra-state B2B: CGST + SGST, valid against the official schema', () => {
  const doc: any = buildInv01(settings, intra);
  assert.deepEqual(schemaErrors(doc), []);
  assert.equal(doc.Version, '1.1');
  assert.equal(doc.DocDtls.Dt, '20/11/2026');
  assert.equal(doc.BuyerDtls.Pos, '29');
  const almirah = doc.ItemList[0];
  assert.equal(almirah.AssAmt, 25000);
  assert.equal(almirah.CgstAmt, 2250); assert.equal(almirah.SgstAmt, 2250); assert.equal(almirah.IgstAmt, 0);
  assert.equal(doc.ItemList[1].IsServc, 'Y'); assert.equal(doc.ItemList[1].Unit, undefined);
  assert.equal(doc.ItemList[2].PrdDesc, "Packing material 'heavy'");      // no double quotes allowed
  assert.equal(doc.ItemList[2].AssAmt, 450);                            // 455 - 5 discount
  assert.equal(doc.ValDtls.AssVal, 26950);
  assert.equal(doc.ValDtls.CgstVal, 2412); assert.equal(doc.ValDtls.SgstVal, 2412);
  assert.equal(doc.ValDtls.TotInvVal, 31774);
  for (const it of doc.ItemList) assert.equal(it.TotItemVal, Math.round((it.AssAmt + it.CgstAmt + it.SgstAmt + it.IgstAmt) * 100) / 100);
});

test('inter-state B2B: IGST, e-way bill details, valid against the official schema', () => {
  const doc: any = buildInv01(settings, inter);
  assert.deepEqual(schemaErrors(doc), []);
  assert.equal(doc.BuyerDtls.Pos, '27');
  assert.equal(doc.ItemList[0].IgstAmt, 4500); assert.equal(doc.ItemList[0].CgstAmt, 0);
  assert.equal(doc.ValDtls.IgstVal, 4824); assert.equal(doc.ValDtls.CgstVal, 0);
  assert.deepEqual(doc.EwbDtls, { Distance: 985, TransMode: '1', VehNo: 'KA01AB1234', VehType: 'R' });
});

test('export without tax: URP buyer, POS 96, no GST, valid against the official schema', () => {
  const doc: any = buildInv01(settings, exportSrc);
  assert.deepEqual(schemaErrors(doc), []);
  assert.equal(doc.BuyerDtls.Gstin, 'URP'); assert.equal(doc.BuyerDtls.Pos, '96'); assert.equal(doc.BuyerDtls.Stcd, '96');
  assert.equal(doc.BuyerDtls.Pin, 999999);
  assert.equal(doc.ValDtls.IgstVal, 0); assert.equal(doc.ValDtls.TotInvVal, 26950);
  assert.deepEqual(doc.ExpDtls, { ShipBNo: '1234567', ShipBDt: '21/11/2026', Port: 'INMAA1', RefClm: 'N', ForCur: 'AED', CntCode: 'AE' });
});

test('export with tax paid and SEZ with tax: always IGST, schema-valid', () => {
  const exp: any = buildInv01(settings, { ...exportSrc, supply_type: 'EXPWP' });
  assert.deepEqual(schemaErrors(exp), []);
  assert.equal(exp.ValDtls.IgstVal, 4824);
  const sez: any = buildInv01(settings, { ...intra, supply_type: 'SEZWP', buyer: { ...inter.buyer, gstin: BUYER_SEZ, state_code: '33', pincode: '600032', location: 'Chennai' } });
  assert.deepEqual(schemaErrors(sez), []);
  assert.equal(sez.ValDtls.IgstVal, 4824); assert.equal(sez.ValDtls.CgstVal, 0);
  assert.equal(isInterState('SEZWP', '29', '29'), true);     // SEZ in the same state is still IGST
  assert.equal(isInterState('B2B', '29', '29', true), true);  // IGST on intra-state flag
  assert.equal(isInterState('DEXP', '29', '29'), false);
});

test('credit note: CRN with the original invoice in RefDtls, schema-valid', () => {
  const doc: any = buildInv01(settings, { ...intra, doc_type: 'CRN', number: 'CN-0005', original: { number: 'INV/2026/0042', date: '2026-11-20' } });
  assert.deepEqual(schemaErrors(doc), []);
  assert.equal(doc.DocDtls.Typ, 'CRN');
  assert.deepEqual(doc.RefDtls, { PrecDocDtls: [{ InvNo: 'INV/2026/0042', InvDt: '20/11/2026' }] });
});

test('ERP total within one rupee becomes round-off; a bigger gap is refused', () => {
  const doc: any = buildInv01(settings, { ...intra, total: 31774.4 });
  assert.equal(doc.ValDtls.RndOffAmt, 0.4); assert.equal(doc.ValDtls.TotInvVal, 31774.4);
  assert.throws(() => buildInv01(settings, { ...intra, total: 30000 }), BuildError);
});

test('plain-English problems for bad data', () => {
  try {
    buildInv01(settings, { ...intra, number: '0INV 1', buyer: { ...intra.buyer, gstin: '29ABC', pincode: '12' },
      lines: [{ description: 'X', quantity: 1, unit_price: 10, gst_rate: 17, hsn: '12' }] });
    assert.fail('should throw');
  } catch (err: any) {
    assert.ok(err instanceof BuildError);
    const text = err.problems.join('\n');
    for (const bit of ['document number', 'buyer GSTIN', 'PIN code', 'HSN code', 'GST rate']) assert.match(text, new RegExp(bit));
  }
  // check-digit mistakes are only refused in production (sandbox test GSTINs often don't have one)
  const typo = SELLER_GSTIN.slice(0, 14) + (SELLER_GSTIN[14] === 'A' ? 'B' : 'A');
  const s2 = { ...settings, seller: { ...settings.seller, gstin: typo } };
  assert.doesNotThrow(() => buildInv01(s2, intra));
  assert.throws(() => buildInv01(s2, intra, { strict: true }), /check digit/);
});

test('e-way bill validity and 30-day reporting limit', () => {
  assert.equal(ewbValidDays(150), 1); assert.equal(ewbValidDays(200), 1); assert.equal(ewbValidDays(201), 2); assert.equal(ewbValidDays(985), 5);
  assert.equal(ewbValidDays(25, true), 2);
  const now = Date.parse('2026-11-22T06:00:00Z');
  assert.equal(tooOld('2026-10-22', now), true); assert.equal(tooOld('2026-10-23', now), false); assert.equal(tooOld('2026-11-22', now), false);
});

test('database rows map to the builder (credit note spread across invoice lines)', () => {
  const ctx: any = { settings: { ...settings.seller, environment: 'sandbox', irp: 'nic1', default_hsn: null, default_unit: 'NOS', default_is_service: false } };
  const src = {
    doc: { source_type: 'credit_note', doc_type: 'CRN', options: {} },
    invoice: { number: 'INV-1', date: '2026-11-01', currency: 'INR', subtotal: 1000, total: 1180,
      lines: [{ description: 'Widget', quantity: 10, unit_price: 100, gst_rate: 18, hsn: '84719000', unit: null }] },
    credit_note: { number: 'CN-1', date: '2026-11-05', amount: 590, tax: 90 },
    buyer: { name: 'Acme', address: '1 Road, Pune 411001', tax_number: BUYER_MH, gst: { location: 'Pune' } }
  };
  const { source } = toSource(ctx, src);
  assert.equal(source.number, 'CN-1'); assert.deepEqual(source.original, { number: 'INV-1', date: '2026-11-01' });
  assert.equal(source.lines[0].unit_price, 50); assert.equal(source.buyer.pincode, '411001'); assert.equal(source.buyer.state_code, '27');
  const doc: any = buildInv01(settings, source);
  assert.deepEqual(schemaErrors(doc), []);
  assert.equal(doc.ValDtls.TotInvVal, 590); assert.equal(doc.ValDtls.IgstVal, 90);
});

// ---------------------------------------------------------------- crypto
const { publicKey, privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048, publicKeyEncoding: { type: 'spki', format: 'pem' }, privateKeyEncoding: { type: 'pkcs8', format: 'pem' } });
const aesEnc = (key: Buffer, data: Buffer) => { const c = createCipheriv('aes-256-ecb', key, null); return Buffer.concat([c.update(data), c.final()]).toString('base64'); };
const aesDec = (key: Buffer, b64: string) => { const d = createDecipheriv('aes-256-ecb', key, null); return Buffer.concat([d.update(Buffer.from(b64, 'base64')), d.final()]); };

test('AES-256-ECB with PKCS#7 matches the NIST SP 800-38A ECB-AES256 vector', () => {
  const key = Buffer.from('603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4', 'hex');
  const plain = Buffer.from('6bc1bee22e409f96e93d7e117393172a', 'hex');
  const cipher = Buffer.from(aesEncrypt(key, plain), 'base64');
  assert.equal(cipher.subarray(0, 16).toString('hex'), 'f3eed1bdb5d2a03c064b5a7e3db181f8');   // first block from SP 800-38A F.1.5
  assert.equal(cipher.length, 32);                                                            // + one block of PKCS#7 padding
  assert.deepEqual(aesDecrypt(key, cipher.toString('base64')), plain);
});

test('sign-in body: RSA PKCS#1 v1.5 of base64(JSON) that the IRP side can read', () => {
  const appKey = newAppKey();
  assert.equal(appKey.length, 32);
  const body = authBody(publicKey, 'API_TEST', 'Secret@123', appKey);
  const decrypted = privateDecrypt({ key: privateKey, padding: constants.RSA_PKCS1_PADDING }, Buffer.from(body.Data, 'base64')).toString('utf8');
  const json = JSON.parse(Buffer.from(decrypted, 'base64').toString('utf8'));
  assert.deepEqual(json, { UserName: 'API_TEST', Password: 'Secret@123', AppKey: appKey.toString('base64'), ForceRefreshAccessToken: true });
  // the bare base64 body of the key (as some portals hand it out) works too
  const bare = publicKey.replace(/-----[A-Z ]+-----/g, '').replace(/\s/g, '');
  assert.match(normalisePem(bare), /^-----BEGIN PUBLIC KEY-----\n/);
  assert.ok(authBody(bare, 'a', 'b', appKey).Data.length > 300);
});

test('SEK and payloads: decrypt the SEK with the app key, then payloads both ways', () => {
  const appKey = newAppKey(); const sek = randomBytes(32);
  assert.deepEqual(decryptSek(appKey, aesEnc(appKey, sek)), sek);
  const payload = { Irn: 'a'.repeat(64), CnlRsn: '1' };
  const sent = encryptPayload(sek, payload);
  assert.deepEqual(JSON.parse(aesDec(sek, sent.Data).toString('utf8')), payload);
  assert.deepEqual(decryptData(sek, aesEnc(sek, Buffer.from(JSON.stringify(payload)))), payload);
  assert.deepEqual(decryptData(sek, aesEnc(sek, Buffer.from(Buffer.from(JSON.stringify(payload)).toString('base64')))), payload);
  const jwt = `eyJhbGciOiJSUzI1NiJ9.${Buffer.from(JSON.stringify({ data: '{"Irn":"x"}' })).toString('base64url')}.sig`;
  assert.deepEqual(jwtPayload(jwt), { data: '{"Irn":"x"}' });
});

// ---------------------------------------------------------------- the flow against an IRP stand-in
test('sign in, generate IRN, duplicate lookup, e-way bill and cancel against an IRP stand-in', async () => {
  const sek = randomBytes(32);
  const seen: { url: string; headers: any; body: any }[] = [];
  const irn = 'b'.repeat(64);
  setFetch((async (url: any, init: any) => {
    const headers = init.headers; const body = init.body ? JSON.parse(init.body) : null;
    seen.push({ url: String(url), headers, body });
    const ok = (data: unknown) => new Response(JSON.stringify({ Status: 1, Data: aesEnc(sek, Buffer.from(JSON.stringify(data))) }));
    const u = String(url);
    if (u.endsWith(PATHS.auth)) {
      const json = JSON.parse(Buffer.from(privateDecrypt({ key: privateKey, padding: constants.RSA_PKCS1_PADDING }, Buffer.from(body.Data, 'base64')).toString('utf8'), 'base64').toString('utf8'));
      if (json.Password !== 'Secret@123') return new Response(JSON.stringify({ Status: 0, ErrorDetails: [{ ErrorCode: '108', ErrorMessage: 'Invalid login credentials.' }] }));
      return new Response(JSON.stringify({ Status: 1, Data: { ClientId: 'C', UserName: json.UserName, AuthToken: 'TOKEN1', Sek: aesEnc(Buffer.from(json.AppKey, 'base64'), sek), TokenExpiry: '2026-11-22 18:30:00' } }));
    }
    assert.equal(headers.AuthToken, 'TOKEN1');
    const inv = body ? JSON.parse(aesDec(sek, body.Data).toString('utf8')) : null;
    if (u.endsWith(PATHS.generate)) {
      if (inv.DocDtls.No === 'DUP-1') return new Response(JSON.stringify({ Status: 0, ErrorDetails: [{ ErrorCode: '2150', ErrorMessage: 'Duplicate IRN' }], InfoDtls: [{ InfCd: 'DUPIRN', Desc: { AckNo: 1, AckDt: '2026-11-22 10:00:00', Irn: irn } }] }));
      return ok({ AckNo: 112010036563310, AckDt: '2026-11-22 10:15:00', Irn: irn, SignedInvoice: 'h.p.s', SignedQRCode: 'h.q.s', Status: 'ACT', EwbNo: null });
    }
    if (u.includes('irnbydocdetails')) return ok({ AckNo: 1, AckDt: '2026-11-22 10:00:00', Irn: irn, SignedInvoice: 'h.p.s', SignedQRCode: 'h.q.s' });
    if (u.endsWith(PATHS.ewb)) return ok({ EwbNo: 141008536543, EwbDt: '2026-11-22 10:20:00', EwbValidTill: '2026-11-27 23:59:00' });
    if (u.endsWith(PATHS.cancel)) return ok({ Irn: inv.Irn, CancelDate: '2026-11-22 11:00:00' });
    return new Response('not found', { status: 404 });
  }) as any);
  try {
    const creds = { client_id: 'CID', client_secret: 'CSECRET', api_user: 'API_TEST', api_password: 'Secret@123', gstin: SELLER_GSTIN, public_key: publicKey };
    const bad = await authenticate('sandbox', 'nic1', { ...creds, api_password: 'wrong' });
    assert.equal(bad.ok, false); assert.match(bad.errors[0].plain, /Invalid login credentials/);
    const auth = await authenticate('sandbox', 'nic1', creds);
    assert.equal(auth.ok, true);
    assert.equal(Buffer.from(auth.data!.sek, 'base64').toString('hex'), sek.toString('hex'));
    assert.equal(auth.data!.expires_at, '2026-11-22T13:00:00.000Z');
    assert.equal(seen[1].headers.client_id, 'CID'); assert.equal(seen[1].headers.Gstin, SELLER_GSTIN); assert.equal(seen[1].headers.user_name, 'API_TEST');
    assert.match(seen[1].url, /^https:\/\/einv1api\.gstsandbox\.nic\.in\/eivital\/v1\.04\/auth$/);
    assert.equal(seen[1].headers['client-id'], 'CID');

    const doc = buildInv01(settings, inter);
    const gen = await generateIrn('sandbox', 'nic1', creds, auth.data!, doc);
    assert.equal(gen.ok, true); assert.equal(gen.data!.Irn, irn); assert.equal(gen.data!.SignedQRCode, 'h.q.s');

    const dup = await generateIrn('sandbox', 'nic1', creds, auth.data!, { ...doc, DocDtls: { Typ: 'INV', No: 'DUP-1', Dt: '20/11/2026' } });
    assert.equal(dup.ok, false); assert.equal(dup.errors[0].code, '2150'); assert.equal(dup.info[0].Desc.Irn, irn);
    const found = await irnByDoc('sandbox', 'nic1', creds, auth.data!, 'INV', 'DUP-1', '20/11/2026');
    assert.equal(found.data!.Irn, irn);
    assert.match(seen.at(-1)!.url, /irnbydocdetails\?doctype=INV&docnum=DUP-1&docdate=20%2F11%2F2026$/);

    const ewb = await ewbByIrn('sandbox', 'nic1', creds, auth.data!, { Irn: irn, Distance: 985, TransMode: '1', VehNo: 'KA01AB1234', VehType: 'R' });
    assert.equal(String(ewb.data!.EwbNo), '141008536543');
    assert.equal(irpTime(ewb.data!.EwbValidTill), '2026-11-27T18:29:00.000Z');

    const cnl = await cancelIrn('sandbox', 'nic1', creds, auth.data!, irn, '2', 'Data entry mistake');
    assert.equal(cnl.ok, true); assert.equal(cnl.data!.Irn, irn);
  } finally {
    setFetch(null);
  }
});

let failed = 0;
for (const [name, fn] of tests) {
  try { await fn(); console.log(`ok   ${name}`); } catch (err: any) { failed++; console.log(`FAIL ${name}\n     ${err?.stack || err}`); }
}
console.log(`${tests.length - failed}/${tests.length} passed`);
if (failed) process.exit(1);
