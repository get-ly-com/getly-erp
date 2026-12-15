// Pure XBRL instance-document generation for the minimal taxonomy-mapping feature (migration 6352).
//
// Scope, deliberately narrow: this builds a well-formed XBRL instance document tagging a curated set
// of ~24 common IFRS/US-GAAP concepts (accounting.xbrl_taxonomy_elements) with totals pulled from the
// tenant's own balance sheet / profit-and-loss figures. It is NOT a compliance tool:
//   - the full IFRS and US-GAAP taxonomies have thousands of elements; only the ones seeded by
//     migration 6352 can ever be tagged here;
//   - there is no linkbase (presentation/calculation/definition/label) and no inline-XBRL (iXBRL)
//     HTML rendering, only a plain XBRL instance document;
//   - the document is not validated against the real taxonomy XSDs, only checked for being
//     well-formed XML by this module's caller (see xbrl.js and the tests here).
// A company publishing a real statutory XBRL filing needs a real preparer/validator on top of this;
// this gives them a working starting point reusing figures they already have, not a filing.
//
// No database or network calls here - every input is a plain object/array the caller (xbrl.js)
// already fetched from accounting.balance_sheet() / accounting.profit_and_loss() and the tenant's
// own mappings/taxonomy rows. That keeps this fully unit-testable.

const FRAMEWORKS = ['ifrs-full', 'us-gaap'];
const CURRENCY_RE = /^[A-Z]{3}$/;
const DATE_RE = /^\d{4}-\d{2}-\d{2}$/;
const DEFAULT_DECIMALS = 2;

const SCHEMA_REF = {
  'ifrs-full': {
    prefix: 'ifrs-full',
    uri: 'https://xbrl.ifrs.org/taxonomy/2023-03-23/ifrs-full',
    href: 'https://xbrl.ifrs.org/taxonomy/2023-03-23/full_ifrs/full_ifrs-cor_2023-03-23.xsd',
  },
  'us-gaap': {
    prefix: 'us-gaap',
    uri: 'http://fasb.org/us-gaap/2023',
    href: 'https://xbrl.fasb.org/us-gaap/2023/elts/us-gaap-2023.xsd',
  },
};

const badRequest = (message) => Object.assign(new Error(message), { status: 400 });

function escapeXml(value) {
  return String(value)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

function normalizeFramework(value) {
  const framework = String(value || '').trim();
  if (!FRAMEWORKS.includes(framework)) throw badRequest(`framework must be one of ${FRAMEWORKS.join(', ')}`);
  return framework;
}

function normalizeCurrency(value) {
  const currency = String(value || 'USD').trim().toUpperCase();
  if (!CURRENCY_RE.test(currency)) throw badRequest('currency must be a 3-letter code');
  return currency;
}

function normalizePeriod(periodStart, periodEnd) {
  if (!DATE_RE.test(periodStart || '')) throw badRequest('period_start must be YYYY-MM-DD');
  if (!DATE_RE.test(periodEnd || '')) throw badRequest('period_end must be YYYY-MM-DD');
  if (periodStart > periodEnd) throw badRequest('period_start must be on or before period_end');
  return { periodStart, periodEnd };
}

// Rounds to 2dp the way the rest of accounting-service does, avoiding float drift.
function round2(value) {
  return Math.round((Number(value) + Number.EPSILON) * 100) / 100;
}

// lines: [{account_id, code, name, amount}, ...] - the flattened shape of one statement's accounts,
// as accounting.balance_sheet()/profit_and_loss() return them (see xbrl.js for the flattening).
// mappingsByAccount: Map(account_id -> concept_key).
// Sums every account's amount onto the concept_key it is mapped to; an account with no mapping is
// skipped and reported back so the caller can tell the preparer what is still unmapped.
function aggregateByConcept(lines, mappingsByAccount) {
  const totals = new Map(); // concept_key -> amount
  const unmapped = [];
  for (const line of lines || []) {
    const conceptKey = mappingsByAccount.get(line.account_id);
    if (!conceptKey) {
      unmapped.push({ account_id: line.account_id, code: line.code, name: line.name });
      continue;
    }
    totals.set(conceptKey, round2((totals.get(conceptKey) || 0) + Number(line.amount || 0)));
  }
  return { totals, unmapped };
}

function buildContextXml(id, entityId, entityScheme, period) {
  const periodXml = period.instant
    ? `<xbrli:instant>${escapeXml(period.instant)}</xbrli:instant>`
    : `<xbrli:startDate>${escapeXml(period.startDate)}</xbrli:startDate><xbrli:endDate>${escapeXml(period.endDate)}</xbrli:endDate>`;
  return [
    `  <xbrli:context id="${id}">`,
    '    <xbrli:entity>',
    `      <xbrli:identifier scheme="${escapeXml(entityScheme)}">${escapeXml(entityId)}</xbrli:identifier>`,
    '    </xbrli:entity>',
    `    <xbrli:period>${periodXml}</xbrli:period>`,
    '  </xbrli:context>',
  ].join('\n');
}

// Builds a minimal, well-formed XBRL instance document. taxonomyElements is expected to already be
// filtered to the chosen framework: [{concept_key, qname, period_type, statement}, ...].
function buildXbrlDocument({
  tenantId,
  framework,
  currency,
  periodStart,
  periodEnd,
  decimals = DEFAULT_DECIMALS,
  balanceSheetLines = [],
  profitAndLossLines = [],
  mappings = [],
  taxonomyElements = [],
}) {
  if (!tenantId) throw badRequest('tenantId is required');
  const fw = normalizeFramework(framework);
  const ccy = normalizeCurrency(currency);
  const { periodStart: from, periodEnd: to } = normalizePeriod(periodStart, periodEnd);

  const elementByConceptKey = new Map(
    taxonomyElements.filter((e) => e.taxonomy === undefined || e.taxonomy === fw).map((e) => [e.concept_key, e])
  );
  const mappingsByAccount = new Map(mappings.map((m) => [m.account_id, m.concept_key]));

  const bs = aggregateByConcept(balanceSheetLines, mappingsByAccount);
  const pl = aggregateByConcept(profitAndLossLines, mappingsByAccount);

  const entityScheme = 'https://erpjoy.com/xbrl/tenant';
  const contexts = [
    buildContextXml('instant', tenantId, entityScheme, { instant: to }),
    buildContextXml('duration', tenantId, entityScheme, { startDate: from, endDate: to }),
  ];

  const facts = [];
  const taggedConcepts = [];
  for (const [conceptKey, amount] of [...bs.totals, ...pl.totals]) {
    const element = elementByConceptKey.get(conceptKey);
    if (!element) continue; // no taxonomy element seeded for this concept/framework - skip rather than emit an untagged fact
    const contextRef = element.period_type === 'instant' ? 'instant' : 'duration';
    const formatted = amount.toFixed(decimals);
    facts.push(`  <${element.qname} contextRef="${contextRef}" unitRef="currency" decimals="${decimals}">${escapeXml(formatted)}</${element.qname}>`);
    taggedConcepts.push({ concept_key: conceptKey, qname: element.qname, amount, context: contextRef });
  }

  const schema = SCHEMA_REF[fw];
  const xml = [
    '<?xml version="1.0" encoding="UTF-8"?>',
    `<xbrli:xbrl xmlns:xbrli="http://www.xbrl.org/2003/instance" xmlns:link="http://www.xbrl.org/2003/linkbase" xmlns:xlink="http://www.w3.org/1999/xlink" xmlns:iso4217="http://www.xbrl.org/2003/iso4217" xmlns:${schema.prefix}="${schema.uri}">`,
    `  <link:schemaRef xlink:type="simple" xlink:href="${escapeXml(schema.href)}"/>`,
    ...contexts,
    `  <xbrli:unit id="currency"><xbrli:measure>iso4217:${ccy}</xbrli:measure></xbrli:unit>`,
    ...facts,
    '</xbrli:xbrl>',
  ].join('\n');

  return {
    xml,
    framework: fw,
    currency: ccy,
    period: { start: from, end: to },
    taggedConcepts,
    unmappedAccounts: [...bs.unmapped, ...pl.unmapped],
  };
}

module.exports = {
  FRAMEWORKS,
  escapeXml,
  normalizeFramework,
  normalizeCurrency,
  normalizePeriod,
  round2,
  aggregateByConcept,
  buildXbrlDocument,
};
