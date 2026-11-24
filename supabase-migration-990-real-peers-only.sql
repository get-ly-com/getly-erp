-- 990: benchmarks compare with real companies only
--
-- Until now every company with a snapshot counted as a peer, so 10 internal/test companies were shown as "other
-- Get-ly companies". intelligence.is_real_company(t) is false for:
--   - demo companies (demo.is_demo_tenant)
--   - names that say they are not real: test, demo, qa, sample, e2e, sandbox, dummy, "safe to delete"
--   - companies owned by an internal address (@get-ly.com, @get-ly.test)
--   - companies listed in intelligence.peer_excluded (seeded 2026-11-22 with every company that had a snapshot:
--     all internal or test, 0 paying customers; add a row to exclude another, delete it to count one again)
-- Peer quartiles (intelligence.refresh_peer_stats) and the peer counts on the CEO view (intelligence.benchmarks_core)
-- use real companies only; the 5-company floor stays. Functions are patched in place; each patch checks its anchor.

create table if not exists intelligence.peer_excluded (
  tenant_id uuid primary key, reason text not null, added_at timestamptz not null default now());
alter table intelligence.peer_excluded enable row level security;

insert into intelligence.peer_excluded(tenant_id, reason)
select distinct s.company_id, 'Internal or test company (all companies on 2026-11-22; no paying customers yet)'
from intelligence.company_snapshots s
on conflict (tenant_id) do nothing;

create or replace function intelligence.is_real_company(p_tenant uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select not coalesce(demo.is_demo_tenant(p_tenant), false)
     and not exists (select 1 from intelligence.peer_excluded x where x.tenant_id = p_tenant)
     and not exists (select 1 from public.tenants t where t.id = p_tenant
                     and t.name ~* '(\m(test|testing|demo|qa|sample|e2e|sandbox|dummy)\M|safe to delete)')
     and not exists (select 1 from public.tenant_members m join auth.users u on u.id = m.user_id
                     where m.tenant_id = p_tenant and m.role = 'owner'
                       and (u.email ilike '%@get-ly.com' or u.email ilike '%@get-ly.test'))
$$;
revoke all on function intelligence.is_real_company(uuid) from public, anon, authenticated;

do $$
declare d text; n text;
begin
  d := pg_get_functiondef('intelligence.refresh_peer_stats()'::regprocedure);
  n := replace(d, 'select l.* from latest l
    where exists (', 'select l.* from latest l
    where intelligence.is_real_company(l.company_id) and exists (');
  if n = d then raise exception '990: anchor missing in refresh_peer_stats'; end if;
  execute n;

  d := pg_get_functiondef('intelligence.benchmarks_core(uuid)'::regprocedure);
  n := replace(d, 'where exists (select 1 from accounting.journal_lines jl',
                  'where intelligence.is_real_company(l.company_id) and exists (select 1 from accounting.journal_lines jl');
  n := replace(n, '''all'', count(*), ''needed'', 5)', '''all'', count(*), ''needed'', 5, ''real_only'', true)');
  if n = d or position('real_only' in n) = 0 then raise exception '990: anchor missing in benchmarks_core'; end if;
  execute n;
end $$;

select intelligence.refresh_peer_stats();
