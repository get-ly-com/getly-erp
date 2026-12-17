// Contract risk scoring routes: a deterministic risk score per contract, built entirely from data
// that already lives in revenue.contracts, revenue.contract_obligations and the clause library
// (accounting.contract_clause_links / revenue.clauses, see ./contracts.js). No new tables -- nothing
// was missing to compute this from. Scoring rules live in ./contract-risk-calc.js (no DB access there,
// so they're unit-testable on their own).
//
// RLS roles: anyone who can read a tenant's contracts (owner, admin, accountant, viewer -- the same
// set revenue.require_reader already allows) can read risk scores. There is no write surface here.
const { computeContractRisk } = require('./contract-risk-calc');

const DATE = /^\d{4}-\d{2}-\d{2}$/;
const CONTRACT_FIELDS = 'id, number, title, counterparty, customer_id, vendor_id, status, value, currency, '
  + 'start_date, end_date, notice_days, auto_renew, renewal_months';
const MIN_SCORE_MAX = 100;

const todayIso = () => new Date().toISOString().slice(0, 10);

const parseAsOf = (value) => {
  if (value === undefined || value === null || value === '') return todayIso();
  if (!DATE.test(String(value))) throw Object.assign(new Error('as_of must be YYYY-MM-DD'), { status: 400 });
  return value;
};

const parseMinScore = (value) => {
  if (value === undefined || value === null || value === '') return 0;
  const n = Number(value);
  if (!Number.isInteger(n) || n < 0 || n > MIN_SCORE_MAX) {
    throw Object.assign(new Error(`min_score must be a whole number from 0 to ${MIN_SCORE_MAX}`), { status: 400 });
  }
  return n;
};

// Group clause link rows by contract_id into title+category text arrays, keyed off the clause library.
function buildClauseTextIndex(linkRows, clauseRows) {
  const clauseById = new Map((clauseRows || []).map((c) => [c.id, c]));
  const index = new Map();
  for (const link of linkRows || []) {
    const clause = clauseById.get(link.clause_id);
    if (!clause) continue;
    const texts = index.get(link.contract_id) || [];
    texts.push(clause.title || '', clause.category || '');
    index.set(link.contract_id, texts);
  }
  return index;
}

// Count open obligations whose due_date is before asOf, keyed by contract_id.
function buildOverdueCountIndex(obligationRows, asOf) {
  const index = new Map();
  for (const row of obligationRows || []) {
    if (row.status !== 'open' || !row.due_date || row.due_date >= asOf) continue;
    index.set(row.contract_id, (index.get(row.contract_id) || 0) + 1);
  }
  return index;
}

// Other contracts' values for the same counterparty (customer_id or vendor_id), keyed by that id.
function buildHistoryIndex(contractRows) {
  const index = new Map();
  for (const row of contractRows || []) {
    const key = row.customer_id || row.vendor_id;
    if (!key || typeof row.value !== 'number') continue;
    const list = index.get(key) || [];
    list.push({ id: row.id, value: row.value });
    index.set(key, list);
  }
  return index;
}

function historyFor(historyIndex, contract) {
  const key = contract.customer_id || contract.vendor_id;
  if (!key) return [];
  return (historyIndex.get(key) || [])
    .filter((entry) => entry.id !== contract.id)
    .map((entry) => entry.value);
}

function riskForContract(contract, { clauseTextIndex, overdueCountIndex, historyIndex, asOf }) {
  const result = computeContractRisk({
    contract,
    asOf,
    clauseTexts: clauseTextIndex.get(contract.id) || [],
    overdueObligationCount: overdueCountIndex.get(contract.id) || 0,
    historicalValues: historyFor(historyIndex, contract),
  });
  return {
    contract_id: contract.id,
    number: contract.number,
    title: contract.title,
    counterparty: contract.counterparty,
    status: contract.status,
    value: contract.value,
    currency: contract.currency,
    ...result,
  };
}

module.exports = function registerContractRisk(app, { sendError }) {
  const revenue = (req) => req.db.schema('revenue');
  const contracts = (req) => revenue(req).from('contracts');
  const clauses = (req) => revenue(req).from('clauses');
  const obligations = (req) => revenue(req).from('contract_obligations');
  const links = (req) => req.db.schema('accounting').from('contract_clause_links');

  const notFound = (what) => Object.assign(new Error(`${what} not found`), { status: 404 });

  // Everything this tenant needs to score every one of its contracts, fetched once each.
  const loadTenantData = async (req) => {
    const { data: contractRows, error: contractError } = await contracts(req).select(CONTRACT_FIELDS)
      .eq('tenant_id', req.tenantId);
    if (contractError) throw contractError;

    const { data: linkRows, error: linkError } = await links(req).select('contract_id, clause_id')
      .eq('tenant_id', req.tenantId);
    if (linkError) throw linkError;

    const clauseIds = [...new Set((linkRows || []).map((row) => row.clause_id))];
    let clauseRows = [];
    if (clauseIds.length) {
      const { data, error } = await clauses(req).select('id, title, category')
        .eq('tenant_id', req.tenantId).in('id', clauseIds);
      if (error) throw error;
      clauseRows = data || [];
    }

    const { data: obligationRows, error: obligationError } = await obligations(req)
      .select('contract_id, status, due_date')
      .eq('tenant_id', req.tenantId);
    if (obligationError) throw obligationError;

    return { contractRows: contractRows || [], linkRows: linkRows || [], clauseRows, obligationRows: obligationRows || [] };
  };

  // Risk scores for every contract in the tenant, highest risk first.
  app.get('/contracts/risk', async (req, res) => {
    try {
      const asOf = parseAsOf(req.query.as_of);
      const minScore = parseMinScore(req.query.min_score);
      const { contractRows, linkRows, clauseRows, obligationRows } = await loadTenantData(req);

      const clauseTextIndex = buildClauseTextIndex(linkRows, clauseRows);
      const overdueCountIndex = buildOverdueCountIndex(obligationRows, asOf);
      const historyIndex = buildHistoryIndex(contractRows);

      const scored = contractRows
        .map((contract) => riskForContract(contract, { clauseTextIndex, overdueCountIndex, historyIndex, asOf }))
        .filter((row) => row.score >= minScore)
        .sort((a, b) => b.score - a.score || a.number - b.number);

      res.json({ as_of: asOf, min_score: minScore, contracts: scored });
    } catch (error) {
      sendError(res, error);
    }
  });

  // Risk score for one contract, with its full factor breakdown.
  app.get('/contracts/:id/risk', async (req, res) => {
    try {
      const asOf = parseAsOf(req.query.as_of);
      const { data: contract, error } = await contracts(req).select(CONTRACT_FIELDS)
        .eq('tenant_id', req.tenantId).eq('id', req.params.id).maybeSingle();
      if (error) throw error;
      if (!contract) throw notFound('Contract');

      const { data: linkRows, error: linkError } = await links(req).select('contract_id, clause_id')
        .eq('tenant_id', req.tenantId).eq('contract_id', contract.id);
      if (linkError) throw linkError;
      const clauseIds = [...new Set((linkRows || []).map((row) => row.clause_id))];
      let clauseRows = [];
      if (clauseIds.length) {
        const { data, error: clauseError } = await clauses(req).select('id, title, category')
          .eq('tenant_id', req.tenantId).in('id', clauseIds);
        if (clauseError) throw clauseError;
        clauseRows = data || [];
      }

      const { data: obligationRows, error: obligationError } = await obligations(req)
        .select('contract_id, status, due_date')
        .eq('tenant_id', req.tenantId).eq('contract_id', contract.id);
      if (obligationError) throw obligationError;

      let historicalValues = [];
      const counterpartyKey = contract.customer_id || contract.vendor_id;
      if (counterpartyKey) {
        const column = contract.customer_id ? 'customer_id' : 'vendor_id';
        const { data: historyRows, error: historyError } = await contracts(req).select('id, value')
          .eq('tenant_id', req.tenantId).eq(column, counterpartyKey).neq('id', contract.id)
          .not('value', 'is', null);
        if (historyError) throw historyError;
        historicalValues = (historyRows || []).map((row) => row.value).filter((v) => typeof v === 'number');
      }

      const clauseTextIndex = buildClauseTextIndex(linkRows, clauseRows);
      const overdueCountIndex = buildOverdueCountIndex(obligationRows, asOf);
      const result = computeContractRisk({
        contract,
        asOf,
        clauseTexts: clauseTextIndex.get(contract.id) || [],
        overdueObligationCount: overdueCountIndex.get(contract.id) || 0,
        historicalValues,
      });

      res.json({
        contract_id: contract.id,
        number: contract.number,
        title: contract.title,
        counterparty: contract.counterparty,
        status: contract.status,
        value: contract.value,
        currency: contract.currency,
        as_of: asOf,
        ...result,
      });
    } catch (error) {
      sendError(res, error);
    }
  });
};
