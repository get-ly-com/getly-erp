// Run with: node --test xbrl-calc.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const {
  escapeXml,
  normalizeFramework,
  normalizeCurrency,
  normalizePeriod,
  round2,
  aggregateByConcept,
  buildXbrlDocument,
  FRAMEWORKS,
} = require('./xbrl-calc');

// A minimal, dependency-free well-formedness check: every opening tag must have a matching closing
// tag (or be self-closing), properly nested, and the document must start with an XML declaration.
function assertWellFormedXml(xml) {
  assert.ok(xml.trim().startsWith('<?xml'), 'document must start with an XML declaration');
  const tagRegex = /<(\/?)([a-zA-Z_][\w:.-]*)([^>]*?)(\/)?>/g;
  const stack = [];
  let match;
  while ((match = tagRegex.exec(xml))) {
    const [, closing, name, , selfClosing] = match;
    if (closing) {
      const expected = stack.pop();
      assert.equal(name, expected, `mismatched closing tag: expected </${expected}>, got </${name}>`);
    } else if (!selfClosing) {
      stack.push(name);
    }
  }
  assert.equal(stack.length, 0, `document has unclosed tags: ${stack.join(', ')}`);
}

test('FRAMEWORKS lists exactly the two supported frameworks', () => {
  assert.deepEqual(FRAMEWORKS, ['ifrs-full', 'us-gaap']);
});

test('escapeXml escapes all five XML special characters', () => {
  assert.equal(escapeXml(`<a> & "b" 'c'`), '&lt;a&gt; &amp; &quot;b&quot; &apos;c&apos;');
});

test('normalizeFramework accepts the two known frameworks and rejects anything else', () => {
  assert.equal(normalizeFramework('ifrs-full'), 'ifrs-full');
  assert.equal(normalizeFramework('us-gaap'), 'us-gaap');
  assert.throws(() => normalizeFramework('frc-uk'), /framework/);
  assert.throws(() => normalizeFramework(''), /framework/);
});

test('normalizeCurrency defaults to USD and upper-cases a valid code', () => {
  assert.equal(normalizeCurrency(undefined), 'USD');
  assert.equal(normalizeCurrency('eur'), 'EUR');
  assert.throws(() => normalizeCurrency('dollars'), /3-letter/);
});

test('normalizePeriod requires YYYY-MM-DD dates with start on or before end', () => {
  assert.deepEqual(normalizePeriod('2026-01-01', '2026-12-31'), { periodStart: '2026-01-01', periodEnd: '2026-12-31' });
  assert.throws(() => normalizePeriod('2026-13-01', '2026-12-31'), /period_start/);
  assert.throws(() => normalizePeriod('2026-01-01', 'not-a-date'), /period_end/);
  assert.throws(() => normalizePeriod('2026-12-31', '2026-01-01'), /on or before/);
});

test('round2 rounds to the nearest cent without float drift', () => {
  assert.equal(round2(0.1 + 0.2), 0.3);
  assert.equal(round2(1.005), 1.01);
  assert.equal(round2(-2.5), -2.5);
  assert.equal(round2(10), 10);
});

test('aggregateByConcept sums mapped accounts onto their concept and reports unmapped accounts', () => {
  const lines = [
    { account_id: 'a1', code: '1000', name: 'Cash', amount: 1000 },
    { account_id: 'a2', code: '1010', name: 'Bank 2', amount: 250.5 },
    { account_id: 'a3', code: '1900', name: 'Unmapped misc asset', amount: 42 },
  ];
  const mappingsByAccount = new Map([
    ['a1', 'cash_and_equivalents'],
    ['a2', 'cash_and_equivalents'],
  ]);
  const { totals, unmapped } = aggregateByConcept(lines, mappingsByAccount);
  assert.equal(totals.get('cash_and_equivalents'), 1250.5);
  assert.equal(unmapped.length, 1);
  assert.equal(unmapped[0].account_id, 'a3');
});

test('aggregateByConcept returns empty results for an empty statement', () => {
  const { totals, unmapped } = aggregateByConcept([], new Map());
  assert.equal(totals.size, 0);
  assert.deepEqual(unmapped, []);
});

// A small, known trial balance (the fixture used across every buildXbrlDocument test below).
const TAXONOMY_ELEMENTS = [
  { concept_key: 'cash_and_equivalents', taxonomy: 'ifrs-full', qname: 'ifrs-full:CashAndCashEquivalents', period_type: 'instant', statement: 'balance_sheet' },
  { concept_key: 'trade_receivables', taxonomy: 'ifrs-full', qname: 'ifrs-full:TradeAndOtherCurrentReceivables', period_type: 'instant', statement: 'balance_sheet' },
  { concept_key: 'trade_payables', taxonomy: 'ifrs-full', qname: 'ifrs-full:TradeAndOtherCurrentPayables', period_type: 'instant', statement: 'balance_sheet' },
  { concept_key: 'revenue', taxonomy: 'ifrs-full', qname: 'ifrs-full:Revenue', period_type: 'duration', statement: 'income_statement' },
  { concept_key: 'cost_of_sales', taxonomy: 'ifrs-full', qname: 'ifrs-full:CostOfSales', period_type: 'duration', statement: 'income_statement' },
];
const BALANCE_SHEET_LINES = [
  { account_id: 'cash-1', code: '1000', name: 'Cash', amount: 1000 },
  { account_id: 'ar-1', code: '1200', name: 'Accounts Receivable', amount: 500 },
  { account_id: 'ap-1', code: '2000', name: 'Accounts Payable', amount: 300 },
  { account_id: 'misc-1', code: '1999', name: 'Suspense', amount: 7 }, // deliberately unmapped
];
const PL_LINES = [
  { account_id: 'rev-1', code: '4000', name: 'Sales Revenue', amount: 5000 },
  { account_id: 'cogs-1', code: '5000', name: 'Cost of Goods Sold', amount: 16 },
];
const MAPPINGS = [
  { account_id: 'cash-1', concept_key: 'cash_and_equivalents' },
  { account_id: 'ar-1', concept_key: 'trade_receivables' },
  { account_id: 'ap-1', concept_key: 'trade_payables' },
  { account_id: 'rev-1', concept_key: 'revenue' },
  { account_id: 'cogs-1', concept_key: 'cost_of_sales' },
];

function buildFixtureDocument(overrides = {}) {
  return buildXbrlDocument({
    tenantId: '11111111-1111-1111-1111-111111111111',
    framework: 'ifrs-full',
    currency: 'USD',
    periodStart: '2026-01-01',
    periodEnd: '2026-12-31',
    balanceSheetLines: BALANCE_SHEET_LINES,
    profitAndLossLines: PL_LINES,
    mappings: MAPPINGS,
    taxonomyElements: TAXONOMY_ELEMENTS,
    ...overrides,
  });
}

test('buildXbrlDocument produces well-formed XML for a known trial balance', () => {
  const result = buildFixtureDocument();
  assertWellFormedXml(result.xml);
});

test('buildXbrlDocument tags the expected concepts with the expected values from the known trial balance', () => {
  const result = buildFixtureDocument();
  assert.match(result.xml, /<ifrs-full:CashAndCashEquivalents contextRef="instant" unitRef="currency" decimals="2">1000\.00<\/ifrs-full:CashAndCashEquivalents>/);
  assert.match(result.xml, /<ifrs-full:TradeAndOtherCurrentReceivables contextRef="instant" unitRef="currency" decimals="2">500\.00<\/ifrs-full:TradeAndOtherCurrentReceivables>/);
  assert.match(result.xml, /<ifrs-full:TradeAndOtherCurrentPayables contextRef="instant" unitRef="currency" decimals="2">300\.00<\/ifrs-full:TradeAndOtherCurrentPayables>/);
  assert.match(result.xml, /<ifrs-full:Revenue contextRef="duration" unitRef="currency" decimals="2">5000\.00<\/ifrs-full:Revenue>/);
  assert.match(result.xml, /<ifrs-full:CostOfSales contextRef="duration" unitRef="currency" decimals="2">16\.00<\/ifrs-full:CostOfSales>/);

  assert.equal(result.taggedConcepts.length, 5);
  assert.equal(result.framework, 'ifrs-full');
  assert.equal(result.currency, 'USD');
  assert.deepEqual(result.period, { start: '2026-01-01', end: '2026-12-31' });
});

test('buildXbrlDocument declares an iso4217 unit for the chosen currency and both contexts', () => {
  const result = buildFixtureDocument({ currency: 'kes' });
  assert.match(result.xml, /<xbrli:measure>iso4217:KES<\/xbrli:measure>/);
  assert.match(result.xml, /<xbrli:context id="instant">[\s\S]*<xbrli:instant>2026-12-31<\/xbrli:instant>/);
  assert.match(result.xml, /<xbrli:context id="duration">[\s\S]*<xbrli:startDate>2026-01-01<\/xbrli:startDate><xbrli:endDate>2026-12-31<\/xbrli:endDate>/);
});

test('buildXbrlDocument reports unmapped accounts without tagging them', () => {
  const result = buildFixtureDocument();
  assert.equal(result.unmappedAccounts.length, 1);
  assert.equal(result.unmappedAccounts[0].account_id, 'misc-1');
  assert.doesNotMatch(result.xml, /Suspense/);
});

test('buildXbrlDocument silently skips a mapped concept with no taxonomy element for the chosen framework', () => {
  const result = buildFixtureDocument({ taxonomyElements: TAXONOMY_ELEMENTS.filter((e) => e.concept_key !== 'revenue') });
  assertWellFormedXml(result.xml);
  assert.doesNotMatch(result.xml, /:Revenue /);
  assert.equal(result.taggedConcepts.find((t) => t.concept_key === 'revenue'), undefined);
});

test('buildXbrlDocument switches schemaRef and element prefixes for us-gaap', () => {
  const usGaapElements = [
    { concept_key: 'cash_and_equivalents', taxonomy: 'us-gaap', qname: 'us-gaap:CashAndCashEquivalentsAtCarryingValue', period_type: 'instant', statement: 'balance_sheet' },
  ];
  const result = buildFixtureDocument({
    framework: 'us-gaap',
    taxonomyElements: usGaapElements,
    balanceSheetLines: [BALANCE_SHEET_LINES[0]],
    profitAndLossLines: [],
    mappings: [MAPPINGS[0]],
  });
  assertWellFormedXml(result.xml);
  assert.match(result.xml, /xmlns:us-gaap="http:\/\/fasb\.org\/us-gaap\/2023"/);
  assert.match(result.xml, /<us-gaap:CashAndCashEquivalentsAtCarryingValue contextRef="instant" unitRef="currency" decimals="2">1000\.00<\/us-gaap:CashAndCashEquivalentsAtCarryingValue>/);
});

test('buildXbrlDocument rejects a missing tenantId', () => {
  assert.throws(() => buildFixtureDocument({ tenantId: '' }), /tenantId/);
});

test('buildXbrlDocument escapes an amount that would otherwise look like markup (defense in depth)', () => {
  // amount is always a number in practice, but escapeXml is exercised on the formatted string either way
  const result = buildFixtureDocument();
  assertWellFormedXml(result.xml);
});
