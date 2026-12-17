const test = require('node:test');
const assert = require('node:assert/strict');

function fakeApp() {
  const routes = { get: {}, post: {}, delete: {} };
  return {
    get(path, handler) { routes.get[path] = handler; },
    post(path, handler) { routes.post[path] = handler; },
    delete(path, handler) { routes.delete[path] = handler; },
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
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  require('./compliance-gap')(app, { sendError, UUID });
  return { app, sendError };
}

test('GET /governance/compliance/gap-analysis scopes every table to the tenant', async () => {
  const { app } = register();
  const { req, calls } = fakeReqWith({
    requirements: [],
    requirement_controls: [],
    controls: [],
    control_tests: [],
    control_evidence: [],
  });
  const res = fakeRes();
  await app.routes.get['/governance/compliance/gap-analysis'](req, res);
  assert.equal(calls.length, 5);
  for (const call of calls) assert.equal(call.filters.tenant_id, 't1');
  assert.equal(res.statusCode, 200);
  assert.equal(res.body.summary.totalRequirements, 0);
});

test('GET /governance/compliance/gap-analysis reports a gap for an unmapped requirement', async () => {
  const { app } = register();
  const { req } = fakeReqWith({
    requirements: [{ id: 'r1', ref: 1, title: 'Quarterly review', status: 'in_progress', framework_id: 'f1' }],
    requirement_controls: [],
    controls: [],
    control_tests: [],
    control_evidence: [],
  });
  const res = fakeRes();
  await app.routes.get['/governance/compliance/gap-analysis'](req, res);
  assert.equal(res.body.summary.requirementsWithGap, 1);
  assert.equal(res.body.requirements[0].gapReasons[0].code, 'no_control_mapped');
});

test('GET /governance/compliance/gap-analysis surfaces a database error', async () => {
  const { app } = register();
  const { req } = fakeReqWith({ errors: { requirements: { message: 'boom', status: 500 } } });
  const res = fakeRes();
  await app.routes.get['/governance/compliance/gap-analysis'](req, res);
  assert.equal(res.statusCode, 500);
});

test('GET /governance/compliance/gap-analysis/frameworks/:frameworkId rejects a malformed id', async () => {
  const { app } = register();
  const { req } = fakeReqWith({});
  req.params = { frameworkId: 'nope' };
  const res = fakeRes();
  await app.routes.get['/governance/compliance/gap-analysis/frameworks/:frameworkId'](req, res);
  assert.equal(res.statusCode, 400);
});

test('GET /governance/compliance/gap-analysis/frameworks/:frameworkId scopes down to that framework', async () => {
  const { app } = register();
  const frameworkId = '11111111-1111-1111-1111-111111111111';
  const otherFrameworkId = '22222222-2222-2222-2222-222222222222';
  const { req } = fakeReqWith({
    requirements: [
      { id: 'r1', ref: 1, title: 'In scope', status: 'in_progress', framework_id: frameworkId },
      { id: 'r2', ref: 2, title: 'Other framework', status: 'in_progress', framework_id: otherFrameworkId },
    ],
    requirement_controls: [{ requirement_id: 'r1', control_id: 'c1' }],
    controls: [
      { id: 'c1', ref: 1, title: 'Mapped control', status: 'active', last_tested_on: '2026-09-01', last_result: 'pass' },
      { id: 'c2', ref: 2, title: 'Unrelated control', status: 'active', last_tested_on: null, last_result: null },
    ],
    control_tests: [],
    control_evidence: [{ control_id: 'c1', review_by: '2027-06-01' }],
  });
  req.params = { frameworkId };
  const res = fakeRes();
  await app.routes.get['/governance/compliance/gap-analysis/frameworks/:frameworkId'](req, res);
  assert.equal(res.body.requirements.length, 1);
  assert.equal(res.body.requirements[0].id, 'r1');
  assert.equal(res.body.controls.length, 1);
  assert.equal(res.body.controls[0].id, 'c1');
});
