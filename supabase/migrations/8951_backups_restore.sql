-- 8951 Backups, part 2: comparing a backup with today, putting records back, and undoing that. See 8950 for how it all fits
-- together. Undo: supabase/rollback/8950_backups_down.sql

create or replace function backup.label(p_tbl text) returns text
language sql immutable set search_path to '' as $$
  select accounting.portability_module_label(split_part(p_tbl, '.', 1)) || ' > ' || replace(substr(p_tbl, strpos(p_tbl, '.') + 1), '_', ' ')
$$;

create or replace function backup.records(p_n bigint) returns text
language sql immutable set search_path to '' as $$ select p_n || case when p_n = 1 then ' record' else ' records' end $$;

-- The pieces of SQL every step below needs for one table
create or replace function backup.shape(p_restore uuid, p_tenant uuid, p_tbl text, p_columns text[])
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_oid oid := to_regclass(backup.q(p_tbl)); v_pk text[]; v_cols text[]; v_live text[]; v_set text[]; v_need text; v_scope text; v_sel text;
begin
  if v_oid is null then return null; end if;
  v_pk := backup.pk_cols(p_tbl);
  if v_pk is null then return null; end if;
  select array_agg(a.attname::text order by a.attnum),
         array_agg(a.attname::text order by a.attnum) filter (where a.attname = any(p_columns) and a.attgenerated = ''),
         array_agg(a.attname::text order by a.attnum) filter (where a.attname = any(p_columns) and a.attgenerated = '' and a.attidentity <> 'a' and not a.attname = any(v_pk)),
         string_agg(a.attname::text, ', ') filter (where a.attnotnull and not a.atthasdef and a.attidentity = '' and a.attgenerated = '' and not a.attname = any(p_columns))
    into v_live, v_cols, v_set, v_need
    from pg_catalog.pg_attribute a where a.attrelid = v_oid and a.attnum > 0 and not a.attisdropped;
  if 'tenant_id' = any(v_live) then
    v_scope := format('c.tenant_id = %L::uuid', p_tenant);
  else
    select l.select_sql into v_sel from backup.table_list l where l.tbl = p_tbl and l.tenant_id = p_tenant and l.owner_id = p_restore;
    -- No rows now means nothing in scope
    v_scope := case when v_sel is null then 'false'
      else format('exists (select 1 from (%s) z where %s)', v_sel, (select string_agg(format('z.%1$I = c.%1$I', x), ' and ') from unnest(v_pk) x)) end;
  end if;
  return jsonb_build_object(
    'table', backup.q(p_tbl),
    'scope', v_scope,
    'needs', v_need,
    'cols', (select string_agg(quote_ident(x), ', ') from unnest(v_cols) x),
    'set', (select string_agg(format('%1$I = r.%1$I', x), ', ') from unnest(v_set) x),
    'join', (select string_agg(format('c.%1$I = r.%1$I', x), ' and ') from unnest(v_pk) x),
    'pk_c', 'jsonb_build_object(' || (select string_agg(format('%L, c.%I', x, x), ', ') from unnest(v_pk) x) || ')',
    'rows', format('select r.*, s.row_data as row_data__ from backup.restore_rows s cross join lateral jsonb_populate_record(null::%s, s.row_data) r where s.restore_id = %L and s.tbl = %L',
                   backup.q(p_tbl), p_restore, p_tbl),
    -- Compare only columns both sides have
    'differs', format('(to_jsonb(c) - %L::text[]) <> (r.row_data__ - %L::text[])',
                      array(select x from unnest(v_live) x where not x = any(v_cols)), array(select x from unnest(p_columns) x where not x = any(v_cols))));
end $$;

-- Triggers are off during a restore, so nothing else checks what may go along with a removed record. Returns why a record in
-- p_tbl may not, or null when it may (ordinary history lines, like a reminder log, leave with their record as they do in daily use).
create or replace function backup.hold_reason(p_restore uuid, p_tbl text, p_mode text, p_modules text[]) returns text
language plpgsql stable security definer set search_path to '' as $$
begin
  if backup.shared(p_tbl) then return 'they are shared with another company'; end if;
  if backup.evidence(split_part(p_tbl, '.', 1), substr(p_tbl, strpos(p_tbl, '.') + 1)) then return 'they are proof that is kept for good'; end if;
  if backup.mode_of(p_tbl) <> 'restore' then return null; end if;
  if p_mode = 'undo' then return 'they were made after the restore'; end if;
  if p_modules <> '{}' and not split_part(p_tbl, '.', 1) = any(p_modules) then return 'that part was not ticked'; end if;
  if not exists (select 1 from backup.restore_tables where restore_id = p_restore and tbl = p_tbl) then return 'the backup knows nothing about them'; end if;
  return null;
end $$;

-- What hangs on the records of one list that were added since the backup: how much leaves with them, and how much may not
create or replace function backup.hangs_on(p_restore uuid, p_tenant uuid, p_tbl text, s jsonb, out goes bigint, out held bigint, out why text)
language plpgsql security definer set search_path to '' as $$
declare k record; n bigint; v_reason text;
begin
  goes := 0; held := 0;
  for k in select c.confdeltype, cn.nspname || '.' || cc.relname as child,
      (select string_agg(format('h.%I = c.%I', ca.attname, pa.attname), ' and ') from unnest(c.conkey, c.confkey) u(a, b)
         join pg_catalog.pg_attribute ca on ca.attrelid = c.conrelid and ca.attnum = u.a join pg_catalog.pg_attribute pa on pa.attrelid = c.confrelid and pa.attnum = u.b) as link,
      exists (select 1 from pg_catalog.pg_attribute a where a.attrelid = c.conrelid and a.attname = 'tenant_id' and not a.attisdropped) as has_tenant
    from pg_catalog.pg_constraint c join pg_catalog.pg_class cc on cc.oid = c.conrelid join pg_catalog.pg_namespace cn on cn.oid = cc.relnamespace
    where c.contype = 'f' and c.conparentid = 0 and c.confrelid = to_regclass(backup.q(p_tbl)) and c.confdeltype not in ('n', 'd')
      and (cc.relkind = 'p' or pg_catalog.pg_relation_size(cc.oid) > 0)
  loop
    v_reason := backup.hold_reason(p_restore, k.child, 'rewind', '{}');
    -- Lists that go back themselves were already counted as "added since"
    if v_reason is null and backup.mode_of(k.child) = 'restore' then continue; end if;
    execute format('with r as materialized (%s) select count(*) from %s h where %s exists (select 1 from %s c where %s and %s and not exists (select 1 from r where %s))',
      s->>'rows', backup.q(k.child), case when k.has_tenant then format('h.tenant_id = %L::uuid and', p_tenant) else '' end, s->>'table', k.link, s->>'scope', s->>'join') into n;
    if n = 0 then continue; end if;
    if v_reason is null and k.confdeltype = 'c' then goes := goes + n;
    else
      held := held + n;
      why := format('"%s" has %s tied to records added since, and %s', backup.label(k.child), backup.records(n), coalesce(v_reason, 'they can''t be left without them'));
    end if;
  end loop;
end $$;

-- Counts what a restore would do. Changes nothing.
create or replace function backup.compare(p_restore uuid) returns void
language plpgsql security definer set search_path to '' set timezone to 'UTC' as $$
declare x backup.restores; t record; s jsonb; m bigint; ch bigint; nw bigint; v_note text; v_hang record;
begin
  select * into x from backup.restores where id = p_restore;
  -- Lists the backup saw empty and that hold records now matter when going back in time. A list it never saw (added or renamed
  -- by a later ErpJoy version, or a backup without records) is left alone: "not in the backup" does not mean "added since".
  insert into backup.restore_tables (restore_id, tenant_id, tbl, module, mode, columns, row_count)
  select p_restore, x.tenant_id, l.tbl, l.module, l.mode, l.columns, 0 from backup.table_list l
  where l.owner_id = p_restore and l.mode = 'restore' and l.tbl = any(x.empty_tables)
  on conflict (restore_id, tbl) do nothing;
  perform backup.need_room(array(select tbl from backup.restore_tables where restore_id = p_restore and mode <> 'copy_only'));
  for t in select * from backup.restore_tables where restore_id = p_restore and mode <> 'copy_only' loop
    s := backup.shape(p_restore, x.tenant_id, t.tbl, t.columns);
    if s is null then
      update backup.restore_tables set mode = 'copy_only', note = 'This list no longer exists in ErpJoy' where restore_id = p_restore and tbl = t.tbl;
      continue;
    end if;
    execute format('with r as materialized (%s) select count(*) filter (where c.ctid is null), count(*) filter (where c.ctid is not null and %s) from r left join %s c on %s',
                   s->>'rows', s->>'differs', s->>'table', s->>'join') into m, ch;
    nw := 0; v_hang := null;
    if t.mode = 'restore' then
      execute format('with r as materialized (%s) select count(*) from %s c where %s and not exists (select 1 from r where %s)',
                     s->>'rows', s->>'table', s->>'scope', s->>'join') into nw;
    end if;
    select 0::bigint as goes, 0::bigint as held, null::text as why into v_hang;
    if x.mode = 'rewind' and nw > 0 then select * into v_hang from backup.hangs_on(p_restore, x.tenant_id, t.tbl, s); end if;
    v_note := coalesce(v_hang.why, case when m > 0 and s->>'needs' is not null then 'Deleted records here can''t come back: they need a password or key, which backups never hold' end);
    update backup.restore_tables set missing = m, changed = case when t.mode = 'restore' then ch else 0 end, newer = nw, goes_with = v_hang.goes, blocked = v_hang.held, note = v_note
     where restore_id = p_restore and tbl = t.tbl;
  end loop;
end $$;

create or replace function backup.keep(p_restore uuid, p_tenant uuid, p_tbl text, p_pk jsonb, p_action text, p_before jsonb) returns boolean
language plpgsql security definer set search_path to '' as $$
begin
  -- The first picture of a row is the true "before". A row we added and then dropped leaves no trace.
  if p_action = 'removed' and exists (select 1 from backup.undo_rows where restore_id = p_restore and tbl = p_tbl and pk = p_pk and action = 'added') then
    delete from backup.undo_rows where restore_id = p_restore and tbl = p_tbl and pk = p_pk;
    return true;
  end if;
  insert into backup.undo_rows (restore_id, tenant_id, tbl, pk, action, before) values (p_restore, p_tenant, p_tbl, p_pk, p_action, p_before)
  on conflict (restore_id, tbl, pk) do update set action = 'removed' where backup.undo_rows.action = 'changed' and excluded.action = 'removed';
  return true;
end $$;

-- Links between tables where one side was touched by this restore
create or replace function backup.links(p_restore uuid) returns table (child text, parent text, on_delete "char", ccols text[], pcols text[], nullable text[], has_tenant boolean, parent_gone boolean, child_put boolean)
language sql stable security definer set search_path to '' as $$
  with o as (select to_regclass(backup.q(tbl))::oid as id, bool_or(action <> 'removed') as put, bool_or(action = 'removed') as gone from backup.undo_rows where restore_id = p_restore group by tbl)
  select cn.nspname || '.' || cc.relname, pn.nspname || '.' || pc.relname, c.confdeltype,
    (select array_agg(a.attname::text order by u.ord) from unnest(c.conkey) with ordinality u(n, ord) join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = u.n),
    (select array_agg(a.attname::text order by u.ord) from unnest(c.confkey) with ordinality u(n, ord) join pg_catalog.pg_attribute a on a.attrelid = c.confrelid and a.attnum = u.n),
    (select array_agg(a.attname::text) from unnest(c.conkey) u(n) join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = u.n where not a.attnotnull and a.attname <> 'tenant_id'),
    exists (select 1 from pg_catalog.pg_attribute a where a.attrelid = c.conrelid and a.attname = 'tenant_id' and not a.attisdropped),
    coalesce(p.gone, false), coalesce(h.put, false)
  from pg_catalog.pg_constraint c
  join pg_catalog.pg_class cc on cc.oid = c.conrelid join pg_catalog.pg_namespace cn on cn.oid = cc.relnamespace
  join pg_catalog.pg_class pc on pc.oid = c.confrelid join pg_catalog.pg_namespace pn on pn.oid = pc.relnamespace
  left join o h on h.id = c.conrelid left join o p on p.id = c.confrelid
  where c.contype = 'f' and c.conparentid = 0 and (h.put or p.gone) and (cc.relkind = 'p' or pg_catalog.pg_relation_size(cc.oid) > 0)
$$;

-- Triggers are off, so the database did not check links between records. This does, for two kinds of broken link:
--   gone  a record points at one this restore removed. History lines go along and optional links are cleared, as the table
--         itself says. Anything else stops the restore: it is never removed behind the owner's back.
--   put   a record this restore brought back points at one that is not there. An optional link is cleared.
-- Links that were already broken before the restore are not touched.
create or replace function backup.settle(p_restore uuid, p_tenant uuid, p_mode text, p_modules text[]) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare k record; v_side text; v_child text; v_orphan text; v_where text; v_pk text; v_reason text; v_n bigint; v_total bigint; v_round int := 0;
  v_cleared bigint := 0; v_dropped bigint := 0; v_added boolean;
begin
  loop
    v_round := v_round + 1; v_total := 0;
    if v_round > 25 then raise exception 'The links between these records could not be settled. Nothing was changed.'; end if;
    for k in select * from backup.links(p_restore) loop
      v_child := backup.q(k.child);
      select 'jsonb_build_object(' || string_agg(format('%L, c.%I', x, x), ', ') || ')' into v_pk from unnest(backup.pk_cols(k.child)) x;
      v_orphan := case when k.has_tenant then format('c.tenant_id = %L::uuid and ', p_tenant) else '' end || (select string_agg(format('c.%I is not null', x), ' and ') from unnest(k.ccols) x)
        || format(' and not exists (select 1 from %s p where %s)', backup.q(k.parent), (select string_agg(format('p.%I = c.%I', p, c), ' and ') from unnest(k.pcols, k.ccols) u(p, c)));
      foreach v_side in array array['gone', 'put'] loop
        continue when (v_side = 'gone' and not k.parent_gone) or (v_side = 'put' and (not k.child_put or v_pk is null));
        v_where := v_orphan || case v_side
          when 'gone' then format(' and exists (select 1 from backup.undo_rows u where u.restore_id = %L and u.tbl = %L and u.action = ''removed'' and %s)', p_restore, k.parent,
            (select string_agg(format('coalesce(u.before, u.pk)->>%L = c.%I::text', p, c), ' and ') from unnest(k.pcols, k.ccols) u(p, c)))
          else format(' and exists (select 1 from backup.undo_rows u where u.restore_id = %L and u.tbl = %L and u.action <> ''removed'' and u.pk = %s)', p_restore, k.child, v_pk) end;
        execute format('select count(*) from %s c where %s', v_child, v_where) into v_n;
        continue when v_n = 0;
        v_total := v_total + v_n;

        if v_side = 'gone' then
          v_reason := case when k.on_delete = 'c' then backup.hold_reason(p_restore, k.child, p_mode, p_modules)
                           when k.on_delete in ('n', 'd') and k.nullable is not null and not backup.shared(k.child) then null
                           else coalesce(backup.hold_reason(p_restore, k.child, p_mode, p_modules), 'they can''t be left without them') end;
          if v_pk is null then v_reason := coalesce(v_reason, 'they can''t be put back later'); end if;
          if v_reason is not null then
            raise exception '"%" has % tied to records in "%" that would go, and %. Nothing was changed.', backup.label(k.child), backup.records(v_n), backup.label(k.parent), v_reason;
          end if;
        end if;
        if v_side = 'gone' and k.on_delete = 'c' then
          execute format('with d as (delete from %s c where %s returning %s as pk, to_jsonb(c) as j) select count(backup.keep(%L, %L, %L, d.pk, ''removed'', d.j)) from d',
                         v_child, v_where, v_pk, p_restore, p_tenant, k.child);
        elsif k.nullable is not null then
          -- Read the condition once: keeping a picture of the row would change what it matches
          execute format('with h as materialized (select c.ctid as at, %s as pk, to_jsonb(c) as j from %s c where %s), b as materialized (select h.at, backup.keep(%L, %L, %L, h.pk, ''changed'', h.j) from h) '
            || 'update %s c set %s from b where c.ctid = b.at', v_pk, v_child, v_where, p_restore, p_tenant, k.child, v_child, (select string_agg(format('%I = null', x), ', ') from unnest(k.nullable) x));
          v_cleared := v_cleared + v_n;
        else
          execute format('select bool_and(exists (select 1 from backup.undo_rows u where u.restore_id = %L and u.tbl = %L and u.pk = %s and u.action = ''added'')) from %s c where %s',
                         p_restore, k.child, v_pk, v_child, v_where) into v_added;
          if not (p_mode = 'add' and v_added) then
            raise exception '"%" has % tied to records in "%" that would not be there. Choose both parts together. Nothing was changed.', backup.label(k.child), backup.records(v_n), backup.label(k.parent);
          end if;
          execute format('with d as (delete from %s c where %s returning %s as pk, to_jsonb(c) as j) select count(backup.keep(%L, %L, %L, d.pk, ''removed'', d.j)) from d',
                         v_child, v_where, v_pk, p_restore, p_tenant, k.child);
          v_dropped := v_dropped + v_n;
        end if;
      end loop;
    end loop;
    exit when v_total = 0;
  end loop;
  return jsonb_build_object('links_cleared', v_cleared, 'left_out', v_dropped);
end $$;

create or replace function backup.check_locks(p_restore uuid) returns void
language plpgsql stable security definer set search_path to '' as $$
declare n bigint;
begin
  select count(*) + coalesce(sum((select count(*) from pg_catalog.pg_index i where i.indrelid = to_regclass(backup.q(t.tbl)))), 0) into n
    from backup.restore_tables t join backup.restores x on x.id = t.restore_id
    where t.restore_id = p_restore and t.mode <> 'copy_only' and (x.modules = '{}' or t.module = any(x.modules))
      and (t.missing > 0 or (x.mode = 'rewind' and (t.changed > 0 or t.newer > 0)));
  if n > 1500 then raise exception 'That is too much for one restore. Choose fewer modules and do it in two or three goes.'; end if;
end $$;

create or replace function backup.apply(p_restore uuid) returns jsonb
language plpgsql security definer set search_path to '' set timezone to 'UTC' as $$
declare x backup.restores; t record; s jsonb; v_settled jsonb; v_added bigint; v_changed bigint; v_removed bigint;
begin
  select * into x from backup.restores where id = p_restore for update;
  if x.status <> 'applying' then raise exception 'This restore is not waiting to run'; end if;
  perform pg_advisory_xact_lock(hashtextextended('backup-restore:' || x.tenant_id::text, 0));
  perform backup.check_locks(p_restore);
  -- The unpacked rows live in an unlogged table that a database crash empties. Going back with rows missing would delete good records.
  if exists (select 1 from backup.restore_tables r where r.restore_id = p_restore and r.mode <> 'copy_only'
             and r.row_count <> (select count(*) from backup.restore_rows w where w.restore_id = p_restore and w.tbl = r.tbl)) then
    raise exception 'The unpacked backup is not complete any more. Start the restore again. Nothing was changed.';
  end if;
  execute 'set local session_replication_role = replica';
  delete from backup.undo_rows where restore_id = p_restore;

  -- Child tables first: which of their rows are ours is worked out through the parent
  for t in select r.* from backup.restore_tables r
           where r.restore_id = p_restore and r.mode <> 'copy_only' and (x.modules = '{}' or r.module = any(x.modules))
             and (r.missing > 0 or (x.mode = 'rewind' and (r.changed > 0 or r.newer > 0)))
           order by ('tenant_id' = any(r.columns)), r.tbl
  loop
    s := backup.shape(p_restore, x.tenant_id, t.tbl, t.columns);
    if s is null then continue; end if;
    begin
      if x.mode = 'rewind' and t.mode = 'restore' then
        execute format('with r as materialized (%s), d as (delete from %s c where %s and not exists (select 1 from r where %s) returning %s as pk, to_jsonb(c) as j) '
          || 'insert into backup.undo_rows (restore_id, tenant_id, tbl, pk, action, before) select %L, %L, %L, pk, ''removed'', j from d',
          s->>'rows', s->>'table', s->>'scope', s->>'join', s->>'pk_c', p_restore, x.tenant_id, t.tbl);
        if s->>'set' is not null then
          execute format('with r as materialized (%1$s), k as (insert into backup.undo_rows (restore_id, tenant_id, tbl, pk, action, before) '
            || 'select %2$L, %3$L, %4$L, %5$s, ''changed'', to_jsonb(c) from %6$s c join r on %7$s where %8$s and %9$s) '
            || 'update %6$s c set %10$s from r where %7$s and %8$s and %9$s',
            s->>'rows', p_restore, x.tenant_id, t.tbl, s->>'pk_c', s->>'table', s->>'join', s->>'scope', s->>'differs', s->>'set');
        end if;
      end if;
      if s->>'needs' is null then
        execute format('with r as materialized (%s), i as (insert into %s as c (%s) overriding system value select %s from r '
          || 'where not exists (select 1 from %s c where %s) on conflict do nothing returning %s as pk) '
          || 'insert into backup.undo_rows (restore_id, tenant_id, tbl, pk, action) select %L, %L, %L, pk, ''added'' from i '
          || 'on conflict (restore_id, tbl, pk) do nothing',
          s->>'rows', s->>'table', s->>'cols', s->>'cols', s->>'table', s->>'join', s->>'pk_c', p_restore, x.tenant_id, t.tbl);
      end if;
    exception when integrity_constraint_violation or data_exception or raise_exception then
      raise exception '%: %. Nothing was changed.', backup.label(t.tbl), sqlerrm;
    end;
  end loop;

  -- Only what the check counted may go. Someone may have added a record in the seconds since.
  select count(*) filter (where action = 'removed'), count(*) filter (where action = 'changed') into v_removed, v_changed from backup.undo_rows where restore_id = p_restore;
  if v_removed > (select coalesce(sum(newer), 0) from backup.restore_tables where restore_id = p_restore) or v_changed > (select coalesce(sum(changed), 0) from backup.restore_tables where restore_id = p_restore) then
    raise exception 'Records were added or changed while the restore was starting. Start it again. Nothing was changed.';
  end if;
  v_settled := backup.settle(p_restore, x.tenant_id, x.mode, x.modules);
  execute 'set local session_replication_role = origin';
  select count(*) filter (where action = 'added'), count(*) filter (where action = 'changed'), count(*) filter (where action = 'removed')
    into v_added, v_changed, v_removed from backup.undo_rows where restore_id = p_restore;
  return v_settled || jsonb_build_object('added', v_added, 'changed', v_changed, 'removed', v_removed,
    'clashed', greatest((select coalesce(sum(missing), 0) from backup.restore_tables r where r.restore_id = p_restore and r.mode <> 'copy_only'
        and (x.modules = '{}' or r.module = any(x.modules))) - v_added - (v_settled->>'left_out')::bigint, 0));
end $$;

create or replace function backup.undo(p_restore uuid) returns jsonb
language plpgsql security definer set search_path to '' set timezone to 'UTC' as $$
declare x backup.restores; t record; v_q text; v_cols text; v_set text; v_join text; v_pkj text; v_n bigint := 0; v_c bigint; v_undo uuid := gen_random_uuid();
begin
  select * into x from backup.restores where id = p_restore for update;
  if x.status <> 'undoing' then raise exception 'This restore is not waiting to be undone'; end if;
  perform pg_advisory_xact_lock(hashtextextended('backup-restore:' || x.tenant_id::text, 0));
  execute 'set local session_replication_role = replica';
  for t in select distinct tbl from backup.undo_rows where restore_id = p_restore order by 1 loop
    if to_regclass(backup.q(t.tbl)) is null then continue; end if;
    v_q := backup.q(t.tbl);
    select string_agg(quote_ident(a.attname), ', ' order by a.attnum) filter (where a.attgenerated = ''),
           string_agg(format('%1$I = r.%1$I', a.attname), ', ') filter (where a.attgenerated = '' and a.attidentity <> 'a' and not a.attname::text = any(backup.pk_cols(t.tbl)))
      into v_cols, v_set from pg_catalog.pg_attribute a where a.attrelid = to_regclass(v_q) and a.attnum > 0 and not a.attisdropped;
    select string_agg(format('c.%1$I = r.%1$I', p), ' and ') into v_join from unnest(backup.pk_cols(t.tbl)) p;
    v_pkj := format('select r.* from backup.undo_rows u cross join lateral jsonb_populate_record(null::%s, %%s) r where u.restore_id = %L and u.tbl = %L and u.action = %%L', v_q, p_restore, t.tbl);
    -- Keep a picture of what leaves: settling the links below needs to know what other records pointed at
    execute format('with d as (delete from %s c using (%s) r where %s returning jsonb_build_object(%s) as pk, to_jsonb(c) as j) update backup.undo_rows u set before = d.j from d where u.restore_id = %L and u.tbl = %L and u.pk = d.pk',
      v_q, format(v_pkj, 'u.pk', 'added'), v_join, (select string_agg(format('%L, c.%I', p, p), ', ') from unnest(backup.pk_cols(t.tbl)) p), p_restore, t.tbl);
    get diagnostics v_c = row_count; v_n := v_n + v_c;
    if v_set is not null then
      execute format('update %s c set %s from (%s) r where %s', v_q, v_set, format(v_pkj, 'u.before', 'changed'), v_join);
      get diagnostics v_c = row_count; v_n := v_n + v_c;
    end if;
    execute format('insert into %s (%s) overriding system value select %s from (%s) r on conflict do nothing', v_q, v_cols, v_cols, format(v_pkj, 'u.before', 'removed'));
    get diagnostics v_c = row_count; v_n := v_n + v_c;
  end loop;
  -- Records made after the restore may point at rows that are leaving again: check links the same way, from the other side
  insert into backup.restores (id, tenant_id, file_name, mode, status) values (v_undo, x.tenant_id, 'undo', 'rewind', 'done');
  insert into backup.undo_rows (restore_id, tenant_id, tbl, pk, action, before)
  select v_undo, tenant_id, tbl, pk, case action when 'added' then 'removed' when 'removed' then 'added' else 'changed' end, before
  from backup.undo_rows where restore_id = p_restore;
  perform backup.settle(v_undo, x.tenant_id, 'undo', '{}');
  delete from backup.restores where id = v_undo;
  execute 'set local session_replication_role = origin';
  delete from backup.undo_rows where restore_id = p_restore;
  return jsonb_build_object('rows', v_n);
end $$;

do $$
declare f record;
begin
  -- Nothing in schema backup can be called from outside, except the two checks the storage rules run as the caller
  for f in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'backup' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
  end loop;
  grant usage on schema backup to anon, authenticated;
  grant execute on function backup.file_pass(text, boolean) to anon;
  grant execute on function backup.owner_upload(text) to authenticated;
end $$;
