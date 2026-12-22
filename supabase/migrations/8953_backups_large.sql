-- 8953 Backups for very large companies.
-- Making a backup, and checking what a restore would change, looked at every list of a company in one step. That held a lock on
-- each list and each of its indexes until the end: a company using 700 lists or more needed more locks than the database has.
-- Now each list is looked at in its own sub-step that is always rolled back (errcode BKUP1), which lets its locks go. What was
-- read stays, because plpgsql variables and returned rows survive that. Any other error still stops the job.
-- Undo: run the same three functions from 8950, 8951 and 8952 again.

-- STABLE matters: every list is read as it was at the moment the backup began, although the locks come and go
create or replace function backup.read_rows(p_run uuid)
returns table (tbl text, row_count int, lines text) language plpgsql stable security definer
set search_path to '' set timezone to 'UTC' as $$
declare t record;
begin
  for t in select * from backup.table_list l where l.owner_id = p_run order by l.tbl loop
    begin
      return query execute format(
        'select %L::text, count(*)::int, string_agg(j, E''\n'') from (select j, div(sum(length(j)) over (rows unbounded preceding), 1000000) as piece '
        || 'from (select (to_jsonb(q) - $1)::text as j from (%s) q) a) b group by piece', t.tbl, t.select_sql) using t.left_out;
      raise exception using errcode = 'BKUP1';
    exception when sqlstate 'BKUP1' then null;
    end;
  end loop;
end $$;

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
  perform backup.need_room('{}');
  for t in select * from backup.restore_tables where restore_id = p_restore and mode <> 'copy_only' loop
    s := backup.shape(p_restore, x.tenant_id, t.tbl, t.columns);
    if s is null then
      update backup.restore_tables set mode = 'copy_only', note = 'This list no longer exists in ErpJoy' where restore_id = p_restore and tbl = t.tbl;
      continue;
    end if;
    begin
      execute format('with r as materialized (%s) select count(*) filter (where c.ctid is null), count(*) filter (where c.ctid is not null and %s) from r left join %s c on %s',
                     s->>'rows', s->>'differs', s->>'table', s->>'join') into m, ch;
      nw := 0; v_hang := null;
      if t.mode = 'restore' then
        execute format('with r as materialized (%s) select count(*) from %s c where %s and not exists (select 1 from r where %s)',
                       s->>'rows', s->>'table', s->>'scope', s->>'join') into nw;
      end if;
      select 0::bigint as goes, 0::bigint as held, null::text as why into v_hang;
      if x.mode = 'rewind' and nw > 0 then select * into v_hang from backup.hangs_on(p_restore, x.tenant_id, t.tbl, s); end if;
      raise exception using errcode = 'BKUP1';
    exception when sqlstate 'BKUP1' then null;
    end;
    v_note := coalesce(v_hang.why, case when m > 0 and s->>'needs' is not null then 'Deleted records here can''t come back: they need a password or key, which backups never hold' end);
    update backup.restore_tables set missing = m, changed = case when t.mode = 'restore' then ch else 0 end, newer = nw, goes_with = v_hang.goes, blocked = v_hang.held, note = v_note
     where restore_id = p_restore and tbl = t.tbl;
  end loop;
end $$;

-- need_room('{}') now only asks whether the rest of ErpJoy leaves enough room
create or replace function planning.backup_srv_capture(p_key text, p_run uuid) returns jsonb
language plpgsql security definer set search_path to '' set statement_timeout to '110s' as $$
declare v_bytes bigint; v_rows bigint; v_tables int;
begin
  perform backup.need_server(p_key);
  if not exists (select 1 from backup.runs where id = p_run and status = 'working') then raise exception 'That job is not open'; end if;
  perform backup.need_room('{}');
  delete from backup.chunks where run_id = p_run;
  insert into backup.chunks (run_id, tbl, row_count, lines) select p_run, x.tbl, x.row_count, x.lines from backup.read_rows(p_run) x;
  select coalesce(sum(length(lines)), 0), coalesce(sum(row_count), 0), count(distinct tbl) into v_bytes, v_rows, v_tables from backup.chunks where run_id = p_run;
  -- The list now says exactly what is in the file
  update backup.table_list l set row_count = coalesce((select sum(c.row_count) from backup.chunks c where c.run_id = p_run and c.tbl = l.tbl), 0) where l.owner_id = p_run;
  delete from backup.table_list where owner_id = p_run and row_count = 0;
  update backup.runs set taken_at = now(), row_count = v_rows, table_count = v_tables where id = p_run;
  return jsonb_build_object('bytes', v_bytes, 'rows', v_rows, 'taken_at', now(), 'last', (select max(seq) from backup.chunks where run_id = p_run),
    'empty', (select to_jsonb(empty_tables) from backup.runs where id = p_run),
    'tables', coalesce((select jsonb_agg(jsonb_build_object('tbl', tbl, 'module', module, 'mode', mode, 'rows', row_count, 'columns', columns, 'left_out', left_out) order by tbl)
      from backup.table_list where owner_id = p_run), '[]'::jsonb));
end $$;
