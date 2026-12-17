const test = require('node:test');
const assert = require('node:assert/strict');

const TEMPLATE_ID = '33333333-3333-3333-3333-333333333333';
const FRAMEWORK_ID = '44444444-4444-4444-4444-444444444444';
const REQUIREMENT_ID = '55555555-5555-5555-5555-555555555555';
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

function fakeReq({ fromResult = {}, body = {}, params = {}, query = {} } = {}) {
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
            return fakeQuery(fromResult, tableCalls);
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
  require('./compliance-report-templates')(app, { sendError, UUID });
  const { req, calls } = fakeReq(options);
  return { app, req, calls, sendError };
}

// --- list ---

test('GET /compliance-report-templates lists for the tenant, ordered by name', async () => {
  const { app, req, calls } = register({ fromResult: { data: [{ id: TEMPLATE_ID, name: 'Quarterly Board Report' }], error: null } });
  const res = fakeRes();
  await app.routes.get['/compliance-report-templates'](req, res);
  assert.equal(calls.from[0].table, 'report_templates');
  assert.ok(calls.from[0].calls.some((c) => c[0] === 'order' && c[1] === 'name'));
  assert.deepEqual(res.body, [{ id: TEMPLATE_ID, name: 'Quarterly Board Report' }]);
});

// --- create ---

test('POST /compliance-report-templates rejects a missing name before touching the database', async () => {
  const { app, req, calls } = register({ body: { sections: [{ title: 'Section 1' }] } });
  const res = fakeRes();
  await app.routes.post['/compliance-report-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /compliance-report-templates rejects an empty sections list', async () => {
  const { app, req, calls } = register({ body: { name: 'Quarterly Board Report', sections: [] } });
  const res = fakeRes();
  await app.routes.post['/compliance-report-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /compliance-report-templates rejects a section with no title', async () => {
  const { app, req, calls } = register({ body: { name: 'Quarterly Board Report', sections: [{ framework_id: FRAMEWORK_ID }] } });
  const res = fakeRes();
  await app.routes.post['/compliance-report-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /compliance-report-templates rejects a malformed framework_id on a section', async () => {
  const { app, req, calls } = register({
    body: { name: 'Quarterly Board Report', sections: [{ title: 'Framework overview', framework_id: 'nope' }] }
  });
  const res = fakeRes();
  await app.routes.post['/compliance-report-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /compliance-report-templates rejects a malformed id inside requirement_ids', async () => {
  const { app, req, calls } = register({
    body: { name: 'Quarterly Board Report', sections: [{ title: 'Framework overview', requirement_ids: ['nope'] }] }
  });
  const res = fakeRes();
  await app.routes.post['/compliance-report-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /compliance-report-templates rejects more than 50 sections', async () => {
  const sections = Array.from({ length: 51 }, (_, i) => ({ title: `Section ${i}` }));
  const { app, req, calls } = register({ body: { name: 'Quarterly Board Report', sections } });
  const res = fakeRes();
  await app.routes.post['/compliance-report-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /compliance-report-templates creates a template with a 201', async () => {
  const row = {
    id: TEMPLATE_ID,
    name: 'Quarterly Board Report',
    sections: [{ title: 'Framework overview', framework_id: FRAMEWORK_ID, requirement_ids: [REQUIREMENT_ID], control_ids: [], note: null }]
  };
  const { app, req, calls } = register({
    fromResult: { data: [row], error: null },
    body: {
      name: 'Quarterly Board Report',
      sections: [{ title: 'Framework overview', framework_id: FRAMEWORK_ID, requirement_ids: [REQUIREMENT_ID] }]
    }
  });
  const res = fakeRes();
  await app.routes.post['/compliance-report-templates'](req, res);
  assert.equal(calls.from[0].table, 'report_templates');
  const insertCall = calls.from[0].calls.find((c) => c[0] === 'insert');
  assert.equal(insertCall[1][0].tenant_id, 't1');
  assert.equal(insertCall[1][0].name, 'Quarterly Board Report');
  assert.deepEqual(insertCall[1][0].sections, [
    { title: 'Framework overview', framework_id: FRAMEWORK_ID, requirement_ids: [REQUIREMENT_ID], control_ids: [], note: null }
  ]);
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, row);
});

// --- get one ---

test('GET /compliance-report-templates/:id rejects a malformed id before touching the database', async () => {
  const { app, req, calls } = register({ params: { id: 'nope' } });
  const res = fakeRes();
  await app.routes.get['/compliance-report-templates/:id'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('GET /compliance-report-templates/:id returns 404 when nothing matches', async () => {
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResult: { data: null, error: null } });
  const res = fakeRes();
  await app.routes.get['/compliance-report-templates/:id'](req, res);
  assert.equal(res.statusCode, 404);
});

test('GET /compliance-report-templates/:id returns the template', async () => {
  const row = { id: TEMPLATE_ID, name: 'Quarterly Board Report' };
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResult: { data: row, error: null } });
  const res = fakeRes();
  await app.routes.get['/compliance-report-templates/:id'](req, res);
  assert.deepEqual(res.body, row);
});

// --- update ---

test('PATCH /compliance-report-templates/:id rejects an empty update without touching the database beyond the load', async () => {
  const { app, req, calls } = register({ params: { id: TEMPLATE_ID }, body: {}, fromResult: { data: { id: TEMPLATE_ID }, error: null } });
  const res = fakeRes();
  await app.routes.patch['/compliance-report-templates/:id'](req, res);
  assert.equal(calls.from.length, 1); // only the load, no update call
  assert.equal(res.statusCode, 400);
});

test('PATCH /compliance-report-templates/:id renames a template', async () => {
  const row = { id: TEMPLATE_ID, name: 'Annual Board Report' };
  const { app, req, calls } = register({
    params: { id: TEMPLATE_ID },
    body: { name: 'Annual Board Report' },
    fromResult: { data: row, error: null }
  });
  const res = fakeRes();
  await app.routes.patch['/compliance-report-templates/:id'](req, res);
  const updateCall = calls.from[1].calls.find((c) => c[0] === 'update');
  assert.equal(updateCall[1].name, 'Annual Board Report');
  assert.deepEqual(res.body, row);
});

// --- delete ---

test('DELETE /compliance-report-templates/:id returns 404 when nothing matches', async () => {
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResult: { data: null, error: null } });
  const res = fakeRes();
  await app.routes.delete['/compliance-report-templates/:id'](req, res);
  assert.equal(res.statusCode, 404);
});

test('DELETE /compliance-report-templates/:id ends with 204 on success', async () => {
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResult: { data: { id: TEMPLATE_ID }, error: null } });
  const res = fakeRes();
  await app.routes.delete['/compliance-report-templates/:id'](req, res);
  assert.equal(res.statusCode, 204);
  assert.ok(res.ended);
});

test('a database error is forwarded through sendError, not thrown', async () => {
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResult: { data: null, error: { message: 'boom' } } });
  const res = fakeRes();
  await app.routes.get['/compliance-report-templates/:id'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'boom' });
});
