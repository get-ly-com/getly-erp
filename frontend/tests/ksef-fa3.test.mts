// node --import ./tests/_alias.mjs tests/ksef-fa3.test.mts  (Node 22.6+ strips the types)
// Poland KSeF (migration 995): the FA(3) builder. The same five sample shapes were also checked against
// the official XSD (schemat_FA(3)_v1-0E.xsd, lxml) and accepted by the KSeF TEST environment on 2026-11-21.
import assert from 'node:assert/strict';
import { buildFa3, Fa3Error, rateOf, validNip, type Source } from '../lib/ksef/fa3.ts';

const seller = { nip: '5265877635', name: 'Przykładowa Spółka z o.o.', address_l1: 'ul. Kwiatowa 1', address_l2: '00-001 Warszawa' };
const L = (name: string, q: number, p: number, rate: number, category = 'S', code: string | null = null, reason: string | null = null) =>
  ({ name, quantity: q, price: p, rate, category, exemption_code: code, exemption_reason: reason });
const base = (over: Partial<Source> = {}): Source => ({
  base_currency: 'PLN',
  invoice: { id: '1', number: 'FV/1', date: '2026-11-20', due_date: '2026-12-04', currency: 'PLN', exchange_rate: 1, amount: 1000, tax_amount: 100 },
  customer: { name: 'Jan Kowalski', address: null, buyer: { vat_number: '7740001454', other_id: null, country: 'PL', street: 'ul. Polna', building: '1', city: 'Warszawa', postal_code: '00-001' } },
  lines: [L('Usługa', 2, 150.5, 23)],
  ...over
});
const now = new Date('2026-11-22T10:00:00Z');
const tag = (xml: string, name: string) => xml.match(new RegExp(`<${name}>([^<]*)</${name}>`))?.[1];

let failed = 0;
const test = (name: string, fn: () => void) => { try { fn(); console.log('ok', name); } catch (e) { failed++; console.error('FAIL', name, e); } };

test('NIP check digit', () => {
  assert.equal(validNip('5265877635'), true);
  assert.equal(validNip('5265877636'), false);
  assert.equal(validNip('123'), false);
});

test('mixed rates go to the right P_13/P_14 fields', () => {
  const r = buildFa3(seller, base({ lines: [L('A', 2, 150.5, 23), L('B', 3, 40, 5), L('C', 1, 100, 8), L('D', 1, 200, 0, 'E', null, 'art. 43 ust. 1 pkt 29'), L('E', 1, 50, 0, 'Z'), L('F', 1, 75, 0, 'O', 'np I')] }), { now });
  assert.equal(tag(r.xml, 'P_13_1'), '301.00'); assert.equal(tag(r.xml, 'P_14_1'), '69.23');
  assert.equal(tag(r.xml, 'P_13_2'), '100.00'); assert.equal(tag(r.xml, 'P_14_2'), '8.00');
  assert.equal(tag(r.xml, 'P_13_3'), '120.00'); assert.equal(tag(r.xml, 'P_14_3'), '6.00');
  assert.equal(tag(r.xml, 'P_13_7'), '200.00'); assert.equal(tag(r.xml, 'P_13_6_1'), '50.00'); assert.equal(tag(r.xml, 'P_13_8'), '75.00');
  assert.equal(tag(r.xml, 'P_15'), '929.23');
  assert.equal(tag(r.xml, 'P_19'), '1');
  assert.match(r.xml, /<RodzajFaktury>VAT<\/RodzajFaktury>/);
});

test('EU buyer in euros: KodUE + NrVatUE, 0 WDT, VAT in złoty', () => {
  const r = buildFa3(seller, base({ invoice: { ...base().invoice, currency: 'EUR', exchange_rate: 4.25 },
    customer: { name: 'Muster GmbH', address: null, buyer: { vat_number: 'DE123456789', other_id: null, country: 'DE', street: null, city: null, postal_code: null } },
    lines: [L('Maszyna', 1, 400, 0, 'Z'), L('Montaż', 1, 100, 23)] }), { now });
  assert.match(r.xml, /<KodUE>DE<\/KodUE><NrVatUE>123456789<\/NrVatUE>/);
  assert.match(r.xml, /<P_12>0 WDT<\/P_12>/);
  assert.equal(tag(r.xml, 'P_14_1W'), '97.75');
});

test('consumer without a tax id is BrakID', () => {
  const r = buildFa3(seller, base({ customer: { name: 'Anna Nowak', address: null, buyer: null } }), { now });
  assert.match(r.xml, /<BrakID>1<\/BrakID>/);
});

test('credit note is a KOR with negative differences and the KSeF number', () => {
  const r = buildFa3(seller, base({ note: { id: 'n', number: 'KOR/1', date: '2026-11-22', amount: 250, tax_amount: 25, reason: 'Rabat' },
    original_ksef_number: '5265877635-20261120-0100A0B1C2D3-4F' }), { now });
  assert.equal(r.kind, 'KOR');
  assert.equal(tag(r.xml, 'P_13_1'), '-75.25');
  assert.match(r.xml, /<NrKSeF>1<\/NrKSeF><NrKSeFFaKorygowanej>5265877635-20261120-0100A0B1C2D3-4F<\/NrKSeFFaKorygowanej>/);
  const outside = buildFa3(seller, base({ note: { id: 'n', number: 'KOR/1', date: '2026-11-22', amount: 250, tax_amount: 25, reason: null } }), { now });
  assert.match(outside.xml, /<NrKSeFN>1<\/NrKSeFN>/);
});

test('plain-English refusals', () => {
  assert.throws(() => buildFa3(seller, base({ lines: [L('X', 1, 10, 15)] }), { now }), Fa3Error);
  assert.throws(() => buildFa3({ ...seller, nip: '1234567890' }, base(), { now }), /NIP/);
  assert.throws(() => buildFa3(seller, base({ invoice: { ...base().invoice, date: '2027-01-05' } }), { now }), /future/);
  assert.throws(() => buildFa3(seller, base({ invoice: { ...base().invoice, currency: 'EUR' }, base_currency: 'EUR' }), { now }), /złoty/);
});

test('rate mapping', () => {
  assert.equal(rateOf(L('a', 1, 1, 0, 'ZX'), 'PL'), '0 EX');
  assert.equal(rateOf(L('a', 1, 1, 0, 'Z'), 'US'), '0 EX');
  assert.equal(rateOf(L('a', 1, 1, 0, 'O'), 'DE'), 'np II');
  assert.equal(rateOf(L('a', 1, 1, 23, 'S', 'oo'), 'PL'), 'oo');
});

if (failed) { console.error(`${failed} failed`); process.exitCode = 1; }
