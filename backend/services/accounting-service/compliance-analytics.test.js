const test = require('node:test');
const assert = require('node:assert/strict');

function fakeApp() {
  const routes = { get: {} };
  return {
    get(path, handler) { routes.get[path] = handler; },
    routes,
  };
}

function fakeRes() {
  const res = { statusCode: 200, body: null };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  return res;
}

// A minimal stand-in for the PostgREST query builder: .from(table) returns a chain that
// records every .eq() filter and resolves (it is itself awaitable) to { data, error } for
// that table from `tableData`.
function fakeQuery(table, tableData, calls) {
  const state = { table, filters: {} };
  const chain = {
    select() { return chain; },
    eq(column, value) { state.filters[column] = value; return chain; },
    order() { return chain; },
    then(resolve, reject) {
      calls.push({ ...state });
      const error = (tableData.errors || {})[table] || null;
      const data = error ? null : (tableData[table] || []);
      return Promise.resolve({ data, error }).then(resolve, reject);
    },
  };
  return chain;
}

function fakeReqWith(tableData = {}) {
  const calls = [];
  const req = {
    tenantId: 't1',
    params: {},
    db: {
      schema(name) {
        assert.equal(name, 'grc');
        return { from: (table) => fakeQuery(table, tableData, calls) };
      },
    },
  };
  return { req, calls };
}

function register() {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./compliance-analytics')(app, { sendError });
  return { app, sendError };
}

test('GET /governance/compliance/analytics scopes every table to the tenant', async () => {
  const { app } = register();
  const { req, calls } = fakeReqWith({
    requirements: [],
    requirement_controls: [],
    controls: [],
    control_tests: [],
    control_evidence: [],
    frameworks: [],
  });
  const res = fakeRes();
  await app.routes.get['/governance/compliance/analytics'](req, res);
  assert.equal(calls.length, 6);
  for (const call of calls) assert.equal(call.filters.tenant_id, 't1');
  assert.equal(res.statusCode, 200);
  assert.equal(res.body.overall.totalRequirements, 0);
  assert.deepEqual(res.body.byFramework, []);
});

test('GET /governance/compliance/analytics rolls up compliance by framework name', async () => {
  const { app } = register();
  const { req } = fakeReqWith({
    requirements: [{ id: 'r1', ref: 1, title: 'Item', status: 'in_progress', framework_id: 'f1' }],
    requirement_controls: [{ requirement_id: 'r1', control_id: 'c1' }],
    controls: [{ id: 'c1', ref: 1, title: 'Control', status: 'active', last_tested_on: '2026-09-01', last_result: 'pass' }],
    control_tests: [],
    control_evidence: [{ control_id: 'c1', review_by: '2027-06-01' }],
    frameworks: [{ id: 'f1', name: 'SOC 2' }],
  });
  const res = fakeRes();
  await app.routes.get['/governance/compliance/analytics'](req, res);
  assert.equal(res.statusCode, 200);
  assert.equal(res.body.byFramework.length, 1);
  assert.equal(res.body.byFramework[0].frameworkName, 'SOC 2');
  assert.equal(res.body.byFramework[0].summary.compliancePct, 100);
});

test('GET /governance/compliance/analytics surfaces a database error', async () => {
  const { app } = register();
  const { req } = fakeReqWith({ errors: { requirements: { message: 'boom', status: 500 } } });
  const res = fakeRes();
  await app.routes.get['/governance/compliance/analytics'](req, res);
  assert.equal(res.statusCode, 500);
});
