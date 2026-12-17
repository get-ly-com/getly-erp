const test = require('node:test');
const assert = require('node:assert/strict');

const TEMPLATE_ID = '44444444-4444-4444-4444-444444444444';
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function fakeApp() {
  const routes = { get: {}, post: {}, patch: {}, delete: {} };
  return {
    get(path, handler) { routes.get[path] = handler; },
    post(path, handler) { routes.post[path] = handler; },
    patch(path, handler) { routes.patch[path] = handler; },
    delete(path, handler) { routes.delete[path] = handler; },
    routes
  };
}

function fakeRes() {
  const res = { statusCode: 200, body: null, ended: false };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  res.end = () => { res.ended = true; return res; };
  return res;
}

function fakeQuery({ data = null, error = null } = {}, calls) {
  const record = (name, ...args) => { calls.push([name, ...args]); return query; };
  const query = {
    select: (...a) => record('select', ...a),
    eq: (...a) => record('eq', ...a),
    order: (...a) => record('order', ...a),
    insert: (...a) => record('insert', ...a),
    update: (...a) => record('update', ...a),
    delete: (...a) => record('delete'),
    maybeSingle: async () => ({ data, error }),
    single: async () => ({ data, error }),
    then: (resolve, reject) => Promise.resolve({ data, error }).then(resolve, reject)
  };
  return query;
}

function fakeReq({ fromResults = {}, body = {}, params = {}, query = {} } = {}) {
  const calls = { from: [], schema: [] };
  const req = {
    tenantId: 't1',
    body,
    params,
    query,
    db: {
      schema(name) {
        calls.schema.push(name);
        assert.equal(name, 'compliance');
        return {
          from(table) {
            const tableCalls = [];
            calls.from.push({ table, calls: tableCalls });
            const result = fromResults[table] !== undefined ? fromResults[table] : fromResults;
            return fakeQuery(result, tableCalls);
          }
        };
      }
    }
  };
  return { req, calls };
}

function register(options) {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./sox-report-templates')(app, { sendError, UUID });
  const { req, calls } = fakeReq(options);
  return { app, req, calls, sendError };
}

// --- list ---

test('GET /sox-report-templates lists for the tenant, ordered by name', async () => {
  const { app, req, calls } = register({ fromResults: { data: [{ id: TEMPLATE_ID, name: 'Q3 Certification' }], error: null } });
  const res = fakeRes();
  await app.routes.get['/sox-report-templates'](req, res);
  assert.equal(calls.from[0].table, 'sox_report_templates');
  assert.ok(calls.from[0].calls.some((c) => c[0] === 'order' && c[1] === 'name'));
  assert.deepEqual(res.body, [{ id: TEMPLATE_ID, name: 'Q3 Certification' }]);
});

// --- create ---

test('POST /sox-report-templates rejects a missing name before touching the database', async () => {
  const { app, req, calls } = register({
    body: { report_type: 'quarterly_certification', sections: [{ title: 'Payroll' }] }
  });
  const res = fakeRes();
  await app.routes.post['/sox-report-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /sox-report-templates rejects an unknown report_type', async () => {
  const { app, req, calls } = register({
    body: { name: 'Q3', report_type: 'vibes_report', sections: [{ title: 'Payroll' }] }
  });
  const res = fakeRes();
  await app.routes.post['/sox-report-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /sox-report-templates rejects an empty sections list', async () => {
  const { app, req, calls } = register({
    body: { name: 'Q3', report_type: 'quarterly_certification', sections: [] }
  });
  const res = fakeRes();
  await app.routes.post['/sox-report-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /sox-report-templates creates a template with a 201', async () => {
  const row = {
    id: TEMPLATE_ID,
    name: 'Q3 Management Certification',
    report_type: 'quarterly_certification',
    sections: [{ title: 'Payroll', process: 'Payroll', control_type: null }]
  };
  const { app, req, calls } = register({
    fromResults: { data: [row], error: null },
    body: {
      name: 'Q3 Management Certification',
      report_type: 'quarterly_certification',
      sections: [{ title: 'Payroll', process: 'Payroll' }]
    }
  });
  const res = fakeRes();
  await app.routes.post['/sox-report-templates'](req, res);
  assert.equal(calls.from[0].table, 'sox_report_templates');
  const insertCall = calls.from[0].calls.find((c) => c[0] === 'insert');
  assert.equal(insertCall[1][0].tenant_id, 't1');
  assert.equal(insertCall[1][0].name, 'Q3 Management Certification');
  assert.deepEqual(insertCall[1][0].sections, [{ title: 'Payroll', process: 'Payroll', control_type: null }]);
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, row);
});

// --- get one ---

test('GET /sox-report-templates/:id rejects a malformed id before touching the database', async () => {
  const { app, req, calls } = register({ params: { id: 'nope' } });
  const res = fakeRes();
  await app.routes.get['/sox-report-templates/:id'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('GET /sox-report-templates/:id returns 404 when nothing matches', async () => {
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResults: { data: null, error: null } });
  const res = fakeRes();
  await app.routes.get['/sox-report-templates/:id'](req, res);
  assert.equal(res.statusCode, 404);
});

// --- update ---

test('PATCH /sox-report-templates/:id rejects an empty update without an update call', async () => {
  const { app, req, calls } = register({
    params: { id: TEMPLATE_ID }, body: {}, fromResults: { data: { id: TEMPLATE_ID }, error: null }
  });
  const res = fakeRes();
  await app.routes.patch['/sox-report-templates/:id'](req, res);
  assert.equal(calls.from.length, 1); // only the load, no update call
  assert.equal(res.statusCode, 400);
});

test('PATCH /sox-report-templates/:id renames a template', async () => {
  const row = { id: TEMPLATE_ID, name: 'Annual Management Certification' };
  const { app, req, calls } = register({
    params: { id: TEMPLATE_ID },
    body: { name: 'Annual Management Certification' },
    fromResults: { data: row, error: null }
  });
  const res = fakeRes();
  await app.routes.patch['/sox-report-templates/:id'](req, res);
  const updateCall = calls.from[1].calls.find((c) => c[0] === 'update');
  assert.equal(updateCall[1].name, 'Annual Management Certification');
  assert.deepEqual(res.body, row);
});

// --- delete ---

test('DELETE /sox-report-templates/:id ends with 204 on success', async () => {
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResults: { data: { id: TEMPLATE_ID }, error: null } });
  const res = fakeRes();
  await app.routes.delete['/sox-report-templates/:id'](req, res);
  assert.equal(res.statusCode, 204);
  assert.ok(res.ended);
});

// --- report generation ---

test('GET /sox-report-templates/:id/report rejects a missing period', async () => {
  const { app, req } = register({
    params: { id: TEMPLATE_ID },
    query: {},
    fromResults: { data: { id: TEMPLATE_ID, name: 'Q3', report_type: 'quarterly_certification', sections: [{ title: 'Payroll', process: 'Payroll', control_type: null }] }, error: null }
  });
  const res = fakeRes();
  await app.routes.get['/sox-report-templates/:id/report'](req, res);
  assert.equal(res.statusCode, 400);
});

test('GET /sox-report-templates/:id/report assembles a report from controls and runs', async () => {
  const template = {
    id: TEMPLATE_ID, name: 'Q3 Management Certification', report_type: 'quarterly_certification',
    sections: [{ title: 'Payroll', process: 'Payroll', control_type: null }]
  };
  const controls = [{ id: 'c1', code: 'PAY-01', name: 'Payroll control', process: 'Payroll', control_type: 'preventive', owner_role: null, owner_name: null, status: 'active' }];
  const runs = [{ id: 'r1', control_id: 'c1', result: 'pass', tested_at: '2026-08-01T00:00:00Z', exception_count: 0, exceptions: [] }];

  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./sox-report-templates')(app, { sendError, UUID });

  const { req } = fakeReq({
    params: { id: TEMPLATE_ID },
    query: { period_start: '2026-07-01', period_end: '2026-09-30' },
    fromResults: { sox_report_templates: { data: template, error: null }, sox_controls: { data: controls, error: null }, sox_test_runs: { data: runs, error: null } }
  });
  const res = fakeRes();
  await app.routes.get['/sox-report-templates/:id/report'](req, res);

  assert.equal(res.statusCode, 200);
  assert.equal(res.body.sections[0].passCount, 1);
  assert.equal(res.body.certificationSummary.totalControlsInScope, 1);
});

test('a database error is forwarded through sendError, not thrown', async () => {
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResults: { data: null, error: { message: 'boom' } } });
  const res = fakeRes();
  await app.routes.get['/sox-report-templates/:id'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'boom' });
});
