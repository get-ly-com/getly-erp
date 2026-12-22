# Database

Read `docs/MIGRATIONS.md` before applying anything: every schema change makes the live API reload its
schema and can cause 503s.

- New migrations go in `supabase/migrations/NNNN_name.sql`, with the undo in
  `supabase/rollback/NNNN_name_down.sql`. The `supabase-migration-*.sql` files in the repo root are the old
  location; do not add more there.
- Take a number that is unused here, on other branches and in the live migration list. Numbers have been
  reused by accident, so check again just before merging.
- One file per feature, applied once. Applying to the live database needs the founder's yes.
- New tables: row level security on, with policies limited to the caller's company.
- New functions: check membership and role inside, set `search_path`, then
  `REVOKE EXECUTE ... FROM PUBLIC, anon` and grant only the role that needs it. Postgres lets everyone run
  a new function by default.
- Raise business-rule messages with SQLSTATE `P0001`; the app shows those to people as written.
- Scheduled jobs: do not use a bare `*/5`. Choose offset minutes so jobs do not all start together.
- Database checks go in `supabase/tests/` and must leave no data behind.
