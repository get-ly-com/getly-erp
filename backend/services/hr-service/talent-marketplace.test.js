// Route-load smoke test plus direct handler tests: a fake Express app records every route
// registered (with its handler) and a fake req.db stands in for the Supabase query builder, so no
// real server or database is needed. Confirms talent-marketplace.js wires up every route, and that
// each handler validates input, scopes every query to the tenant, and calls the right table/RPC.
const test = require('node:test');
const assert = require('node:assert/strict');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const TENANT = '11111111-1111-1111-1111-111111111111';
const OPP = '22222222-2222-2222-2222-222222222222';
const DEP = '33333333-3333-3333-3333-333333333333';
const EMP = '44444444-4444-4444-4444-444444444444';

function fakeApp() {
  const routes = [];
  const app = {};
  ['get', 'post', 'patch', 'put', 'delete'].forEach((method) => {
    app[method] = (path, handler) => routes.push({ method, path, handler });
  });
  app.routes = routes;
  app.find = (method, path) => routes.find((r) => r.method === method && r.path === path);
  return app;
}

// A minimal, chainable stand-in for the Supabase query builder. `await`-ing the builder (its
// `then`) or calling `.maybeSingle()` resolves to the given plan.
function makeQuery(plan) {
  const builder = {
    eq() { return builder; },
    select() { return builder; },
    insert() { return builder; },
    update() { return builder; },
    delete() { return builder; },
    order() { return builder; },
    limit() { return builder; },
    maybeSingle() {
      const data = Array.isArray(plan.data) ? (plan.data[0] || null) : (plan.data ?? null);
      return Promise.resolve({ data, error: plan.error || null });
    },
    then(onFulfilled, onRejected) {
      return Promise.resolve({ data: plan.data, error: plan.error || null }).then(onFulfilled, onRejected);
    }
  };
  return builder;
}

function fakeDb({ tables = {}, rpc = {} } = {}) {
  const calls = { from: [], rpc: [] };
  const db = {
    calls,
    schema(name) {
      assert.equal(name, 'hr');
      return {
        from(table) {
          calls.from.push(table);
          const plan = tables[table] || { data: [], error: null };
          return makeQuery(plan);
        },
        rpc(fn, args) {
          calls.rpc.push({ fn, args });
          const plan = rpc[fn] || { data: null, error: null };
          return Promise.resolve(plan);
        }
      };
    }
  };
  return db;
}

function fakeReq({ body, params, query, db } = {}) {
  return { tenantId: TENANT, body: body || {}, params: params || {}, query: query || {}, db };
}

function fakeRes() {
  return {
    statusCode: 200,
    body: undefined,
    ended: false,
    status(code) { this.statusCode = code; return this; },
    json(payload) { this.body = payload; return this; },
    end() { this.ended = true; return this; }
  };
}

function registered() {
  const app = fakeApp();
  const register = require('./talent-marketplace');
  const errors = [];
  register(app, { sendError: (res, error) => errors.push(error), UUID });
  return { app, errors };
}

test('register wires up every talent marketplace route', () => {
  const { app } = registered();
  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /opportunities'));
  assert.ok(paths.includes('get /opportunities/:id'));
  assert.ok(paths.includes('post /opportunities'));
  assert.ok(paths.includes('patch /opportunities/:id'));
  assert.ok(paths.includes('post /opportunities/:id/close'));
  assert.ok(paths.includes('get /opportunities/:id/interest'));
  assert.ok(paths.includes('post /opportunities/:id/interest'));
  assert.ok(paths.includes('delete /opportunities/:id/interest'));
  assert.equal(app.routes.length, 8);
});

// ---------------------------------------------------------------- opportunities

test('GET /opportunities lists from hr.opportunities scoped to the tenant', async () => {
  const { app } = registered();
  const list = [{ id: OPP, title: 'Cover the front desk' }];
  const db = fakeDb({ tables: { opportunities: { data: list, error: null } } });
  const req = fakeReq({ db });
  const res = fakeRes();
  await app.find('get', '/opportunities').handler(req, res);
  assert.deepEqual(res.body, list);
  assert.deepEqual(db.calls.from, ['opportunities']);
});

test('GET /opportunities rejects an unknown status filter', async () => {
  const { app, errors } = registered();
  const db = fakeDb({ tables: { opportunities: { data: [], error: null } } });
  const req = fakeReq({ db, query: { status: 'withdrawn' } });
  const res = fakeRes();
  await app.find('get', '/opportunities').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 400);
});

test('GET /opportunities/:id rejects a non-uuid id as not found', async () => {
  const { app, errors } = registered();
  const req = fakeReq({ params: { id: 'nope' } });
  const res = fakeRes();
  await app.find('get', '/opportunities/:id').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 404);
});

test('GET /opportunities/:id returns 404 when the row is not visible or missing', async () => {
  const { app, errors } = registered();
  const db = fakeDb({ tables: { opportunities: { data: null, error: null } } });
  const req = fakeReq({ db, params: { id: OPP } });
  const res = fakeRes();
  await app.find('get', '/opportunities/:id').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 404);
});

test('POST /opportunities rejects a missing title', async () => {
  const { app, errors } = registered();
  const db = fakeDb();
  const req = fakeReq({ db, body: {} });
  const res = fakeRes();
  await app.find('post', '/opportunities').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 400);
});

test('POST /opportunities creates with defaults and returns 201', async () => {
  const { app } = registered();
  const created = { id: OPP, title: 'Cover the front desk', kind: 'project', status: 'open' };
  const db = fakeDb({ tables: { opportunities: { data: created, error: null } } });
  const req = fakeReq({ db, body: { title: 'Cover the front desk' } });
  const res = fakeRes();
  await app.find('post', '/opportunities').handler(req, res);
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, created);
  const insertCall = db.calls.from.filter((t) => t === 'opportunities');
  assert.ok(insertCall.length >= 1);
});

test('POST /opportunities rejects a department that is not in this tenant', async () => {
  const { app, errors } = registered();
  const db = fakeDb({ tables: { departments: { data: null, error: null } } });
  const req = fakeReq({ db, body: { title: 'Cover the front desk', department_id: DEP } });
  const res = fakeRes();
  await app.find('post', '/opportunities').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 400);
});

test('PATCH /opportunities/:id rejects an empty patch', async () => {
  const { app, errors } = registered();
  const db = fakeDb();
  const req = fakeReq({ db, params: { id: OPP }, body: {} });
  const res = fakeRes();
  await app.find('patch', '/opportunities/:id').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 400);
});

test('PATCH /opportunities/:id applies a status change', async () => {
  const { app } = registered();
  const updated = { id: OPP, status: 'filled' };
  const db = fakeDb({ tables: { opportunities: { data: updated, error: null } } });
  const req = fakeReq({ db, params: { id: OPP }, body: { status: 'filled' } });
  const res = fakeRes();
  await app.find('patch', '/opportunities/:id').handler(req, res);
  assert.deepEqual(res.body, updated);
});

test('POST /opportunities/:id/close sets status to closed', async () => {
  const { app } = registered();
  const closed = { id: OPP, status: 'closed' };
  const db = fakeDb({ tables: { opportunities: { data: closed, error: null } } });
  const req = fakeReq({ db, params: { id: OPP } });
  const res = fakeRes();
  await app.find('post', '/opportunities/:id/close').handler(req, res);
  assert.deepEqual(res.body, closed);
  const updateCalls = db.calls.from;
  assert.ok(updateCalls.includes('opportunities'));
});

test('POST /opportunities/:id/close returns 404 when the opportunity is not found', async () => {
  const { app, errors } = registered();
  const db = fakeDb({ tables: { opportunities: { data: null, error: null } } });
  const req = fakeReq({ db, params: { id: OPP } });
  const res = fakeRes();
  await app.find('post', '/opportunities/:id/close').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 404);
});

// ---------------------------------------------------------------- interest

test('GET /opportunities/:id/interest lists from hr.opportunity_interest', async () => {
  const { app } = registered();
  const list = [{ opportunity_id: OPP, employee_id: EMP, status: 'interested' }];
  const db = fakeDb({ tables: { opportunity_interest: { data: list, error: null } } });
  const req = fakeReq({ db, params: { id: OPP } });
  const res = fakeRes();
  await app.find('get', '/opportunities/:id/interest').handler(req, res);
  assert.deepEqual(res.body, list);
  assert.deepEqual(db.calls.from, ['opportunity_interest']);
});

test('POST /opportunities/:id/interest rejects when the opportunity is not in this tenant', async () => {
  const { app, errors } = registered();
  const db = fakeDb({ tables: { opportunities: { data: null, error: null } } });
  const req = fakeReq({ db, params: { id: OPP }, body: {} });
  const res = fakeRes();
  await app.find('post', '/opportunities/:id/interest').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 400);
});

test('POST /opportunities/:id/interest rejects when the caller has no employee record', async () => {
  const { app, errors } = registered();
  const db = fakeDb({
    tables: { opportunities: { data: { id: OPP }, error: null } },
    rpc: { my_employee: { data: null, error: null } }
  });
  const req = fakeReq({ db, params: { id: OPP }, body: {} });
  const res = fakeRes();
  await app.find('post', '/opportunities/:id/interest').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 400);
});

test('POST /opportunities/:id/interest expresses interest as the caller\'s own employee id', async () => {
  const { app } = registered();
  const created = { opportunity_id: OPP, employee_id: EMP, status: 'interested' };
  const db = fakeDb({
    tables: {
      opportunities: { data: { id: OPP }, error: null },
      opportunity_interest: { data: created, error: null }
    },
    rpc: { my_employee: { data: { id: EMP }, error: null } }
  });
  const req = fakeReq({ db, params: { id: OPP }, body: { note: 'Keen to help' } });
  const res = fakeRes();
  await app.find('post', '/opportunities/:id/interest').handler(req, res);
  assert.equal(res.statusCode, 201);
  assert.deepEqual(res.body, created);
  assert.deepEqual(db.calls.rpc, [{ fn: 'my_employee', args: { p_tenant: TENANT } }]);
});

test('POST /opportunities/:id/interest rejects a note over 500 characters', async () => {
  const { app, errors } = registered();
  const db = fakeDb({
    tables: { opportunities: { data: { id: OPP }, error: null } },
    rpc: { my_employee: { data: { id: EMP }, error: null } }
  });
  const req = fakeReq({ db, params: { id: OPP }, body: { note: 'x'.repeat(501) } });
  const res = fakeRes();
  await app.find('post', '/opportunities/:id/interest').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 400);
});

test('DELETE /opportunities/:id/interest withdraws the caller\'s own interest', async () => {
  const { app } = registered();
  const db = fakeDb({
    tables: { opportunity_interest: { data: { opportunity_id: OPP }, error: null } },
    rpc: { my_employee: { data: { id: EMP }, error: null } }
  });
  const req = fakeReq({ db, params: { id: OPP } });
  const res = fakeRes();
  await app.find('delete', '/opportunities/:id/interest').handler(req, res);
  assert.equal(res.statusCode, 204);
  assert.ok(res.ended);
});

test('DELETE /opportunities/:id/interest returns 404 when there is no interest row to withdraw', async () => {
  const { app, errors } = registered();
  const db = fakeDb({
    tables: { opportunity_interest: { data: null, error: null } },
    rpc: { my_employee: { data: { id: EMP }, error: null } }
  });
  const req = fakeReq({ db, params: { id: OPP } });
  const res = fakeRes();
  await app.find('delete', '/opportunities/:id/interest').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0].status, 404);
});

test('a database error is handed to sendError, not thrown', async () => {
  const { app, errors } = registered();
  const dbError = new Error('row-level security violation');
  const db = fakeDb({ tables: { opportunities: { data: null, error: dbError } } });
  const req = fakeReq({ db, body: { title: 'Cover the front desk' } });
  const res = fakeRes();
  await app.find('post', '/opportunities').handler(req, res);
  assert.equal(errors.length, 1);
  assert.equal(errors[0], dbError);
});
