-- 977r (applied): dummy data that fills existing rows (not just new ones) keeps the old value so it can be put back.
-- demo_seed.rows lists rows added (demo_seed.clear deletes them); demo_seed.changes lists edits to existing rows
-- (demo_seed.undo_changes restores the old values, newest first). Use demo_seed.set_value to make a tracked edit.
create table if not exists demo_seed.changes (
  seq bigserial primary key,
  tenant_id uuid not null,
  tbl regclass not null,
  pk_col text not null default 'id',
  row_id text not null,
  col text not null,
  old_value text,
  at timestamptz not null default now());

create or replace function demo_seed.set_value(p_tenant uuid, p_tbl regclass, p_row_id text, p_col text, p_new text)
returns void language plpgsql set search_path = 'pg_catalog', 'demo_seed', 'public' as $$
declare old text; typ text;
begin
  select format_type(a.atttypid, a.atttypmod) into typ from pg_attribute a where a.attrelid = p_tbl and a.attname = p_col and not a.attisdropped;
  if typ is null then raise exception 'No column % on %', p_col, p_tbl; end if;
  execute format('select %I::text from %s where id::text = $1 and tenant_id = $2', p_col, p_tbl) into old using p_row_id, p_tenant;
  insert into demo_seed.changes (tenant_id, tbl, row_id, col, old_value) values (p_tenant, p_tbl, p_row_id, p_col, old);
  execute format('update %s set %I = $1::%s where id::text = $2 and tenant_id = $3', p_tbl, p_col, typ) using p_new, p_row_id, p_tenant;
end $$;

create or replace function demo_seed.undo_changes(p_tenant uuid)
returns integer language plpgsql set search_path = 'pg_catalog', 'demo_seed', 'public' as $$
declare r record; typ text; n int := 0;
begin
  for r in select * from demo_seed.changes where tenant_id = p_tenant order by seq desc loop
    begin
      select format_type(a.atttypid, a.atttypmod) into typ from pg_attribute a where a.attrelid = r.tbl and a.attname = r.col and not a.attisdropped;
      execute format('update %s set %I = $1::%s where %I::text = $2 and tenant_id = $3', r.tbl, r.col, typ, r.pk_col) using r.old_value, r.row_id, p_tenant;
      delete from demo_seed.changes where seq = r.seq;
      n := n + 1;
    exception when others then null;
    end;
  end loop;
  return n;
end $$;
revoke all on table demo_seed.changes from public, anon, authenticated;
revoke all on function demo_seed.set_value(uuid,regclass,text,text,text) from public, anon, authenticated;
revoke all on function demo_seed.undo_changes(uuid) from public, anon, authenticated;
