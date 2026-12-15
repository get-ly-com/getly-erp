-- 5420 Promise Keeper: one list of every dated promise made to customers, across modules.
-- Open promises: sent quotes (valid until), field jobs (window, fix-by or scheduled end), repairs (promised date),
-- project milestones (due date) and projects (end date). Each is late, due today, or due soon.
-- Track record: of the promises that came due in the last 90 days, how many were kept on time.
-- Read-only. Owner, admin and accountant through analytics.ceo_role.

create or replace function analytics.promises(p_tenant uuid, p_days int default 14)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  v_role text := analytics.ceo_role(p_tenant);
  v_today date := current_date;
  v_items jsonb;
  v_record jsonb;
begin
  if p_days is null or p_days not between 1 and 90 then
    raise exception 'Look ahead between 1 and 90 days' using errcode = '22023';
  end if;

  with open_promises as (
    select 'quote' kind, q.id, q.quote_number ref, 'Quote ends' what,
           coalesce(co.name, ct.name) customer, q.valid_until due, q.total amount,
           '/dashboard/crm/quote/' || q.id link
    from crm.quotes q
    left join crm.companies co on co.id = q.company_id
    left join crm.contacts ct on ct.id = q.contact_id
    where q.tenant_id = p_tenant and q.status = 'sent' and q.valid_until is not null
    union all
    select 'job', j.id, 'Job ' || j.number, coalesce(nullif(btrim(j.title), ''), 'Field job'),
           coalesce(c.name, j.customer_name), coalesce(j.window_end, j.resolve_due, j.scheduled_end)::date, null,
           '/dashboard/field/jobs/' || j.id
    from field.jobs j
    left join accounting.customers c on c.id = j.customer_id
    where j.tenant_id = p_tenant and j.status in ('new', 'scheduled', 'travelling', 'on_site')
      and coalesce(j.window_end, j.resolve_due, j.scheduled_end) is not null
    union all
    select 'repair', r.id, 'Repair ' || r.number, coalesce(nullif(btrim(r.product_name), ''), 'Repair'),
           c.name, r.promised_date, null, '/dashboard/manufacturing/repairs'
    from mfg.repairs r
    left join accounting.customers c on c.id = r.customer_id
    where r.tenant_id = p_tenant and r.status in ('quote', 'approved', 'in_repair') and r.repaired_at is null
      and r.promised_date is not null
    union all
    select 'milestone', m.id, coalesce(p.number, p.name), m.name,
           coalesce(c.name, co.name), m.due_date, m.amount, '/dashboard/projects/' || p.id
    from projects.milestones m
    join projects.projects p on p.id = m.project_id and p.tenant_id = m.tenant_id
    left join accounting.customers c on c.id = p.customer_id
    left join crm.companies co on co.id = p.company_id
    where m.tenant_id = p_tenant and m.reached_at is null and m.due_date is not null
      and p.status in ('planned', 'active', 'on_hold')
    union all
    select 'project', p.id, coalesce(p.number, p.name), 'Project finish: ' || p.name,
           coalesce(c.name, co.name), p.end_date, null, '/dashboard/projects/' || p.id
    from projects.projects p
    left join accounting.customers c on c.id = p.customer_id
    left join crm.companies co on co.id = p.company_id
    where p.tenant_id = p_tenant and p.status in ('planned', 'active', 'on_hold') and p.end_date is not null
  ), shown as (
    select *, due - v_today days_left,
           case when due < v_today then 'late' when due = v_today then 'today' else 'soon' end state
    from open_promises
    where due <= v_today + p_days
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'kind', kind, 'id', id, 'ref', ref, 'what', what, 'customer', customer, 'due', due,
           'days_left', days_left, 'state', state, 'amount', amount, 'link', link)
         order by due, kind), '[]'::jsonb)
    into v_items
  from (select * from shown order by due limit 300) s;

  -- Track record: promises that came due in the last 90 days, kept if done on or before the date.
  with done as (
    select 'job' kind, coalesce(j.window_end, j.resolve_due, j.scheduled_end)::date due, j.completed_at::date done_on
    from field.jobs j
    where j.tenant_id = p_tenant and j.status <> 'cancelled' and coalesce(j.window_end, j.resolve_due, j.scheduled_end) is not null
    union all
    select 'repair', r.promised_date, r.repaired_at::date
    from mfg.repairs r where r.tenant_id = p_tenant and r.promised_date is not null
    union all
    select 'milestone', m.due_date, m.reached_at::date
    from projects.milestones m where m.tenant_id = p_tenant and m.due_date is not null
    union all
    select 'project', p.end_date, p.done_at::date
    from projects.projects p where p.tenant_id = p_tenant and p.end_date is not null and p.status <> 'cancelled'
  ), judged as (
    select kind, (done_on is not null and done_on <= due) kept
    from done where due >= v_today - 90 and due < v_today
  )
  select jsonb_build_object(
           'due', count(*), 'kept', count(*) filter (where kept),
           'kept_pct', case when count(*) > 0 then round(100.0 * count(*) filter (where kept) / count(*)) end,
           'by_kind', coalesce((select jsonb_object_agg(kind, jsonb_build_object('due', n, 'kept', k))
                                from (select kind, count(*) n, count(*) filter (where kept) k from judged group by kind) g), '{}'::jsonb))
    into v_record
  from judged;

  return jsonb_build_object(
    'role', v_role,
    'today', v_today,
    'days', p_days,
    'late', (select count(*) from jsonb_array_elements(v_items) e where e->>'state' = 'late'),
    'due_today', (select count(*) from jsonb_array_elements(v_items) e where e->>'state' = 'today'),
    'soon', (select count(*) from jsonb_array_elements(v_items) e where e->>'state' = 'soon'),
    'items', v_items,
    'record', v_record
  );
end $$;

revoke all on function analytics.promises(uuid, int) from public, anon;
grant execute on function analytics.promises(uuid, int) to authenticated;
