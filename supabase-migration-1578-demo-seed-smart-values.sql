-- 1578: demo_seed.smart(table, column, type, i) reads the column's CHECK constraints and returns
-- a value that satisfies them: numeric ranges (>=, >, <=, <), common text formats (ISO codes,
-- 4-digit last4, slugs, upper-case codes, required URL prefixes), year pairs, Monday-only dates.
-- demo_seed.fill uses it before falling back to name-based guesses.

create or replace function demo_seed.smart(p_tbl regclass, p_col text, p_type text, p_i int)
returns text language plpgsql stable set search_path to 'pg_catalog', 'demo_seed', 'public' as $fn$
declare defs text; lo numeric; hi numeric; m text[]; pat text; n numeric; c text := lower(p_col);
begin
  select string_agg(pg_get_constraintdef(con.oid), ' ; ') into defs
  from pg_constraint con where con.conrelid = p_tbl and con.contype = 'c'
    and pg_get_constraintdef(con.oid) ~ ('\m' || p_col || '\M');

  -- dates that must be a Monday / week start
  if p_type = 'date' and (c ~ 'week' or coalesce(defs, '') ~ 'isodow') then
    return (date_trunc('week', current_date)::date - 7 * (p_i % 8))::text;
  end if;

  if p_type in ('integer','bigint','smallint','numeric','double precision','real') then
    if c ~ '(baseline|base_year|from_year|start_year)' then return '2020'; end if;
    if c ~ '(target_year|to_year|end_year)' then return '2030'; end if;
    if c ~ 'exp_year' then return '2029'; end if;
    if c ~ 'exp_month' then return (1 + p_i % 12)::text; end if;
    if defs is null then return null; end if;
    for m in select regexp_matches(defs, '\m' || p_col || '\M\)?\s*(>=|>|<=|<)\s*\(*''?(-?[0-9]+(\.[0-9]+)?)', 'g') loop
      n := m[2]::numeric;
      if m[1] = '>=' then lo := greatest(coalesce(lo, n), n);
      elsif m[1] = '>' then lo := greatest(coalesce(lo, n), n + case when p_type in ('integer','bigint','smallint') then 1 else 0.01 end);
      elsif m[1] = '<=' then hi := least(coalesce(hi, n), n);
      elsif m[1] = '<' then hi := least(coalesce(hi, n), n - case when p_type in ('integer','bigint','smallint') then 1 else 0.01 end);
      end if;
    end loop;
    if lo is null and hi is null then return null; end if;
    if lo is null then lo := least(0, hi); end if;
    if hi is null or hi > lo + 10000 then hi := lo + case when c ~ '(pct|percent|rate|score|rating)' then 100 else 5000 end; end if;
    if hi < lo then return null; end if;
    if p_type in ('integer','bigint','smallint') then return (lo + floor(random()::numeric * (hi - lo + 1)))::bigint::text; end if;
    return round(lo + random()::numeric * (hi - lo), case when hi - lo <= 1 then 3 else 2 end)::text;
  end if;

  if p_type in ('text','character varying','citext') and defs is not null then
    -- required prefix: col ~~ 'https://meet.jit.si/%'
    pat := substring(defs from '\m' || p_col || '\M\)? ~~ ''([^'']*)%''');
    if pat is not null then return pat || 'qa-' || p_i; end if;
    pat := substring(defs from '\m' || p_col || '\M\)? ~\*? ''([^'']+)''');
    if pat is null then
      if c = 'provider' and defs ~ '''stripe''' then return 'stripe'; end if;
      return null;
    end if;
    return case
      when pat ~ '^\^\[A-Z\]\{3\}\$$' then 'AED'
      when pat ~ '^\^\[A-Z\]\{2\}\$$' then 'AE'
      when pat ~ '\[0-9\]\{4\}' then lpad((1000 + p_i % 9000)::text, 4, '0')
      when pat ~ '^\^https\?' or pat ~ '^\^https' then 'https://example.com/qa/' || p_i
      when pat ~ '\[a-z0-9\]' then 'qa-sample-' || p_i
      when pat ~ '\[A-Z0-9\]' then 'QA' || lpad((p_i % 1000000)::text, 6, '0')
      when pat ~ '\[A-Z\]' then 'QA' || chr(65 + p_i % 26)
      when pat ~ '@' then 'qa.sample' || p_i || '@example.com'
      else null end;
  end if;
  return null;
end $fn$;

revoke all on function demo_seed.smart(regclass, text, text, int) from public, anon, authenticated;

-- hook into fill: try smart() right after the uuid branch
do $$
declare d text;
begin
  d := pg_get_functiondef('demo_seed.fill(uuid,regclass,integer)'::regprocedure);
  if position('demo_seed.smart' in d) = 0 then
    d := replace(d,
      $r$        elsif col.btype in ('date') or col.btype like 'timestamp%' then$r$,
      $r$        elsif demo_seed.smart(p_tbl, col.name, col.btype, i) is not null then
          v := quote_literal(demo_seed.smart(p_tbl, col.name, col.btype, i));
        elsif col.btype in ('date') or col.btype like 'timestamp%' then$r$);
    execute d;
  end if;
end $$;
