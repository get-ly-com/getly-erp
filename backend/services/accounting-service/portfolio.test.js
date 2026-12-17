// Route-load smoke test: a fake Express app records every route registered, with no real server
// or database. Confirms portfolio.js wires up its routes without throwing.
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

test('registerPortfolio registers the portfolio routes', () => {
  const app = fakeApp();
  const registerPortfolio = require('./portfolio');
  const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  registerPortfolio(app, { sendError: () => {}, UUID });

  const paths = app.routes.map((r) => `${r.method} ${r.path}`);
  assert.ok(paths.includes('get /portfolio/resource-utilization'));
  assert.ok(paths.includes('get /portfolio/profitability/:projectId'));
  app.routes.forEach((r) => assert.match(r.path, /^\/portfolio/));
});
