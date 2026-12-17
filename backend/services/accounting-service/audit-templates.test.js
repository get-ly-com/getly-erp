const test = require('node:test');
const assert = require('node:assert/strict');

const TEMPLATE_ID = '33333333-3333-3333-3333-333333333333';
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
  require('./audit-templates')(app, { sendError, UUID });
  const { req, calls } = fakeReq(options);
  return { app, req, calls, sendError };
}

// --- list ---

test('GET /audit-engagement-templates lists for the tenant, ordered by name', async () => {
  const { app, req, calls } = register({ fromResult: { data: [{ id: TEMPLATE_ID, name: 'Revenue' }], error: null } });
  const res = fakeRes();
  await app.routes.get['/audit-engagement-templates'](req, res);
  assert.equal(calls.from[0].table, 'audit_engagement_templates');
  assert.ok(calls.from[0].calls.some((c) => c[0] === 'order' && c[1] === 'name'));
  assert.deepEqual(res.body, [{ id: TEMPLATE_ID, name: 'Revenue' }]);
});

// --- create ---

test('POST /audit-engagement-templates rejects a missing name before touching the database', async () => {
  const { app, req, calls } = register({ body: { steps: [{ title: 'Step 1' }] } });
  const res = fakeRes();
  await app.routes.post['/audit-engagement-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /audit-engagement-templates rejects an empty steps list', async () => {
  const { app, req, calls } = register({ body: { name: 'Inventory count', steps: [] } });
  const res = fakeRes();
  await app.routes.post['/audit-engagement-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /audit-engagement-templates rejects a step with no title', async () => {
  const { app, req, calls } = register({ body: { name: 'Inventory count', steps: [{ area: 'stock' }] } });
  const res = fakeRes();
  await app.routes.post['/audit-engagement-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /audit-engagement-templates rejects an unknown test_type on a step', async () => {
  const { app, req, calls } = register({
    body: { name: 'Inventory count', steps: [{ title: 'Count stock', test_type: 'vibes' }] }
  });
  const res = fakeRes();
  await app.routes.post['/audit-engagement-templates'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /audit-engagement-templates creates a template with a 201', async () => {
  const row = { id: TEMPLATE_ID, name: 'Inventory count', steps: [{ title: 'Count stock', area: null, test_type: null }] };
  const { app, req, calls } = register({
    fromResult: { data: [row], error: null },
    body: { name: 'Inventory count', steps: [{ title: 'Count stock' }] }
  });
  const res = fakeRes();
  await app.routes.post['/audit-engagement-templates'](req, res);
  assert.equal(calls.from[0].table, 'audit_engagement_templates');
  const insertCall = calls.from[0].calls.find((c) => c[0] === 'insert');
  assert.equal(insertCall[1][0].tenant_id, 't1');
  assert.equal(insertCall[1][0].name, 'Inventory count');
  assert.deepEqual(insertCall[1][0].steps, [{ title: 'Count stock', area: null, test_type: null }]);
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, row);
});

// --- get one ---

test('GET /audit-engagement-templates/:id rejects a malformed id before touching the database', async () => {
  const { app, req, calls } = register({ params: { id: 'nope' } });
  const res = fakeRes();
  await app.routes.get['/audit-engagement-templates/:id'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('GET /audit-engagement-templates/:id returns 404 when nothing matches', async () => {
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResult: { data: null, error: null } });
  const res = fakeRes();
  await app.routes.get['/audit-engagement-templates/:id'](req, res);
  assert.equal(res.statusCode, 404);
});

test('GET /audit-engagement-templates/:id returns the template', async () => {
  const row = { id: TEMPLATE_ID, name: 'Inventory count' };
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResult: { data: row, error: null } });
  const res = fakeRes();
  await app.routes.get['/audit-engagement-templates/:id'](req, res);
  assert.deepEqual(res.body, row);
});

// --- update ---

test('PATCH /audit-engagement-templates/:id rejects an empty update without touching the database beyond the load', async () => {
  const { app, req, calls } = register({ params: { id: TEMPLATE_ID }, body: {}, fromResult: { data: { id: TEMPLATE_ID }, error: null } });
  const res = fakeRes();
  await app.routes.patch['/audit-engagement-templates/:id'](req, res);
  assert.equal(calls.from.length, 1); // only the load, no update call
  assert.equal(res.statusCode, 400);
});

test('PATCH /audit-engagement-templates/:id renames a template', async () => {
  const row = { id: TEMPLATE_ID, name: 'Annual inventory count' };
  const { app, req, calls } = register({
    params: { id: TEMPLATE_ID },
    body: { name: 'Annual inventory count' },
    fromResult: { data: row, error: null }
  });
  const res = fakeRes();
  await app.routes.patch['/audit-engagement-templates/:id'](req, res);
  const updateCall = calls.from[1].calls.find((c) => c[0] === 'update');
  assert.equal(updateCall[1].name, 'Annual inventory count');
  assert.deepEqual(res.body, row);
});

// --- delete ---

test('DELETE /audit-engagement-templates/:id returns 404 when nothing matches', async () => {
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResult: { data: null, error: null } });
  const res = fakeRes();
  await app.routes.delete['/audit-engagement-templates/:id'](req, res);
  assert.equal(res.statusCode, 404);
});

test('DELETE /audit-engagement-templates/:id ends with 204 on success', async () => {
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResult: { data: { id: TEMPLATE_ID }, error: null } });
  const res = fakeRes();
  await app.routes.delete['/audit-engagement-templates/:id'](req, res);
  assert.equal(res.statusCode, 204);
  assert.ok(res.ended);
});

test('a database error is forwarded through sendError, not thrown', async () => {
  const { app, req } = register({ params: { id: TEMPLATE_ID }, fromResult: { data: null, error: { message: 'boom' } } });
  const res = fakeRes();
  await app.routes.get['/audit-engagement-templates/:id'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'boom' });
});
