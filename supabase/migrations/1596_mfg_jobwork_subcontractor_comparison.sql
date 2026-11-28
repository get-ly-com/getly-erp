-- 1596: Job work subcontractor comparison.
-- One read-only function that compares subcontractors per kind of work, from the company's own job work records:
-- jobs sent, overdue right now, finished pieces back against expected, material wasted against what was sent,
-- jobs over their wastage allowance, and the average rate per piece. Plain sums, no scores.
-- Nothing is stored; no existing object is changed.

create or replace function mfg.jobwork_vendor_comparison(p_tenant uuid, p_process text default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  want text := nullif(lower(btrim(coalesce(p_process, ''))), '');
begin
  perform mfg.require_reader(p_tenant);
  return coalesce((
    with jobs as (
      select o.*, lower(btrim(o.process)) as work_key,
        coalesce(m.issued, 0) as issued, coalesce(m.returned, 0) as returned, coalesce(m.wasted, 0) as wasted
      from mfg.jobwork_orders o
      left join lateral (
        select sum(quantity) filter (where kind = 'issue') as issued,
               sum(quantity) filter (where kind = 'return') as returned,
               sum(quantity) filter (where kind = 'wastage') as wasted
        from mfg.jobwork_moves where order_id = o.id and tenant_id = p_tenant) m on true
      where o.tenant_id = p_tenant and o.status <> 'cancelled'
        and (want is null or lower(btrim(o.process)) = want)
    ), grouped as (
      select j.vendor_id, j.work_key,
        (array_agg(btrim(j.process) order by j.created_at desc))[1] as process,
        count(*) as jobs,
        count(*) filter (where j.status = 'open') as open_jobs,
        count(*) filter (where j.status = 'open' and j.due_date < current_date) as overdue_now,
        coalesce(sum(j.expected_qty) filter (where j.status <> 'open' and j.expected_qty > 0), 0) as expected_done,
        coalesce(sum(j.received_qty) filter (where j.status <> 'open' and j.expected_qty > 0), 0) as received_done,
        sum(j.issued) as material_sent,
        sum(j.wasted) as material_wasted,
        sum(greatest(j.issued - j.returned - j.wasted, 0)) filter (where j.status = 'open') as material_with_them,
        count(*) filter (where j.issued > 0 and j.wasted * 100.0 / j.issued > j.allowed_wastage_pct) as over_allowance,
        sum(j.received_qty) filter (where j.rate > 0) as rated_pieces,
        sum(j.received_qty * j.rate) filter (where j.rate > 0) as rated_value,
        max(j.issued_on) as last_sent
      from jobs j group by j.vendor_id, j.work_key
    )
    select jsonb_agg(jsonb_build_object(
        'vendor_id', g.vendor_id,
        'vendor', coalesce(v.name, 'Subcontractor'),
        'process', g.process,
        'work_key', g.work_key,
        'jobs', g.jobs,
        'open_jobs', g.open_jobs,
        'overdue_now', g.overdue_now,
        'expected_done', g.expected_done,
        'received_done', g.received_done,
        'pieces_back_pct', case when g.expected_done > 0 then round(g.received_done * 100.0 / g.expected_done, 1) end,
        'material_sent', g.material_sent,
        'material_wasted', g.material_wasted,
        'wastage_pct', case when g.material_sent > 0 then round(g.material_wasted * 100.0 / g.material_sent, 2) end,
        'material_with_them', coalesce(g.material_with_them, 0),
        'over_allowance', g.over_allowance,
        'avg_rate', case when g.rated_pieces > 0 then round(g.rated_value / g.rated_pieces, 4) end,
        'last_sent', g.last_sent)
      order by g.work_key, case when g.rated_pieces > 0 then g.rated_value / g.rated_pieces end nulls last, v.name)
    from grouped g left join accounting.vendors v on v.id = g.vendor_id and v.tenant_id = p_tenant
  ), '[]'::jsonb);
end;
$$;

revoke all on function mfg.jobwork_vendor_comparison(uuid, text) from public, anon;
grant execute on function mfg.jobwork_vendor_comparison(uuid, text) to authenticated;

notify pgrst, 'reload schema';
