# Backend services

Plain Node and Express, CommonJS, no build step. Each folder in `services/` deploys separately to Railway
with its own `package.json`.

- Browsers reach only `api-gateway`. It checks the user and company, then sets `x-tenant-id` for the
  service behind it. Services rely on that header, so they must never be exposed publicly.
- Query as the signed-in user (pass their `Authorization` header to Supabase) so database policies apply.
  Avoid the service-role key; if a job truly needs it, filter by tenant yourself.
- A new public route also needs an entry in the gateway, or it answers 401 or 404.
- Show people only our own messages and `P0001` errors from the database. Log the rest on the server.
- Tests use Node's built-in runner and sit next to the code as `<name>.test.js`. They must run without a
  network, a database or secrets, because CI has none.
- Keep logic in small modules that can be tested, not in `server.js`.
- Run tests from the repo root: `npm test --workspace=backend`.
