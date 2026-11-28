// Builds the one-shot 1666 dry-run SQL (migration + checks + undo, ends in RAISE EXCEPTION) to stdout.
import { readFileSync } from 'node:fs';
const r = (p) => readFileSync(new URL(p, import.meta.url), 'utf8').replace(/\r/g, '');
const body = r('./payroll-1666-dryrun.sql');
const mig = r('../supabase/migrations/1666_payroll_engine_caps.sql').replace(/^notify pgrst.*$/m, '');
let down = r('../supabase/rollback/1666_payroll_engine_caps_down.sql').replace(/^notify pgrst.*$/m, '');
// --local: the local test stack has no supabase_migrations schema
if (process.argv.includes('--local')) down = down.replace(/^delete from supabase_migrations.*$/m, '');
process.stdout.write(body.replace('-- @@MIGRATION@@', () => mig).replace('-- @@ROLLBACK@@', () => down));
