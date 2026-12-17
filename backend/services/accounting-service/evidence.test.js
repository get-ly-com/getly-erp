// Tests for the generic evidence-attachment routes (migration 6395). No real database: a fake
// supabase-style query builder stands in, same pattern used by supplier-quality.test.js.
const test = require('node:test');
const assert = require('node:assert/strict');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const STEP_ID = '11111111-1111-1111-1111-111111111111';
const EVIDENCE_ID = '22222222-2222-2222-2222-222222222222';
const SAMPLE_ID = '33333333-3333-3333-3333-333333333333';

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
// per-table (checkSubject reads one table, then evidence_attachments reads/writes another).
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
  require('./evidence')(app, { sendError, UUID });
  const { req, calls } = fakeReq(options);
  return { app, req, calls, sendError };
}

// --- GET /evidence ---

test('GET /evidence lists evidence for a given subject', async () => {
  const row = { id: EVIDENCE_ID, subject_type: 'audit_engagement_step', subject_id: STEP_ID };
  const { app, req, calls } = register({
    query: { subject_type: 'audit_engagement_step', subject_id: STEP_ID },
    resultsByTable: { evidence_attachments: { data: [row], error: null } },
  });
  const res = fakeRes();
  await app.routes.get['/evidence'](req, res);
  assert.equal(calls.from[0].table, 'evidence_attachments');
  assert.deepEqual(res.body, [row]);
});

test('GET /evidence rejects an unknown subject_type before touching the database', async () => {
  const { app, req, calls } = register({ query: { subject_type: 'invoice', subject_id: STEP_ID } });
  const res = fakeRes();
  await app.routes.get['/evidence'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('GET /evidence rejects a malformed subject_id before touching the database', async () => {
  const { app, req, calls } = register({ query: { subject_type: 'audit_engagement_step', subject_id: 'nope' } });
  const res = fakeRes();
  await app.routes.get['/evidence'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

// --- POST /evidence ---

test('POST /evidence rejects invalid input before touching the database', async () => {
  const { app, req, calls } = register({ body: { subject_type: 'audit_engagement_step' } });
  const res = fakeRes();
  await app.routes.post['/evidence'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('POST /evidence returns 404 when the subject step does not exist for this tenant', async () => {
  const { app, req, calls } = register({
    body: {
      subject_type: 'audit_engagement_step', subject_id: STEP_ID, file_path: 'a.pdf', file_name: 'a.pdf',
    },
    resultsByTable: { audit_engagement_steps: { data: null, error: null } },
  });
  const res = fakeRes();
  await app.routes.post['/evidence'](req, res);
  assert.equal(calls.from[0].table, 'audit_engagement_steps');
  assert.equal(res.statusCode, 404);
});

test('POST /evidence attaches evidence to an audit engagement step with a 201', async () => {
  const row = {
    id: EVIDENCE_ID, subject_type: 'audit_engagement_step', subject_id: STEP_ID, file_path: 'evidence/a.pdf', file_name: 'a.pdf',
  };
  const { app, req, calls } = register({
    body: {
      subject_type: 'audit_engagement_step', subject_id: STEP_ID, file_path: 'evidence/a.pdf', file_name: 'a.pdf', description: 'Sign-off',
    },
    resultsByTable: {
      audit_engagement_steps: { data: { id: STEP_ID }, error: null },
      evidence_attachments: { data: [row], error: null },
    },
  });
  const res = fakeRes();
  await app.routes.post['/evidence'](req, res);
  assert.equal(calls.from[0].table, 'audit_engagement_steps');
  assert.equal(calls.from[1].table, 'evidence_attachments');
  const insertCall = calls.from[1].calls.find((c) => c[0] === 'insert');
  assert.equal(insertCall[1][0].tenant_id, 't1');
  assert.equal(insertCall[1][0].subject_type, 'audit_engagement_step');
  assert.equal(insertCall[1][0].subject_id, STEP_ID);
  assert.equal(insertCall[1][0].file_path, 'evidence/a.pdf');
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, row);
});

test('POST /evidence attaches evidence to a SOX control sample with a 201', async () => {
  const row = { id: EVIDENCE_ID, subject_type: 'sox_control_sample', subject_id: SAMPLE_ID };
  const { app, req, calls } = register({
    body: {
      subject_type: 'sox_control_sample', subject_id: SAMPLE_ID, file_path: 'evidence/sample.pdf', file_name: 'sample.pdf',
    },
    resultsByTable: {
      sox_control_samples: { data: { id: SAMPLE_ID }, error: null },
      evidence_attachments: { data: [row], error: null },
    },
  });
  const res = fakeRes();
  await app.routes.post['/evidence'](req, res);
  assert.equal(calls.from[0].table, 'sox_control_samples');
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, row);
});

test('POST /evidence rejects a file_path that climbs out with ..', async () => {
  const { app, req, calls } = register({
    body: {
      subject_type: 'audit_engagement_step', subject_id: STEP_ID, file_path: '../../etc/passwd', file_name: 'a.pdf',
    },
  });
  const res = fakeRes();
  await app.routes.post['/evidence'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

// --- DELETE /evidence/:id ---

test('DELETE /evidence/:id rejects a malformed id before touching the database', async () => {
  const { app, req, calls } = register({ params: { id: 'nope' } });
  const res = fakeRes();
  await app.routes.delete['/evidence/:id'](req, res);
  assert.equal(calls.from.length, 0);
  assert.equal(res.statusCode, 400);
});

test('DELETE /evidence/:id returns 404 when nothing was deleted', async () => {
  const { app, req } = register({
    params: { id: EVIDENCE_ID },
    resultsByTable: { evidence_attachments: { data: [], error: null } },
  });
  const res = fakeRes();
  await app.routes.delete['/evidence/:id'](req, res);
  assert.equal(res.statusCode, 404);
});

test('DELETE /evidence/:id ends with 204 on success', async () => {
  const { app, req } = register({
    params: { id: EVIDENCE_ID },
    resultsByTable: { evidence_attachments: { data: [{ id: EVIDENCE_ID }], error: null } },
  });
  const res = fakeRes();
  await app.routes.delete['/evidence/:id'](req, res);
  assert.equal(res.statusCode, 204);
  assert.ok(res.ended);
});

test('a database error is forwarded through sendError, not thrown', async () => {
  const { app, req } = register({
    query: { subject_type: 'audit_engagement_step', subject_id: STEP_ID },
    resultsByTable: { evidence_attachments: { data: null, error: { message: 'boom' } } },
  });
  const res = fakeRes();
  await app.routes.get['/evidence'](req, res);
  assert.equal(res.statusCode, 400);
  assert.deepEqual(res.body, { error: 'boom' });
});
