// Route-load smoke test: a fake Express app records every route registered, with no real server or
// database. Confirms calibration.js wires up the session, read and adjustment routes without
// throwing, and that every one lives under /calibration.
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

test('register wires up every calibration route under /calibration', () => {
  const app = fakeApp();
  const register = require('./calibration');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  register(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /calibration/sessions'));
  assert.ok(paths.includes('post /calibration/sessions'));
  assert.ok(paths.includes('get /calibration/sessions/:id'));
  assert.ok(paths.includes('post /calibration/sessions/:id/adjustments'));
  assert.ok(paths.includes('post /calibration/sessions/:id/close'));
  assert.equal(app.routes.length, 5);
  app.routes.forEach((r) => assert.match(r.path, /^\/calibration\//));
});
