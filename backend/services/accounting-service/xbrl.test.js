// Route-load smoke test: a fake Express app records every route registered, with no real server or
// database. Confirms xbrl.js wires up its routes without throwing.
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

test('registerXbrl registers the taxonomy, mapping and report routes', () => {
  const app = fakeApp();
  const registerXbrl = require('./xbrl');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  registerXbrl(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /xbrl/taxonomy'));
  assert.ok(paths.includes('get /xbrl/mappings'));
  assert.ok(paths.includes('put /xbrl/mappings/:accountId'));
  assert.ok(paths.includes('delete /xbrl/mappings/:accountId'));
  assert.ok(paths.includes('get /xbrl/report'));
  assert.equal(app.routes.length, 5);
});
