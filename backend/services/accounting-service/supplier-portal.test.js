// Route-load smoke test: a fake Express app records every route registered, with no real server or
// database. Confirms supplier-portal.js wires up both the public (vendor-token) and internal routes
// without throwing, and that they land where expected.
const test = require('node:test');
const assert = require('node:assert/strict');

function fakeApp() {
  const routes = [];
  const app = {};
  ['get', 'post', 'put', 'delete'].forEach((method) => {
    app[method] = (path) => routes.push({ method, path });
  });
  app.routes = routes;
  return app;
}

test('registerSupplierPortalPublic registers the vendor-token routes', () => {
  const app = fakeApp();
  const { registerSupplierPortalPublic } = require('./supplier-portal');
  registerSupplierPortalPublic(app);

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /supplier-portal/public/whoami'));
  assert.ok(paths.includes('get /supplier-portal/public/bills'));
  assert.ok(paths.includes('get /supplier-portal/public/payments'));
  assert.ok(paths.includes('post /supplier-portal/public/invoices'));
  assert.ok(paths.includes('get /supplier-portal/public/bills/:billId/messages'));
  assert.ok(paths.includes('post /supplier-portal/public/bills/:billId/messages'));
  assert.ok(paths.includes('get /supplier-portal/public/messages'));
  assert.ok(paths.includes('post /supplier-portal/public/messages'));
  // No public route bypasses the token: every one of them is under /supplier-portal/public
  app.routes.forEach((r) => assert.match(r.path, /^\/supplier-portal\/public\//));
});

test('registerSupplierPortal (default export) registers the internal admin routes', () => {
  const app = fakeApp();
  const registerSupplierPortal = require('./supplier-portal');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  registerSupplierPortal(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /supplier-portal/vendors/:id/tokens'));
  assert.ok(paths.includes('post /supplier-portal/vendors/:id/tokens'));
  assert.ok(paths.includes('post /supplier-portal/tokens/:id/revoke'));
  assert.ok(paths.includes('get /supplier-portal/submissions'));
  assert.ok(paths.includes('post /supplier-portal/submissions/:id/approve'));
  assert.ok(paths.includes('post /supplier-portal/submissions/:id/reject'));
  assert.ok(paths.includes('get /supplier-portal/bills/:id/messages'));
  assert.ok(paths.includes('post /supplier-portal/bills/:id/messages'));
  assert.ok(paths.includes('get /supplier-portal/vendors/:id/messages'));
  assert.ok(paths.includes('post /supplier-portal/vendors/:id/messages'));
  // None of the internal routes live under the public, vendor-token prefix
  app.routes.forEach((r) => assert.doesNotMatch(r.path, /\/public\//));
});
