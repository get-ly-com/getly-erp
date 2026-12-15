// Route-load smoke test: a fake Express app records every route registered, with no real server or
// database. Confirms payroll-tax.js wires up the checklist, filing calendar, submit, pay and
// checklist-tick routes without throwing, and that every one lives under /payroll-tax.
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

test('register wires up every payroll-tax route under /payroll-tax', () => {
  const app = fakeApp();
  const register = require('./payroll-tax');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  register(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /payroll-tax/checklist'));
  assert.ok(paths.includes('get /payroll-tax/filings'));
  assert.ok(paths.includes('post /payroll-tax/filings'));
  assert.ok(paths.includes('post /payroll-tax/filings/:id/submit'));
  assert.ok(paths.includes('post /payroll-tax/filings/:id/pay'));
  assert.ok(paths.includes('get /payroll-tax/filings/:id/checklist'));
  assert.ok(paths.includes('post /payroll-tax/filings/:id/checklist'));
  assert.equal(app.routes.length, 7);
  app.routes.forEach((r) => assert.match(r.path, /^\/payroll-tax\//));
});
