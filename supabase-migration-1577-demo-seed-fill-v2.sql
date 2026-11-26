-- 1577: demo_seed.fill v2.
--  * follows composite foreign keys (tenant_id, parent_id) as well as single-column ones,
--    and for multi-column keys takes every column from ONE parent row so they match;
--  * start-type dates fall before end-type dates;
--  * attempts 3 and 4 retry with small safe numbers (1-5) so ratings, percentages and
--    positive-amount checks pass.

create or replace function demo_seed.fill(p_tenant uuid, p_tbl regclass, p_n integer default 12)
returns integer language plpgsql
set search_path to 'pg_catalog', 'demo_seed', 'public' as $function$
declare
  col record; fk record; i int; attempt int; ok int := 0; bad int := 0; lasterr text;
  cols text; vals text; v text; allowed text[]; pkcol text; newid text;
  picked jsonb; safe boolean; minimal boolean; done_cols text[];
begin
  select a.attname into pkcol from pg_index ix join pg_attribute a on a.attrelid = ix.indrelid and a.attnum = any(ix.indkey)
   where ix.indrelid = p_tbl and ix.indisprimary limit 1;
  for i in 1..p_n loop
   for attempt in 1..4 loop
    cols := ''; vals := ''; picked := '{}'::jsonb; done_cols := array['tenant_id'];
    safe := attempt >= 3; minimal := attempt in (2, 4);
    cols := 'tenant_id'; vals := quote_literal(p_tenant::text) || '::uuid';
    if not exists (select 1 from pg_attribute where attrelid = p_tbl and attname = 'tenant_id' and not attisdropped) then
      cols := ''; vals := '';
    end if;

    -- 1) foreign keys: pick one parent row per constraint, copy every key column from it
    for fk in
      select con.oid, con.confrelid::regclass as parent, con.conkey, con.confkey,
             exists (select 1 from pg_attribute x where x.attrelid = con.confrelid and x.attname = 'tenant_id' and not x.attisdropped) as ptenant,
             bool_or(ca.attnotnull) as any_notnull
      from pg_constraint con
      join pg_attribute ca on ca.attrelid = con.conrelid and ca.attnum = any(con.conkey)
      where con.conrelid = p_tbl and con.contype = 'f'
      group by con.oid, con.confrelid, con.conkey, con.confkey
      order by array_length(con.conkey, 1) desc
    loop
      continue when minimal and not fk.any_notnull;
      declare
        sel text := ''; k int; ccol text; pcol text; prow jsonb;
      begin
        for k in 1..array_length(fk.conkey, 1) loop
          select attname into pcol from pg_attribute where attrelid = fk.parent and attnum = fk.confkey[k];
          sel := sel || case when sel = '' then '' else ',' end || format('%I', pcol);
        end loop;
        if fk.parent::text = 'auth.users' then
          execute 'select jsonb_build_object(''id'', user_id::text) from public.tenant_members where tenant_id = $1 limit 1' into prow using p_tenant;
        elsif fk.ptenant then
          execute format('select to_jsonb(q) from (select %s from %s where tenant_id = $1 order by random() limit 1) q', sel, fk.parent) into prow using p_tenant;
        else
          execute format('select to_jsonb(q) from (select %s from %s order by random() limit 1) q', sel, fk.parent) into prow;
        end if;
        continue when prow is null;
        for k in 1..array_length(fk.conkey, 1) loop
          select attname into ccol from pg_attribute where attrelid = p_tbl and attnum = fk.conkey[k];
          select attname into pcol from pg_attribute where attrelid = fk.parent and attnum = fk.confkey[k];
          continue when ccol = any(done_cols);
          continue when prow->>pcol is null;
          cols := cols || case when cols = '' then '' else ',' end || quote_ident(ccol);
          vals := vals || case when vals = '' then '' else ',' end || quote_literal(prow->>pcol) || '::' ||
                  (select format_type(atttypid, atttypmod) from pg_attribute where attrelid = p_tbl and attname = ccol);
          done_cols := done_cols || ccol;
        end loop;
      exception when others then null;
      end;
    end loop;

    -- 2) every other column
    for col in
      select a.attname as name, format_type(a.atttypid, a.atttypmod) as ftype,
             case when t.typcategory = 'A' then 'ARRAY' else format_type(a.atttypid, null) end as btype,
             a.attnotnull as notnull, (ad.adbin is not null) as has_default, (a.attidentity <> '' or a.attgenerated <> '') as auto,
             t.typtype as typtype,
             exists (select 1 from pg_constraint fc where fc.conrelid = p_tbl and fc.contype = 'f' and a.attnum = any(fc.conkey)) as is_fk
      from pg_attribute a join pg_type t on t.oid = a.atttypid
      left join pg_attrdef ad on ad.adrelid = a.attrelid and ad.adnum = a.attnum
      where a.attrelid = p_tbl and a.attnum > 0 and not a.attisdropped
    loop
      continue when col.auto or col.name = any(done_cols);
      continue when col.is_fk;  -- unresolved foreign keys stay null
      continue when minimal and not (col.notnull and not col.has_default)
        and col.name !~ '^(name|title|full_name|first_name|last_name|email|phone|status|stage|amount|total|price|start_date|due_date|date|description|sku|code)$';
      continue when minimal and col.name ~ '(end_date|_url$)' and not (col.notnull and not col.has_default);
      v := null;
      if col.has_default and col.btype in ('numeric','integer','bigint') and col.name ~ '(quantity|stock|value|balance|paid|outstanding|on_hand|reserved|allocated|posted|total)' then continue;
      elsif col.has_default and col.name not in ('status','stage','state','priority','type','kind','category') then
        if col.btype in ('uuid','boolean') or col.name ~ '(created|updated|_at$|^id$)'
           or (col.btype like 'timestamp%' and col.name !~ '(due|start|end|date|scheduled|expires|closes|opens)') then continue; end if;
      end if;
      if col.typtype = 'e' then
        execute format('select quote_literal(e::text) from unnest(enum_range(null::%s)) e order by random() limit 1', col.ftype) into v;
      else
        allowed := demo_seed.allowed(p_tbl, col.name);
        if allowed is not null and col.btype not in ('uuid','boolean','date','integer','numeric','bigint','smallint') and col.btype not like 'timestamp%' then
          v := quote_literal(allowed[1 + floor(random() * array_length(allowed,1))::int]);
        elsif col.btype = 'uuid' then
          if col.notnull and not col.has_default then v := quote_literal(gen_random_uuid()::text); else continue; end if;
        elsif col.btype in ('date') or col.btype like 'timestamp%' then
          -- ordered dates: starts in the past, ends/dues in the future
          if col.name ~ '(end|until|to_date|expir|due|close|valid_to|finish|return|check_out|checkout|deadline|renew)' then
            v := quote_literal((current_date + 15 + (random()*75)::int)::text);
          elsif col.name ~ '(start|from|begin|open|valid_from|issued|check_in|checkin|hired|joined)' then
            v := quote_literal((current_date - 60 + (random()*50)::int)::text);
          else
            v := quote_literal((current_date - (random()*90)::int)::text);
          end if;
        elsif safe and col.btype in ('integer','bigint','smallint','numeric','double precision','real') then
          v := quote_literal((1 + floor(random()*4))::int::text);
        else
          v := coalesce(demo_seed.name_for(p_tbl::text, col.name, i + (random()*1000)::int), demo_seed.guess(col.name, col.btype, i + (random()*1000)::int));
          if v is null then continue; end if;
          v := quote_literal(v);
        end if;
      end if;
      if v is null then continue; end if;
      cols := cols || case when cols = '' then '' else ',' end || quote_ident(col.name);
      vals := vals || case when vals = '' then '' else ',' end || v || '::' || col.ftype;
    end loop;

    begin
      execute format('insert into %s (%s) values (%s) returning %s::text', p_tbl, cols, vals, coalesce(quote_ident(pkcol), 'null')) into newid;
      insert into demo_seed.rows (tenant_id, tbl, row_id) values (p_tenant, p_tbl, coalesce(newid, ''));
      ok := ok + 1;
      exit;
    exception when others then
      if attempt = 4 then bad := bad + 1; end if;
      lasterr := sqlerrm;
    end;
   end loop;
  end loop;
  insert into demo_seed.log (tenant_id, tbl, ok, failed, last_error) values (p_tenant, p_tbl::text, ok, bad, lasterr);
  return ok;
end $function$;

revoke all on function demo_seed.fill(uuid, regclass, integer) from public, anon, authenticated;
