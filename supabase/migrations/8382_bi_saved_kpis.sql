-- 8382 Saved KPIs: name a number from the monthly mart (8380), set a target and whether higher or lower is better,
-- and see last full month against it with a plain Why?.
--   measures   sales, purchases, expenses, left_over (sales - purchases - expenses), margin_pct (left_over / sales * 100)
--   status     on_track when last full month meets the target in the better direction, else off_track; no_data when the
--              month has no rows in the mart yet
-- Owners, admins and accountants (analytics.ceo_role). At most 50 per company. Rules only, no AI.

create table if not exists analytics.bi_saved_kpis (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 80),
  measure text not null check (measure in ('sales', 'purchases', 'expenses', 'left_over', 'margin_pct')),
  target numeric not null,
  better text not null default 'higher' check (better in ('higher', 'lower')),
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists bi_saved_kpis_tenant on analytics.bi_saved_kpis (tenant_id);

alter table analytics.bi_saved_kpis enable row level security;
drop policy if exists bi_saved_kpis_read on analytics.bi_saved_kpis;
create policy bi_saved_kpis_read on analytics.bi_saved_kpis for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = bi_saved_kpis.tenant_id and m.user_id = auth.uid()));
revoke all on analytics.bi_saved_kpis from public, anon;
grant select on analytics.bi_saved_kpis to authenticated;

-- Internal: one measure for one month from the mart (null when the month has no rows).
create or replace function analytics.bi8382_value(p_tenant uuid, p_measure text, p_month date)
returns numeric language sql stable security definer set search_path to '' as $f$
  with t as (
    select coalesce(sum(amount) filter (where module = 'sales'), 0) s,
           coalesce(sum(amount) filter (where module = 'purchases'), 0) p,
           coalesce(sum(amount) filter (where module = 'expenses'), 0) e,
           count(*) n
      from analytics.bi_month_mart where tenant_id = p_tenant and month = p_month
  )
  select case when n = 0 then null
              when p_measure = 'sales' then s when p_measure = 'purchases' then p when p_measure = 'expenses' then e
              when p_measure = 'left_over' then s - p - e
              when p_measure = 'margin_pct' then round(100 * (s - p - e) / nullif(s, 0), 1) end
    from t
$f$;

create or replace function analytics.bi8382_list(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  v_last date := (date_trunc('month', current_date) - interval '1 month')::date;
  v_prev date := (date_trunc('month', current_date) - interval '2 months')::date;
  v_rows jsonb;
begin
  perform analytics.ceo_role(p_tenant);
  select coalesce(jsonb_agg(x order by x->>'name'), '[]'::jsonb) into v_rows from (
    select jsonb_build_object('id', k.id, 'name', k.name, 'measure', k.measure, 'target', k.target, 'better', k.better,
             'value', v.cur, 'previous', v.prev,
             'status', case when v.cur is null then 'no_data'
                            when (k.better = 'higher' and v.cur >= k.target) or (k.better = 'lower' and v.cur <= k.target) then 'on_track'
                            else 'off_track' end,
             'why', case when v.cur is null then format('No figures for %s yet. Refresh the summary on Business at a glance.', to_char(v_last, 'FMMonth YYYY'))
                         else format('%s was %s in %s against a target of %s (%s is better)%s.', k.name, v.cur, to_char(v_last, 'FMMonth YYYY'),
                                     k.target, k.better,
                                     case when v.prev is null then '' else format('; the month before it was %s', v.prev) end) end) x
      from analytics.bi_saved_kpis k
      cross join lateral (select analytics.bi8382_value(p_tenant, k.measure, v_last) cur,
                                 analytics.bi8382_value(p_tenant, k.measure, v_prev) prev) v
     where k.tenant_id = p_tenant
  ) s;
  return jsonb_build_object('month', v_last, 'kpis', v_rows);
end $$;

create or replace function analytics.bi8382_save(p_tenant uuid, p_id uuid, p_name text, p_measure text, p_target numeric, p_better text)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform analytics.ceo_role(p_tenant);
  if coalesce(btrim(p_name), '') = '' or char_length(btrim(p_name)) > 80 then raise exception 'Give the KPI a name of up to 80 letters'; end if;
  if p_measure not in ('sales', 'purchases', 'expenses', 'left_over', 'margin_pct') then raise exception 'Pick what to measure'; end if;
  if p_target is null then raise exception 'Set a target'; end if;
  if coalesce(p_better, '') not in ('higher', 'lower') then raise exception 'Say whether higher or lower is better'; end if;
  if p_id is null then
    if (select count(*) from analytics.bi_saved_kpis where tenant_id = p_tenant) >= 50 then raise exception 'You can save up to 50 KPIs'; end if;
    insert into analytics.bi_saved_kpis (tenant_id, name, measure, target, better)
    values (p_tenant, btrim(p_name), p_measure, p_target, p_better) returning id into v_id;
  else
    update analytics.bi_saved_kpis set name = btrim(p_name), measure = p_measure, target = p_target, better = p_better
     where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'That KPI was not found'; end if;
  end if;
  return jsonb_build_object('id', v_id);
end $$;

create or replace function analytics.bi8382_delete(p_tenant uuid, p_id uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  delete from analytics.bi_saved_kpis where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'That KPI was not found'; end if;
  return jsonb_build_object('deleted', true);
end $$;

revoke all on function analytics.bi8382_value(uuid, text, date) from public, anon, authenticated;
revoke all on function analytics.bi8382_list(uuid), analytics.bi8382_save(uuid, uuid, text, text, numeric, text),
  analytics.bi8382_delete(uuid, uuid) from public, anon;
grant execute on function analytics.bi8382_list(uuid), analytics.bi8382_save(uuid, uuid, text, text, numeric, text),
  analytics.bi8382_delete(uuid, uuid) to authenticated;
