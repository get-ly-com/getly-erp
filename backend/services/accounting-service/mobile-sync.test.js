// Route-load and behaviour tests for mobile-sync.js (migration 6411, NOT yet applied live). No
// real database: req.db is a tiny fake that records calls and returns canned Supabase-shaped
// results, mirroring access-certification.test.js's style for this service.
const test = require('node:test');
const assert = require('node:assert/strict');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function fakeAppForLoad() {
  const routes = [];
  const app = {};
  ['get', 'post', 'put', 'delete', 'patch'].forEach((method) => {
    app[method] = (path) => routes.push({ method, path });
  });
  app.routes = routes;
  return app;
}

function fakeAppForCalls() {
  const routes = {};
  const app = {
    get: (path, fn) => { routes[`get ${path}`] = fn; },
    post: (path, fn) => { routes[`post ${path}`] = fn; },
  };
  app.routes = routes;
  return app;
}

function fakeRes() {
  return {
    statusCode: null,
    body: null,
    sentError: null,
    status(code) { this.statusCode = code; return this; },
    json(body) { this.body = body; return this; },
  };
}

test('registerMobileSync registers the queue, enqueue, claim and ack routes', () => {
  const app = fakeAppForLoad();
  require('./mobile-sync')(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /mobile-sync/queue'));
  assert.ok(paths.includes('post /mobile-sync/queue'));
  assert.ok(paths.includes('post /mobile-sync/queue/claim'));
  assert.ok(paths.includes('post /mobile-sync/queue/:id/ack'));
});

test('GET /mobile-sync/queue selects by tenant, newest first, and applies an optional status filter', async () => {
  const app = fakeAppForCalls();
  require('./mobile-sync')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const calls = [];
  const makeChain = () => {
    const chain = {
      select: (...args) => { calls.push(['select', ...args]); return chain; },
      eq: (...args) => { calls.push(['eq', ...args]); return chain; },
      order: (...args) => { calls.push(['order', ...args]); return chain; },
      then: (resolve) => resolve({ data: [{ id: 'row-1' }], error: null }),
    };
    return chain;
  };
  const req = {
    tenantId: 'tenant-1',
    query: { status: 'pending' },
    db: { from: (table) => { calls.push(['from', table]); return makeChain(); } },
  };
  const res = fakeRes();
  await app.routes['get /mobile-sync/queue'](req, res);

  assert.deepEqual(calls[0], ['from', 'mobile_sync_queue']);
  assert.deepEqual(calls[1], ['select', '*']);
  assert.deepEqual(calls[2], ['eq', 'tenant_id', 'tenant-1']);
  assert.deepEqual(calls[3], ['order', 'created_at', { ascending: false }]);
  assert.deepEqual(calls[4], ['eq', 'status', 'pending']);
  assert.deepEqual(res.body, [{ id: 'row-1' }]);
});

test('POST /mobile-sync/queue rejects an invalid operation before calling the RPC', async () => {
  const app = fakeAppForCalls();
  require('./mobile-sync')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  let rpcCalled = false;
  const req = {
    tenantId: 'tenant-1',
    body: { operation: 'wipe', entity_type: 'invoice', payload: {} },
    db: { rpc: async () => { rpcCalled = true; return { data: null, error: null }; } },
  };
  const res = fakeRes();
  await app.routes['post /mobile-sync/queue'](req, res);

  assert.equal(rpcCalled, false);
  assert.equal(res.sentError.status, 400);
});

test('POST /mobile-sync/queue rejects a malformed entity_id before calling the RPC', async () => {
  const app = fakeAppForCalls();
  require('./mobile-sync')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  let rpcCalled = false;
  const req = {
    tenantId: 'tenant-1',
    body: { operation: 'update', entity_type: 'invoice', entity_id: 'not-a-uuid', payload: {} },
    db: { rpc: async () => { rpcCalled = true; return { data: null, error: null }; } },
  };
  const res = fakeRes();
  await app.routes['post /mobile-sync/queue'](req, res);

  assert.equal(rpcCalled, false);
  assert.equal(res.sentError.status, 400);
});

test('POST /mobile-sync/queue calls mobile_sync_enqueue with the tenant and body fields', async () => {
  const app = fakeAppForCalls();
  require('./mobile-sync')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const entityId = '11111111-1111-1111-1111-111111111111';
  const rpcCalls = [];
  const req = {
    tenantId: 'tenant-1',
    body: {
      device_id: 'device-abc',
      entity_type: 'invoice',
      entity_id: entityId,
      operation: 'update',
      payload: { total: 42 },
    },
    db: {
      rpc: async (name, params) => {
        rpcCalls.push({ name, params });
        return { data: { id: 'row-1', status: 'pending' }, error: null };
      },
    },
  };
  const res = fakeRes();
  await app.routes['post /mobile-sync/queue'](req, res);

  assert.equal(rpcCalls.length, 1);
  assert.equal(rpcCalls[0].name, 'mobile_sync_enqueue');
  assert.deepEqual(rpcCalls[0].params, {
    p_tenant: 'tenant-1',
    p_device: 'device-abc',
    p_entity_type: 'invoice',
    p_entity_id: entityId,
    p_operation: 'update',
    p_payload: { total: 42 },
  });
  assert.equal(res.statusCode, 201);
  assert.equal(res.body.id, 'row-1');
});

test('POST /mobile-sync/queue/claim passes an explicit limit through to the RPC', async () => {
  const app = fakeAppForCalls();
  require('./mobile-sync')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const rpcCalls = [];
  const req = {
    tenantId: 'tenant-1',
    body: { limit: 5 },
    db: {
      rpc: async (name, params) => {
        rpcCalls.push({ name, params });
        return { data: [{ id: 'row-1', status: 'syncing' }], error: null };
      },
    },
  };
  const res = fakeRes();
  await app.routes['post /mobile-sync/queue/claim'](req, res);

  assert.equal(rpcCalls[0].name, 'mobile_sync_claim');
  assert.deepEqual(rpcCalls[0].params, { p_tenant: 'tenant-1', p_limit: 5 });
  assert.deepEqual(res.body, [{ id: 'row-1', status: 'syncing' }]);
});

test('POST /mobile-sync/queue/:id/ack rejects a status other than synced or failed', async () => {
  const app = fakeAppForCalls();
  require('./mobile-sync')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  let rpcCalled = false;
  const req = {
    tenantId: 'tenant-1',
    params: { id: '11111111-1111-1111-1111-111111111111' },
    body: { status: 'done' },
    db: { rpc: async () => { rpcCalled = true; return { data: null, error: null }; } },
  };
  const res = fakeRes();
  await app.routes['post /mobile-sync/queue/:id/ack'](req, res);

  assert.equal(rpcCalled, false);
  assert.equal(res.sentError.status, 400);
});

test('POST /mobile-sync/queue/:id/ack calls mobile_sync_ack with the id, status and error message', async () => {
  const app = fakeAppForCalls();
  require('./mobile-sync')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const itemId = '22222222-2222-2222-2222-222222222222';
  const rpcCalls = [];
  const req = {
    tenantId: 'tenant-1',
    params: { id: itemId },
    body: { status: 'failed', error_message: 'conflict' },
    db: {
      rpc: async (name, params) => {
        rpcCalls.push({ name, params });
        return { data: { id: itemId, status: 'failed' }, error: null };
      },
    },
  };
  const res = fakeRes();
  await app.routes['post /mobile-sync/queue/:id/ack'](req, res);

  assert.equal(rpcCalls[0].name, 'mobile_sync_ack');
  assert.deepEqual(rpcCalls[0].params, {
    p_tenant: 'tenant-1',
    p_id: itemId,
    p_status: 'failed',
    p_error: 'conflict',
  });
  assert.equal(res.body.status, 'failed');
});

test('a P0001 "Not found" RPC error becomes a 404, any other P0001 becomes a 400', async () => {
  const app = fakeAppForCalls();
  require('./mobile-sync')(app, { sendError: (res, error) => { res.sentError = error; }, UUID });

  const makeReq = (errorMessage) => ({
    tenantId: 'tenant-1',
    body: { limit: 5 },
    db: { rpc: async () => ({ data: null, error: { code: 'P0001', message: errorMessage } }) },
  });

  const resNotFound = fakeRes();
  await app.routes['post /mobile-sync/queue/claim'](makeReq('Not found'), resNotFound);
  assert.equal(resNotFound.sentError.status, 404);

  const resOther = fakeRes();
  await app.routes['post /mobile-sync/queue/claim'](makeReq('operation must be create, update or delete'), resOther);
  assert.equal(resOther.sentError.status, 400);
});
