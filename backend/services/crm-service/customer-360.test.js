// Route-level tests for customer-360.js: a fake Express app + a fake req.db that records the RPC
// call crm.customer_360 receives, with no real server or database.
const test = require('node:test');
const assert = require('node:assert/strict');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function fakeApp() {
  const routes = {};
  const app = {};
  ['get', 'post', 'put', 'delete', 'patch'].forEach((method) => {
    app[method] = (path, fn) => { routes[`${method} ${path}`] = fn; };
  });
  app.routes = routes;
  return app;
}

const makeRes = () => {
  const res = { statusCode: null, body: null, sentError: null };
  res.status = (code) => { res.statusCode = code; return res; };
  res.json = (body) => { res.body = body; return res; };
  return res;
};

test('registerCustomer360 registers GET /crm/companies/:id/360', () => {
  const app = fakeApp();
  require('./customer-360')(app, { sendError: () => {}, UUID });
  assert.ok('get /crm/companies/:id/360' in app.routes);
});

test('GET /crm/companies/:id/360 rejects a malformed company id before calling the RPC', async () => {
  const app = fakeApp();
  require('./customer-360')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  let rpcCalled = false;
  const req = {
    tenantId: 'tenant-1',
    params: { id: 'not-a-uuid' },
    db: { schema: () => ({ rpc: async () => { rpcCalled = true; return { data: null, error: null }; } }) },
  };
  const res = makeRes();
  await app.routes['get /crm/companies/:id/360'](req, res);

  assert.equal(rpcCalled, false);
  assert.equal(res.sentError.status, 400);
});

test('GET /crm/companies/:id/360 calls crm.customer_360 with the tenant and company id, and returns its JSON as-is', async () => {
  const app = fakeApp();
  require('./customer-360')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const companyId = '11111111-1111-1111-1111-111111111111';
  const rollup = {
    company: { id: companyId, name: 'Acme Co' },
    can: { money: true, shop: false, subscriptions: false, field: false, projects: false, support: true, contracts: false },
    money: { invoiced: 500, paid: 300, owed: 200, open_count: 1, overdue: 0, overdue_count: 0, customers: [], open: [] },
    deals: { count: 0, value: 0, items: [] },
    quotes: { count: 0, value: 0, items: [] },
    timeline: [],
  };
  const rpcCalls = [];
  const req = {
    tenantId: 'tenant-1',
    params: { id: companyId },
    db: {
      schema: (name) => {
        assert.equal(name, 'crm');
        return {
          rpc: async (fnName, params) => {
            rpcCalls.push({ fnName, params });
            return { data: rollup, error: null };
          },
        };
      },
    },
  };
  const res = makeRes();
  await app.routes['get /crm/companies/:id/360'](req, res);

  assert.equal(rpcCalls.length, 1);
  assert.equal(rpcCalls[0].fnName, 'customer_360');
  assert.deepEqual(rpcCalls[0].params, { p_tenant: 'tenant-1', p_company: companyId });
  assert.deepEqual(res.body, rollup);
  assert.equal(res.sentError, null);
});

test('a 42501 "Not found" RPC error becomes a 404', async () => {
  const app = fakeApp();
  require('./customer-360')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const companyId = '22222222-2222-2222-2222-222222222222';
  const req = {
    tenantId: 'tenant-1',
    params: { id: companyId },
    db: { schema: () => ({ rpc: async () => ({ data: null, error: { code: '42501', message: 'Not found' } }) }) },
  };
  const res = makeRes();
  await app.routes['get /crm/companies/:id/360'](req, res);

  assert.equal(res.sentError.status, 404);
});

test('a 42501 feature-gate denial (any other message) becomes a 403, not a 404', async () => {
  const app = fakeApp();
  require('./customer-360')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const companyId = '33333333-3333-3333-3333-333333333333';
  const req = {
    tenantId: 'tenant-1',
    params: { id: companyId },
    db: { schema: () => ({ rpc: async () => ({ data: null, error: { code: '42501', message: 'This feature is off for your company' } }) }) },
  };
  const res = makeRes();
  await app.routes['get /crm/companies/:id/360'](req, res);

  assert.equal(res.sentError.status, 403);
  assert.equal(res.sentError.message, 'This feature is off for your company');
});

test('an unrelated RPC error is passed through to sendError unchanged', async () => {
  const app = fakeApp();
  require('./customer-360')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const companyId = '44444444-4444-4444-4444-444444444444';
  const dbError = { code: '57014', message: 'canceling statement due to statement timeout' };
  const req = {
    tenantId: 'tenant-1',
    params: { id: companyId },
    db: { schema: () => ({ rpc: async () => ({ data: null, error: dbError }) }) },
  };
  const res = makeRes();
  await app.routes['get /crm/companies/:id/360'](req, res);

  assert.equal(res.sentError, dbError);
});
