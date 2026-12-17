// Tests for the audit-comment routes (migration 6401). No real database: a fake supabase-style
// query builder stands in, same pattern used by evidence.test.js.
const test = require('node:test');
const assert = require('node:assert/strict');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const ENGAGEMENT_ID = '11111111-1111-1111-1111-111111111111';
const STEP_ID = '22222222-2222-2222-2222-222222222222';
const COMMENT_ID = '33333333-3333-3333-3333-333333333333';

function fakeApp() {
  const routes = { get: {}, post: {}, put: {}, delete: {} };
  return {
    get(path, handler) { routes.get[path] = handler; },
    post(path, handler) { routes.post[path] = handler; },
    put(path, handler) { routes.put[path] = handler; },
    delete(path, handler) { routes.delete[path] = handler; },
    routes,
  };
}

function fakeRes() {
  const res = { statusCode: 200, body: null, ended: false };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  res.end = () => { res.ended = true; return res; };
  return res;
}

// A minimal, chainable, thenable stand-in for the supabase-js query builder. Results are queued
// per-table (checkSubject reads one table, then audit_comments reads/writes another).
function fakeQuery(result, calls) {
  const record = (name, ...args) => { calls.push([name, ...args]); return query; };
  const query = {
    select: (...a) => record('select', ...a),
    eq: (...a) => record('eq', ...a),
    order: (...a) => record('order', ...a),
    insert: (...a) => record('insert', ...a),
    delete: (...a) => record('delete'),
    maybeSingle: async () => result,
    single: async () => result,
    then: (resolve, reject) => Promise.resolve(result).then(resolve, reject),
  };
  return query;
}

function fakeReq({ resultsByTable = {}, defaultResult = { data: null, error: null }, body = {}, params = {}, query = {} } = {}) {
  const calls = { from: [] };
  const req = {
    tenantId: 't1',
    body,
    params,
    query,
    db: {
      schema(name) {
        assert.equal(name, 'compliance');
        return {
          from(table) {
            const tableCalls = [];
            calls.from.push({ table, calls: tableCalls });
            const result = resultsByTable[table] !== undefined ? resultsByTable[table] : defaultResult;
            return fakeQuery(result, tableCalls);
          },
        };
      },
    },
  };
  return { req, calls };
}

function register(options) {
  const app = fakeApp();
  const sendError = (res, error) => { res.status(error.status || 400).json({ error: error.message }); };
  require('./audit-comments')(app, { sendError, UUID });
  const { req, calls } = fakeReq(options);
  return { app, req, calls, sendError };
}

// --- GET /audit-comments ---

test('GET /audit-comments lists comments for a given subject, oldest first', async () => {
  const row = { id: COMMENT_ID, subject_type: 'audit_engagement_step', subject_id: STEP_ID, body: 'checked' };
  const { app, req, calls } = register({
    query: { subject_type: 'audit_engagement_step', subject_id: STEP_ID },
    resultsByTable: { audit_comments: { data: [row], error: null } },
  });
  const res = fakeRes();
  await app.routes.get['/audit-comments'](req, res);
  assert.equal(calls.from[0].table, 'audit_comments');
  const orderCall = calls.from[0].calls.find((c) => c[0] === 'order');
  assert.deepEqual(orderCall[2], { ascending: true });
  assert.deepEqual(res.body, [row]);
});

test('GET /audit-comments rejects an unknown subject_type before touching the database', async () => {
  const { app, req, calls } = register({ query: { subject_type: 'invoice', subject_id: STEP_ID } });
  const res = fakeRes();
  await app.routes.get['/audit-comments'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('GET /audit-comments rejects a malformed subject_id before touching the database', async () => {
  const { app, req, calls } = register({ query: { subject_type: 'audit_engagement', subject_id: 'nope' } });
  const res = fakeRes();
  await app.routes.get['/audit-comments'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

// --- POST /audit-comments ---

test('POST /audit-comments rejects invalid input before touching the database', async () => {
  const { app, req, calls } = register({ body: { subject_type: 'audit_engagement' } });
  const res = fakeRes();
  await app.routes.post['/audit-comments'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /audit-comments returns 404 when the subject engagement does not exist for this tenant', async () => {
  const { app, req, calls } = register({
    body: { subject_type: 'audit_engagement', subject_id: ENGAGEMENT_ID, body: 'hello' },
    resultsByTable: { audit_engagements: { data: null, error: null } },
  });
  const res = fakeRes();
  await app.routes.post['/audit-comments'](req, res);
  assert.equal(calls.from[0].table, 'audit_engagements');
  assert.equal(res.statusCode, 404);
});

test('POST /audit-comments posts a remark on an audit engagement step with a 201', async () => {
  const row = { id: COMMENT_ID, subject_type: 'audit_engagement_step', subject_id: STEP_ID, body: 'Sample reviewed, looks fine.' };
  const { app, req, calls } = register({
    body: { subject_type: 'audit_engagement_step', subject_id: STEP_ID, body: ' Sample reviewed, looks fine. ' },
    resultsByTable: {
      audit_engagement_steps: { data: { id: STEP_ID }, error: null },
      audit_comments: { data: [row], error: null },
    },
  });
  const res = fakeRes();
  await app.routes.post['/audit-comments'](req, res);
  assert.equal(calls.from[0].table, 'audit_engagement_steps');
  assert.equal(calls.from[1].table, 'audit_comments');
  const insertCall = calls.from[1].calls.find((c) => c[0] === 'insert');
  assert.equal(insertCall[1][0].tenant_id, 't1');
  assert.equal(insertCall[1][0].subject_type, 'audit_engagement_step');
  assert.equal(insertCall[1][0].subject_id, STEP_ID);
  assert.equal(insertCall[1][0].body, 'Sample reviewed, looks fine.');
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, row);
});

test('POST /audit-comments posts a remark on an audit engagement with a 201', async () => {
  const row = { id: COMMENT_ID, subject_type: 'audit_engagement', subject_id: ENGAGEMENT_ID, body: 'Kicking off Q4 review' };
  const { app, req, calls } = register({
    body: { subject_type: 'audit_engagement', subject_id: ENGAGEMENT_ID, body: 'Kicking off Q4 review' },
    resultsByTable: {
      audit_engagements: { data: { id: ENGAGEMENT_ID }, error: null },
      audit_comments: { data: [row], error: null },
    },
  });
  const res = fakeRes();
  await app.routes.post['/audit-comments'](req, res);
  assert.equal(calls.from[0].table, 'audit_engagements');
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, row);
});

// --- DELETE /audit-comments/:id ---

test('DELETE /audit-comments/:id rejects a malformed id before touching the database', async () => {
  const { app, req, calls } = register({ params: { id: 'nope' } });
  const res = fakeRes();
  await app.routes.delete['/audit-comments/:id'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('DELETE /audit-comments/:id returns 404 when nothing was deleted (not the author, not an admin)', async () => {
  const { app, req } = register({
    params: { id: COMMENT_ID },
    resultsByTable: { audit_comments: { data: [], error: null } },
  });
  const res = fakeRes();
  await app.routes.delete['/audit-comments/:id'](req, res);
  assert.equal(res.statusCode, 404);
});

test('DELETE /audit-comments/:id ends with 204 on success', async () => {
  const { app, req } = register({
    params: { id: COMMENT_ID },
    resultsByTable: { audit_comments: { data: [{ id: COMMENT_ID }], error: null } },
  });
  const res = fakeRes();
  await app.routes.delete['/audit-comments/:id'](req, res);
  assert.equal(res.statusCode, 204);
  assert.ok(res.ended);
});

test('a database error is forwarded through sendError, not thrown', async () => {
  const { app, req } = register({
    query: { subject_type: 'audit_engagement', subject_id: ENGAGEMENT_ID },
    resultsByTable: { audit_comments: { data: null, error: { message: 'boom' } } },
  });
  const res = fakeRes();
  await app.routes.get['/audit-comments'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'boom' });
});
