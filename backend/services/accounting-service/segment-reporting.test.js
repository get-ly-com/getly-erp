// Route-load smoke test: a fake Express app records every route registered, with no real server
// or database. Confirms segment-reporting.js wires up its routes without throwing.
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

test('registerSegmentReporting registers the segment routes', () => {
  const app = fakeApp();
  const registerSegmentReporting = require('./segment-reporting');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  registerSegmentReporting(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /segments'));
  assert.ok(paths.includes('post /segments'));
  assert.ok(paths.includes('put /segments/:id'));
  assert.ok(paths.includes('delete /segments/:id'));
  assert.ok(paths.includes('get /segments/report'));
  app.routes.forEach((r) => assert.match(r.path, /^\/segments/));
});
