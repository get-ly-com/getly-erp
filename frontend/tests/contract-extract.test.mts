import assert from 'node:assert/strict';
import { test } from 'node:test';
import { extractContract, parseDate, HIGH, toReviewForm, isConfident } from '../lib/contractExtract.ts';

const MSA = `MASTER SERVICES AGREEMENT

This Master Services Agreement (the "Agreement") is made on 1 March 2024 (the "Effective Date")
between Acme Trading LLC ("Customer") and Blue Wave Cleaning Services FZE ("Supplier").

1. Term. This Agreement shall commence on the Effective Date and continue until 28 February 2025.
Thereafter it shall automatically renew for successive periods of twelve (12) months unless either party
gives not less than sixty (60) days' written notice of non-renewal.

2. Fees. The Customer shall pay the Supplier a total of AED 120,000.00 per year.

3. Governing law. This Agreement is governed by the laws of the Emirate of Dubai.`;

const NDA = `MUTUAL NON-DISCLOSURE AGREEMENT
This Agreement is entered into as of 2023-06-15 by and between Northwind Ltd and Contoso Inc.
This Agreement will remain in force for a period of 2 years from the Effective Date.
This Agreement shall be governed by and construed in accordance with the laws of England and Wales.`;

test('parses common date shapes and rejects impossible dates', () => {
  assert.equal(parseDate('1 March 2024'), '2024-03-01');
  assert.equal(parseDate('March 1, 2024'), '2024-03-01');
  assert.equal(parseDate('1st of March, 2024'), '2024-03-01');
  assert.equal(parseDate('2024-03-01'), '2024-03-01');
  assert.equal(parseDate('01/03/2024'), '2024-03-01');
  assert.equal(parseDate('31 February 2024'), null);
  assert.equal(parseDate('soon'), null);
});

test('reads an MSA: parties, dates, renewal, notice, value and law', () => {
  const r = extractContract(MSA);
  assert.equal(r.title.value, 'Master Services Agreement');
  assert.equal(r.counterparty.value, 'Blue Wave Cleaning Services FZE');
  assert.deepEqual(r.parties.value, ['Acme Trading LLC', 'Blue Wave Cleaning Services FZE']);
  assert.equal(r.start_date.value, '2024-03-01');
  assert.equal(r.end_date.value, '2025-02-28');
  assert.equal(r.auto_renew.value, true);
  assert.equal(r.renewal_months.value, 12);
  assert.equal(r.notice_days.value, 60);
  assert.equal(r.value.value, 120000);
  assert.equal(r.currency.value, 'AED');
  assert.equal(r.governing_law.value, 'Emirate of Dubai');
  assert.ok(r.start_date.confidence >= HIGH);
  assert.ok(r.notice_days.evidence?.includes('sixty (60) days'));
});

test('reads an NDA: kind, term in years gives the end date, no money', () => {
  const r = extractContract(NDA);
  assert.equal(r.kind.value, 'nda');
  assert.equal(r.start_date.value, '2023-06-15');
  assert.equal(r.end_date.value, '2025-06-14');
  assert.ok(r.end_date.confidence < HIGH, 'a computed end date needs a human look');
  assert.equal(r.auto_renew.value, false);
  assert.equal(r.value.value, null);
  assert.equal(r.governing_law.value, 'England and Wales');
});

test('uses our company name to pick the other side', () => {
  const r = extractContract(MSA, { ourNames: ['Blue Wave Cleaning Services FZE'] });
  assert.equal(r.counterparty.value, 'Acme Trading LLC');
  assert.equal(r.counterparty.confidence >= HIGH, true);
  assert.equal(r.kind.value, 'customer');
});

test('text with no words is flagged for OCR, not guessed', () => {
  const r = extractContract('   \n  ');
  assert.equal(r.needs_ocr, true);
  assert.equal(r.counterparty.value, null);
  assert.equal(r.start_date.value, null);
});

test('never invents a value: unknown fields stay null with zero confidence', () => {
  const r = extractContract('Some letter about lunch on Friday.');
  for (const key of ['counterparty', 'start_date', 'end_date', 'notice_days', 'value', 'governing_law'] as const) {
    assert.equal(r[key].value, null, key);
    assert.equal(r[key].confidence, 0, key);
  }
});

test('notice in months is turned into days', () => {
  const r = extractContract('Either party may terminate on three (3) months written notice.');
  assert.equal(r.notice_days.value, 90);
});


test('review form is filled from what we read, title falls back to the file name', () => {
  const f = toReviewForm(extractContract(NDA), 'northwind_nda-2023.pdf');
  assert.equal(f.title, 'Mutual Non-Disclosure Agreement');
  assert.equal(f.start_date, '2023-06-15');
  assert.equal(f.value, '');
  assert.equal(toReviewForm({}, 'old_supply-deal.docx').title, 'old supply deal');
});

test('only clear reads count as safe to accept in one click', () => {
  assert.equal(isConfident(extractContract(MSA, { ourNames: ['Blue Wave Cleaning Services FZE'] })), true);
  assert.equal(isConfident(extractContract(MSA)), false, 'we were not sure which side is us');
  assert.equal(isConfident(extractContract(NDA)), false, 'end date was worked out from the term');
  assert.equal(isConfident(extractContract('')), false);
});
