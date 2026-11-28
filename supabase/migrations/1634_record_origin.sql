-- 1634: Where a record came from (sample, imported, or the company's own).
-- Owners must never mistake demo rows for real business facts. This reads the logs that already exist
-- and labels records on screen; it adds no tables and changes no data.
--   Sample   = accounting.sample_rows        (Setup "Try it with sample data", removable from Setup)
--              demo_seed.rows                (QA / demo fill functions: every row they created)
--              demo_seed.changes             (demo seed wrote sample values into an existing row -> detail 'edited')
--   Imported = public.switch_import_rows     (Switch from another system: QuickBooks, Xero, ...)
--              accounting.migration_rows     (data migration batches; rolled-back batches are ignored)
-- Read only. A caller only gets answers for records that belong to the company they are a member of.

create or replace function core.record_origin(p_tenant uuid, p_items jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_out jsonb;
begin
  if auth.uid() is null or not exists (
    select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()
  ) then
    raise exception 'Not found' using errcode = '42501';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' then
    return '{}'::jsonb;
  end if;
  if jsonb_array_length(p_items) > 500 then
    raise exception 'Ask for 500 records or fewer at a time';
  end if;

  with req as (
    select distinct x->>'kind' as kind, lower(x->>'id') as id_txt
      from jsonb_array_elements(p_items) x
     where jsonb_typeof(x) = 'object'
       and x->>'kind' in ('customer', 'vendor', 'invoice', 'bill', 'expense', 'account', 'item', 'employee', 'contact')
       and x->>'id' ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  ), typed as (
    select r.kind, r.id_txt::uuid as id,
           (case r.kind
              when 'customer' then 'accounting.customers' when 'vendor' then 'accounting.vendors'
              when 'invoice' then 'accounting.invoices' when 'bill' then 'accounting.bills'
              when 'expense' then 'accounting.expenses' when 'account' then 'accounting.accounts'
              when 'item' then 'inventory.items' when 'employee' then 'hr.employees'
              when 'contact' then 'crm.contacts' end)::regclass as tbl,
           case r.kind
              when 'customer' then 'customers' when 'vendor' then 'vendors' when 'invoice' then 'open_invoices'
              when 'bill' then 'open_bills' when 'account' then 'accounts' when 'item' then 'items'
              when 'employee' then 'employees' end as dataset
      from req r
  ), owned as (
    -- only records this company owns; ids from another company drop out here
    select t.* from typed t
     where (t.kind = 'customer' and exists (select 1 from accounting.customers x where x.id = t.id and x.tenant_id = p_tenant))
        or (t.kind = 'vendor'   and exists (select 1 from accounting.vendors x   where x.id = t.id and x.tenant_id = p_tenant))
        or (t.kind = 'invoice'  and exists (select 1 from accounting.invoices x  where x.id = t.id and x.tenant_id = p_tenant))
        or (t.kind = 'bill'     and exists (select 1 from accounting.bills x     where x.id = t.id and x.tenant_id = p_tenant))
        or (t.kind = 'expense'  and exists (select 1 from accounting.expenses x  where x.id = t.id and x.tenant_id = p_tenant))
        or (t.kind = 'account'  and exists (select 1 from accounting.accounts x  where x.id = t.id and x.tenant_id = p_tenant))
        or (t.kind = 'item'     and exists (select 1 from inventory.items x      where x.id = t.id and x.tenant_id = p_tenant))
        or (t.kind = 'employee' and exists (select 1 from hr.employees x         where x.id = t.id and x.tenant_id = p_tenant))
        or (t.kind = 'contact'  and exists (select 1 from crm.contacts x         where x.id = t.id and x.tenant_id = p_tenant))
  ), seeded as (
    select d.tbl, d.row_id from demo_seed.rows d
     where d.tenant_id = p_tenant and d.tbl in (select o.tbl from owned o)
  ), edited as (
    select distinct c.tbl, c.row_id from demo_seed.changes c
     where c.tenant_id = p_tenant and c.tbl in (select o.tbl from owned o)
  ), labelled as (
    select o.kind, o.id,
           exists (select 1 from accounting.sample_rows s where s.tenant_id = p_tenant and s.kind = o.kind and s.ref_id = o.id) as setup_sample,
           exists (select 1 from seeded s where s.tbl = o.tbl and s.row_id = o.id::text) as demo_row,
           exists (select 1 from edited e where e.tbl = o.tbl and e.row_id = o.id::text) as demo_edit,
           (select si.source from public.switch_import_rows ir
              join public.switch_imports si on si.id = ir.import_id
             where si.tenant_id = p_tenant and ir.row_id = o.id and ir.kind = o.kind
             order by si.created_at desc limit 1) as switch_source,
           (select coalesce(nullif(mb.source_system, ''), 'a file') from accounting.migration_rows mr
              join accounting.migration_batches mb on mb.id = mr.batch_id
             where mb.tenant_id = p_tenant and mr.tenant_id = p_tenant and mr.record_id = o.id
               and mb.dataset = o.dataset and mb.rolled_back_at is null
             order by mb.created_at desc limit 1) as migration_source
      from owned o
  )
  select coalesce(jsonb_object_agg(l.id::text, jsonb_build_object(
           'kind', l.kind,
           'origin', case when l.setup_sample or l.demo_row or l.demo_edit then 'sample' else 'imported' end,
           'detail', case when l.setup_sample then 'setup_sample'
                          when l.demo_row then 'demo_seed'
                          when l.demo_edit then 'edited'
                          when l.switch_source is not null then 'switch'
                          else 'migration' end,
           'source', case when l.setup_sample or l.demo_row or l.demo_edit then null
                          else coalesce(l.switch_source, l.migration_source) end)), '{}'::jsonb)
    into v_out
    from labelled l
   where l.setup_sample or l.demo_row or l.demo_edit or l.switch_source is not null or l.migration_source is not null;

  return v_out;
end;
$function$;

-- Company-level: does this company still hold sample data, and how much of it can the owner remove from Setup?
create or replace function core.sample_data_summary(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_setup int;
  v_seeded int;
  v_edited int;
begin
  if auth.uid() is null or not exists (
    select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid()
  ) then
    raise exception 'Not found' using errcode = '42501';
  end if;
  -- Setup sample rows that still exist (the log can outlive rows deleted by hand)
  select count(*) into v_setup from accounting.sample_rows s
   where s.tenant_id = p_tenant
     and ((s.kind = 'customer' and exists (select 1 from accounting.customers x where x.id = s.ref_id and x.tenant_id = p_tenant))
       or (s.kind = 'invoice'  and exists (select 1 from accounting.invoices x  where x.id = s.ref_id and x.tenant_id = p_tenant and x.status <> 'void'))
       or (s.kind = 'expense'  and exists (select 1 from accounting.expenses x  where x.id = s.ref_id and x.tenant_id = p_tenant)));
  select count(*) into v_seeded from demo_seed.rows where tenant_id = p_tenant;
  select count(distinct (tbl, row_id)) into v_edited from demo_seed.changes where tenant_id = p_tenant;
  return jsonb_build_object(
    'has_sample', (v_setup + v_seeded + v_edited) > 0,
    'removable', v_setup,     -- accounting.remove_sample_data clears these (Setup page button)
    'seeded', v_seeded,       -- rows from the demo / QA fill; only Get-ly support can clear these
    'edited', v_edited);
end;
$function$;

revoke all on function core.record_origin(uuid, jsonb) from public, anon;
revoke all on function core.sample_data_summary(uuid) from public, anon;
grant execute on function core.record_origin(uuid, jsonb) to authenticated;
grant execute on function core.sample_data_summary(uuid) to authenticated;

notify pgrst, 'reload schema';
