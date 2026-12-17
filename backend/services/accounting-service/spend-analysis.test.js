const test = require('node:test');
const assert = require('node:assert/strict');
const { dateRange, positiveInt, SpendError } = require('./spend-analysis');

function reqWith(query) {
  return { query };
}

test('dateRange accepts a valid from/to pair', () => {
  const { from, to } = dateRange(reqWith({ from: '2026-01-01', to: '2026-01-31' }));
  assert.equal(from, '2026-01-01');
  assert.equal(to, '2026-01-31');
});

test('dateRange rejects a missing from date', () => {
  assert.throws(() => dateRange(reqWith({ to: '2026-01-31' })), SpendError);
});

test('dateRange rejects a missing to date', () => {
  assert.throws(() => dateRange(reqWith({ from: '2026-01-01' })), SpendError);
});

test('dateRange rejects a malformed date', () => {
  assert.throws(() => dateRange(reqWith({ from: '01/01/2026', to: '2026-01-31' })), SpendError);
});

test('dateRange rejects from after to', () => {
  assert.throws(() => dateRange(reqWith({ from: '2026-02-01', to: '2026-01-01' })), SpendError);
});

test('dateRange allows from equal to to (a single day)', () => {
  const { from, to } = dateRange(reqWith({ from: '2026-01-15', to: '2026-01-15' }));
  assert.equal(from, to);
});

test('positiveInt returns the fallback when nothing is given', () => {
  assert.equal(positiveInt(undefined, 5), 5);
  assert.equal(positiveInt('', 5), 5);
});

test('positiveInt parses a valid integer string', () => {
  assert.equal(positiveInt('10', 5), 10);
});

test('positiveInt rejects zero', () => {
  assert.throws(() => positiveInt('0', 5), SpendError);
});

test('positiveInt rejects a negative number', () => {
  assert.throws(() => positiveInt('-3', 5), SpendError);
});

test('positiveInt rejects a non-integer', () => {
  assert.throws(() => positiveInt('2.5', 5), SpendError);
});

test('positiveInt rejects non-numeric text', () => {
  assert.throws(() => positiveInt('abc', 5), SpendError);
});

// --- Route-level behaviour: register the module against a fake express app and a fake
// supabase-style RPC client, so the summary/concentration/maverick/savings-opportunities
// endpoints are exercised end to end without a real database. ---

function fakeApp() {
  const routes = {};
  return {
    get(path, handler) {
      routes[path] = handler;
    },
    routes
  };
}

function fakeLedgerReturning(data, error = null) {
  return () => ({
    rpc: async (fn, params) => ({ data: typeof data === 'function' ? data(fn, params) : data, error })
  });
}

function fakeRes() {
  const res = { statusCode: 200, body: null };
  res.status = (code) => {
    res.statusCode = code;
    return res;
  };
  res.json = (body) => {
    res.body = body;
    return res;
  };
  return res;
}

test('GET /spend-analysis/summary calls spend_summary and returns its result', async () => {
  const app = fakeApp();
  const ledger = fakeLedgerReturning((fn, params) => {
    assert.equal(fn, 'spend_summary');
    assert.equal(params.p_from, '2026-01-01');
    assert.equal(params.p_to, '2026-01-31');
    return { total_spend: 100 };
  });
  const sendError = () => { throw new Error('sendError should not be called'); };
  require('./spend-analysis')(app, { ledger, sendError });

  const req = { tenantId: 't1', query: { from: '2026-01-01', to: '2026-01-31' } };
  const res = fakeRes();
  await app.routes['/spend-analysis/summary'](req, res);
  assert.deepEqual(res.body, { total_spend: 100 });
});

test('GET /spend-analysis/vendor-concentration passes top_n through, default 5', async () => {
  const app = fakeApp();
  const ledger = fakeLedgerReturning((fn, params) => {
    assert.equal(fn, 'spend_vendor_concentration');
    assert.equal(params.p_top_n, 5);
    return { top_n: 5 };
  });
  const sendError = () => { throw new Error('sendError should not be called'); };
  require('./spend-analysis')(app, { ledger, sendError });

  const req = { tenantId: 't1', query: { from: '2026-01-01', to: '2026-01-31' } };
  const res = fakeRes();
  await app.routes['/spend-analysis/vendor-concentration'](req, res);
  assert.deepEqual(res.body, { top_n: 5 });
});

test('GET /spend-analysis/maverick reports a bad date range through sendError, not a throw', async () => {
  const app = fakeApp();
  const ledger = fakeLedgerReturning(null);
  let caught = null;
  const sendError = (res, error) => { caught = error; res.status(400).json({ error: error.message }); };
  require('./spend-analysis')(app, { ledger, sendError });

  const req = { tenantId: 't1', query: { from: 'not-a-date', to: '2026-01-31' } };
  const res = fakeRes();
  await app.routes['/spend-analysis/maverick'](req, res);
  assert.ok(caught instanceof SpendError);
  assert.equal(res.statusCode, 400);
});

test('GET /spend-analysis/savings-opportunities rejects min_vendors below 2', async () => {
  const app = fakeApp();
  const ledger = fakeLedgerReturning(null);
  let caught = null;
  const sendError = (res, error) => { caught = error; res.status(400).json({ error: error.message }); };
  require('./spend-analysis')(app, { ledger, sendError });

  const req = { tenantId: 't1', query: { from: '2026-01-01', to: '2026-01-31', min_vendors: '1' } };
  const res = fakeRes();
  await app.routes['/spend-analysis/savings-opportunities'](req, res);
  assert.ok(caught instanceof SpendError);
  assert.equal(res.statusCode, 400);
});

test('GET /spend-analysis/savings-opportunities forwards a database error via sendError', async () => {
  const app = fakeApp();
  const ledger = () => ({ rpc: async () => ({ data: null, error: { code: '42501', message: 'denied' } }) });
  let caught = null;
  const sendError = (res, error) => { caught = error; res.status(403).json({ error: 'denied' }); };
  require('./spend-analysis')(app, { ledger, sendError });

  const req = { tenantId: 't1', query: { from: '2026-01-01', to: '2026-01-31' } };
  const res = fakeRes();
  await app.routes['/spend-analysis/savings-opportunities'](req, res);
  assert.equal(caught.code, '42501');
  assert.equal(res.statusCode, 403);
});
