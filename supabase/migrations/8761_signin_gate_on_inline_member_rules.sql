-- 8761: Sign-in rules on table rules that check company membership inline (follow-up to 8760).
--
-- 8760 put access.signin_ok inside the 48 module helpers. A further 1,310 table rules (on ~1,050 tables in
-- accounting, mfg, inventory, hr, grc, crm, field, commerce, procure, ...) do not use a helper; they ask
-- "tenant_id IN (SELECT tenant_id FROM tenant_members WHERE user_id = auth.uid())" inline. Table rules are OR'd,
-- so wherever one of these is the only rule that lets a person in, the company's sign-in rules (two-step for
-- admins, work hours, device, network) did not hold. Dry run on 2026-12-21: an admin of a two-step company
-- with no code entered could read 8 such tables (account balances, audit seal, BI mart, billing retries, ...);
-- after this change 0. With the code entered, 187 tables / 5,502 rows read exactly the same as before.
--
-- Change: every such rule gets "AND access.signin_ok(<alias>.tenant_id)" right after its
-- "<tenant_members alias>.user_id = auth.uid()" test. Rules are rewritten from their live text in a loop
-- (1,310 rules are too many to list by hand); a rule that already calls signin_ok is skipped, so this is safe
-- to run twice.
--
-- Left alone on purpose: schemas public, security and core. They hold the company list, membership, sign-in
-- rules, SCIM and app-shell settings that a person must still reach to get to /mfa and finish signing in.

do $migration$
declare
  r record; al text; alt text; re text; nq text; nw text; n_changed int := 0; n_same int := 0;
  -- words that can follow "tenant_members" but are not a table alias
  kw text[] := array['where','join','on','left','right','inner','using','as','group','order','limit','union','and','or','cross'];
begin
  for r in
    select schemaname s, tablename t, policyname p, qual q, with_check w
      from pg_policies
     where schemaname not in ('auth', 'storage', 'realtime', 'public', 'security', 'core')
       and (coalesce(qual, '') || coalesce(with_check, '')) ilike '%tenant_members%'
       and (coalesce(qual, '') || coalesce(with_check, '')) not ilike '%signin_ok%'
  loop
    -- names this rule uses for public.tenant_members: the table name itself plus any alias
    alt := 'tenant_members';
    for al in select distinct lower(m[1])
                from regexp_matches(coalesce(r.q, '') || ' ' || coalesce(r.w, ''),
                                    'tenant_members\s+(?:AS\s+)?([a-z_][a-z0-9_]*)', 'gi') m loop
      if not (al = any (kw)) then alt := alt || '|' || al; end if;
    end loop;
    re := '\m(' || alt || ')\.user_id = (\( SELECT auth\.uid\(\) AS uid\)|auth\.uid\(\))';
    nq := case when r.q is null then null else regexp_replace(r.q, re, '\& AND access.signin_ok(\1.tenant_id)', 'gi') end;
    nw := case when r.w is null then null else regexp_replace(r.w, re, '\& AND access.signin_ok(\1.tenant_id)', 'gi') end;
    if nq is not distinct from r.q and nw is not distinct from r.w then
      n_same := n_same + 1;
      continue;
    end if;
    if nq is not null then execute format('alter policy %I on %I.%I using (%s)', r.p, r.s, r.t, nq); end if;
    if nw is not null then execute format('alter policy %I on %I.%I with check (%s)', r.p, r.s, r.t, nw); end if;
    n_changed := n_changed + 1;
  end loop;
  raise notice '8761: % table rules now apply sign-in rules, % left as they were (no auth.uid() membership test found)', n_changed, n_same;
end $migration$;
