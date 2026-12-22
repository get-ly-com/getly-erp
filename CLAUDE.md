# ErpJoy ERP

One multi-tenant ERP: a Next.js app, Node services behind a gateway, and Supabase Postgres, where most
business rules live. The product was called Get-ly, so older code and docs still use that name.

## Commands (run from the repo root)

| Task | Command |
|---|---|
| Install | `npm ci` |
| All unit tests | `npm test` |
| Backend or frontend tests only | `npm test --workspace=backend` / `npm test --workspace=frontend` |
| One test file | `node --test backend/services/<service>/<file>.test.js` |
| Type-check | `npx tsc --noEmit -p frontend` |
| Lint | `npm run lint` |
| Format files you added | `npm run format:new` |
| Run the app on port 3100 | `npm run dev --workspace=frontend` (needs `frontend/.env.local`) |

Before saying work is done: tests, type-check, lint and `npm run format:check` pass, and you have opened the changed screen.

## Where things are

- `frontend/`: the app (see `frontend/CLAUDE.md`)
- `backend/services/`: `api-gateway` and the services behind it (see `backend/CLAUDE.md`)
- `supabase/`: migrations, rollbacks and database tests (see `supabase/CLAUDE.md`)
- `docs/ARCHITECTURE.md`: the full map. It is a snapshot, so check details against the code.

## Rules

- **Tenant isolation comes first.** Every query and database function must be limited to the caller's
  company. Never trust a tenant id sent by the browser.
- **This repository is public.** Never commit keys, passwords, customer data or `.env` files.
- **Several sessions work here at once.** Use your own worktree and branch (`build/<topic>`) from
  `origin/master`. Never `git add -A`; add the files you changed by name.
- **Production is `origin/master` only**, deployed once, after the founder types CONFIRM. New work is a
  preview until then. The founder starts a release with `/release`.
- Before building something, search for it. Many features already exist under another module.
- Text people see is plain English: no jargon, no AI-sounding copy.
- Commit messages: `feat:`, `fix:`, `docs:`, `test:`, `chore:`, `refactor:`, `perf:`, `ci:`.
- Do not reformat existing files. It causes conflicts with the many open branches.
