-- 8330 Quality records: non-conformance reports, corrective and preventive actions (CAPA), quality audits,
-- cost of quality and a supplier quality score.
--
-- Builds next to the existing manufacturing quality screen (checks, QC points, alerts), which it does not change.
--   mfg.qm_ncrs          a problem found: what, where, how bad, what was done with the goods, what it cost
--   mfg.qm_capas         a fix: corrective (stop it happening again) or preventive (stop it happening at all)
--   mfg.qm_audits        a planned or finished quality audit with its score and number of findings
--   mfg.qm_costs         money spent to prevent or check for problems (failure costs come from the NCRs)
-- Supplier quality is worked out from NCRs whose source is a supplier, by fixed rules with a Why? line:
--   score = 100 - 3 per minor - 10 per major - 25 per critical NCR in the last 365 days
--           - 5 per open fix for that supplier that is past its due date, floored at 0.
--   grade  A 85+, B 70-84, C 50-69, D below 50.
-- Access: any member of the company (public.tenant_members) can read and record; only owner/admin/manager can delete.
-- Tables are reached only through the functions below (RLS on, no direct grants). Rules only, no AI.

create table if not exists mfg.qm_ncrs (
  id            uuid primary key default gen_random_uuid(),
  tenant_id     uuid not null references public.tenants(id) on delete cascade,
  ref           text not null,
  title         text not null check (length(title) between 1 and 200),
  source        text not null default 'production' check (source in ('production', 'supplier', 'customer', 'audit', 'internal')),
  supplier_name text check (supplier_name is null or length(supplier_name) <= 200),
  item          text check (item is null or length(item) <= 200),
  qty_affected  numeric not null default 0 check (qty_affected >= 0),
  severity      text not null default 'minor' check (severity in ('minor', 'major', 'critical')),
  disposition   text not null default 'pending' check (disposition in ('pending', 'use_as_is', 'rework', 'scrap', 'return_to_supplier')),
  status        text not null default 'open' check (status in ('open', 'investigating', 'closed')),
  found_on      date not null default current_date,
  closed_on     date,
  description   text check (description is null or length(description) <= 4000),
  cost_scrap    numeric not null default 0 check (cost_scrap >= 0),
  cost_rework   numeric not null default 0 check (cost_rework >= 0),
  cost_other    numeric not null default 0 check (cost_other >= 0),
  created_by    uuid references auth.users(id) on delete set null,
  created_at    timestamptz not null default now(),
  unique (tenant_id, ref)
);
create index if not exists ix_qm_ncrs_tenant on mfg.qm_ncrs (tenant_id, found_on desc);

create table if not exists mfg.qm_capas (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references public.tenants(id) on delete cascade,
  ncr_id      uuid references mfg.qm_ncrs(id) on delete set null,
  kind        text not null default 'corrective' check (kind in ('corrective', 'preventive')),
  title       text not null check (length(title) between 1 and 200),
  root_cause  text check (root_cause is null or length(root_cause) <= 4000),
  action      text check (action is null or length(action) <= 4000),
  owner_name  text check (owner_name is null or length(owner_name) <= 200),
  due_on      date,
  status      text not null default 'open' check (status in ('open', 'done', 'verified')),
  effective   boolean,
  done_on     date,
  created_at  timestamptz not null default now()
);
create index if not exists ix_qm_capas_tenant on mfg.qm_capas (tenant_id, status);
create index if not exists ix_qm_capas_ncr on mfg.qm_capas (ncr_id);

create table if not exists mfg.qm_audits (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references public.tenants(id) on delete cascade,
  title       text not null check (length(title) between 1 and 200),
  kind        text not null default 'internal' check (kind in ('internal', 'supplier', 'customer', 'certification')),
  area        text check (area is null or length(area) <= 200),
  auditor     text check (auditor is null or length(auditor) <= 200),
  planned_on  date not null,
  done_on     date,
  score       numeric check (score is null or score between 0 and 100),
  findings    int not null default 0 check (findings >= 0),
  notes       text check (notes is null or length(notes) <= 4000),
  created_at  timestamptz not null default now()
);
create index if not exists ix_qm_audits_tenant on mfg.qm_audits (tenant_id, planned_on);

create table if not exists mfg.qm_costs (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references public.tenants(id) on delete cascade,
  category    text not null check (category in ('prevention', 'appraisal')),
  amount      numeric not null check (amount > 0),
  spent_on    date not null default current_date,
  note        text check (note is null or length(note) <= 300),
  created_at  timestamptz not null default now()
);
create index if not exists ix_qm_costs_tenant on mfg.qm_costs (tenant_id, spent_on);

alter table mfg.qm_ncrs enable row level security;
alter table mfg.qm_capas enable row level security;
alter table mfg.qm_audits enable row level security;
alter table mfg.qm_costs enable row level security;
revoke all on mfg.qm_ncrs, mfg.qm_capas, mfg.qm_audits, mfg.qm_costs from public, anon, authenticated;

-- The caller's role in the company, or an error when they are not a member.
create or replace function mfg.qm_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  select m.role into v_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = auth.uid() limit 1;
  if v_role is null then raise exception 'Not allowed' using errcode = '42501'; end if;
  return v_role;
end $$;

-- Text from a jsonb field, trimmed, null when blank.
create or replace function mfg.qm_txt(p jsonb, k text, n int)
returns text language sql immutable set search_path to '' as $$
  select nullif(left(btrim(coalesce(p->>k, '')), n), '')
$$;

create or replace function mfg.qm_save_ncr(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid; v_ref text; v_status text := coalesce(mfg.qm_txt(p_data, 'status', 20), 'open');
begin
  perform mfg.qm_role(p_tenant);
  if mfg.qm_txt(p_data, 'title', 200) is null then raise exception 'Give the problem a short title'; end if;
  if p_id is null then
    select 'NCR-' || lpad((count(*) + 1)::text, 4, '0') into v_ref from mfg.qm_ncrs where tenant_id = p_tenant;
    while exists (select 1 from mfg.qm_ncrs where tenant_id = p_tenant and ref = v_ref) loop
      v_ref := 'NCR-' || lpad((split_part(v_ref, '-', 2)::int + 1)::text, 4, '0');
    end loop;
    insert into mfg.qm_ncrs (tenant_id, ref, title, created_by) values (p_tenant, v_ref, mfg.qm_txt(p_data, 'title', 200), auth.uid())
    returning id into v_id;
  else
    select id into v_id from mfg.qm_ncrs where id = p_id and tenant_id = p_tenant;
    if v_id is null then raise exception 'Report not found'; end if;
  end if;
  update mfg.qm_ncrs set
    title = mfg.qm_txt(p_data, 'title', 200),
    source = coalesce(mfg.qm_txt(p_data, 'source', 20), 'production'),
    supplier_name = mfg.qm_txt(p_data, 'supplier_name', 200),
    item = mfg.qm_txt(p_data, 'item', 200),
    qty_affected = greatest(coalesce(nullif(p_data->>'qty_affected', '')::numeric, 0), 0),
    severity = coalesce(mfg.qm_txt(p_data, 'severity', 20), 'minor'),
    disposition = coalesce(mfg.qm_txt(p_data, 'disposition', 30), 'pending'),
    status = v_status,
    found_on = coalesce(nullif(p_data->>'found_on', '')::date, current_date),
    closed_on = case when v_status = 'closed' then coalesce(closed_on, current_date) else null end,
    description = mfg.qm_txt(p_data, 'description', 4000),
    cost_scrap = greatest(coalesce(nullif(p_data->>'cost_scrap', '')::numeric, 0), 0),
    cost_rework = greatest(coalesce(nullif(p_data->>'cost_rework', '')::numeric, 0), 0),
    cost_other = greatest(coalesce(nullif(p_data->>'cost_other', '')::numeric, 0), 0)
  where id = v_id and tenant_id = p_tenant;
  return v_id;
end $$;

create or replace function mfg.qm_save_capa(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid; v_ncr uuid := nullif(p_data->>'ncr_id', '')::uuid; v_status text := coalesce(mfg.qm_txt(p_data, 'status', 20), 'open');
begin
  perform mfg.qm_role(p_tenant);
  if mfg.qm_txt(p_data, 'title', 200) is null then raise exception 'Give the fix a short title'; end if;
  if v_ncr is not null and not exists (select 1 from mfg.qm_ncrs where id = v_ncr and tenant_id = p_tenant) then
    raise exception 'Report not found';
  end if;
  if v_status = 'verified' and (p_data->>'effective') is null then raise exception 'Say whether the fix worked before marking it checked'; end if;
  if p_id is null then
    insert into mfg.qm_capas (tenant_id, title) values (p_tenant, mfg.qm_txt(p_data, 'title', 200)) returning id into v_id;
  else
    select id into v_id from mfg.qm_capas where id = p_id and tenant_id = p_tenant;
    if v_id is null then raise exception 'Fix not found'; end if;
  end if;
  update mfg.qm_capas set
    ncr_id = v_ncr,
    kind = coalesce(mfg.qm_txt(p_data, 'kind', 20), 'corrective'),
    title = mfg.qm_txt(p_data, 'title', 200),
    root_cause = mfg.qm_txt(p_data, 'root_cause', 4000),
    action = mfg.qm_txt(p_data, 'action', 4000),
    owner_name = mfg.qm_txt(p_data, 'owner_name', 200),
    due_on = nullif(p_data->>'due_on', '')::date,
    status = v_status,
    effective = case when v_status = 'verified' then (p_data->>'effective')::boolean else null end,
    done_on = case when v_status = 'open' then null else coalesce(done_on, current_date) end
  where id = v_id and tenant_id = p_tenant;
  return v_id;
end $$;

create or replace function mfg.qm_save_audit(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform mfg.qm_role(p_tenant);
  if mfg.qm_txt(p_data, 'title', 200) is null then raise exception 'Give the audit a title'; end if;
  if nullif(p_data->>'planned_on', '') is null then raise exception 'Pick the planned date'; end if;
  if p_id is null then
    insert into mfg.qm_audits (tenant_id, title, planned_on)
    values (p_tenant, mfg.qm_txt(p_data, 'title', 200), (p_data->>'planned_on')::date) returning id into v_id;
  else
    select id into v_id from mfg.qm_audits where id = p_id and tenant_id = p_tenant;
    if v_id is null then raise exception 'Audit not found'; end if;
  end if;
  update mfg.qm_audits set
    title = mfg.qm_txt(p_data, 'title', 200),
    kind = coalesce(mfg.qm_txt(p_data, 'kind', 20), 'internal'),
    area = mfg.qm_txt(p_data, 'area', 200),
    auditor = mfg.qm_txt(p_data, 'auditor', 200),
    planned_on = (p_data->>'planned_on')::date,
    done_on = nullif(p_data->>'done_on', '')::date,
    score = nullif(p_data->>'score', '')::numeric,
    findings = greatest(coalesce(nullif(p_data->>'findings', '')::int, 0), 0),
    notes = mfg.qm_txt(p_data, 'notes', 4000)
  where id = v_id and tenant_id = p_tenant;
  return v_id;
end $$;

create or replace function mfg.qm_add_cost(p_tenant uuid, p_category text, p_amount numeric, p_spent_on date, p_note text default null)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform mfg.qm_role(p_tenant);
  if coalesce(p_amount, 0) <= 0 then raise exception 'Enter an amount above zero'; end if;
  insert into mfg.qm_costs (tenant_id, category, amount, spent_on, note)
  values (p_tenant, p_category, p_amount, coalesce(p_spent_on, current_date), nullif(left(btrim(coalesce(p_note, '')), 300), ''))
  returning id into v_id;
  return v_id;
end $$;

-- Delete one record. p_kind: ncr, capa, audit, cost.
create or replace function mfg.qm_delete(p_tenant uuid, p_kind text, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  if mfg.qm_role(p_tenant) not in ('owner', 'admin', 'manager') then
    raise exception 'Only owners, admins and managers can delete quality records' using errcode = '42501';
  end if;
  case p_kind
    when 'ncr' then delete from mfg.qm_ncrs where id = p_id and tenant_id = p_tenant;
    when 'capa' then delete from mfg.qm_capas where id = p_id and tenant_id = p_tenant;
    when 'audit' then delete from mfg.qm_audits where id = p_id and tenant_id = p_tenant;
    when 'cost' then delete from mfg.qm_costs where id = p_id and tenant_id = p_tenant;
    else raise exception 'Unknown record type';
  end case;
end $$;

-- Supplier quality score, one row per supplier named on an NCR in the last 365 days.
create or replace function mfg.qm_supplier_scores(p_tenant uuid, p_today date default current_date)
returns table (supplier text, ncrs int, minor int, major int, critical int, overdue_fixes int, failure_cost numeric,
               score int, grade text, why text)
language sql stable security definer set search_path to '' as $$
  with n as (
    select btrim(x.supplier_name) s, x.severity, x.cost_scrap + x.cost_rework + x.cost_other cost
      from mfg.qm_ncrs x
     where x.tenant_id = p_tenant and x.source = 'supplier' and coalesce(btrim(x.supplier_name), '') <> ''
       and x.found_on > p_today - 365 and x.found_on <= p_today),
  agg as (
    select n.s, count(*)::int t,
           count(*) filter (where n.severity = 'minor')::int mi,
           count(*) filter (where n.severity = 'major')::int ma,
           count(*) filter (where n.severity = 'critical')::int cr,
           sum(n.cost) cost
      from n group by n.s),
  od as (
    select btrim(x.supplier_name) s, count(*)::int c
      from mfg.qm_capas c join mfg.qm_ncrs x on x.id = c.ncr_id
     where c.tenant_id = p_tenant and x.source = 'supplier' and c.status = 'open' and c.due_on < p_today
     group by btrim(x.supplier_name)),
  sc as (
    select a.*, coalesce(od.c, 0) o, greatest(0, 100 - 3 * a.mi - 10 * a.ma - 25 * a.cr - 5 * coalesce(od.c, 0))::int v
      from agg a left join od on od.s = a.s)
  select sc.s, sc.t, sc.mi, sc.ma, sc.cr, sc.o, sc.cost, sc.v,
         case when sc.v >= 85 then 'A' when sc.v >= 70 then 'B' when sc.v >= 50 then 'C' else 'D' end,
         format('Starts at 100. %s minor x 3, %s major x 10, %s critical x 25 problems in the last year, %s late fixes x 5.',
                sc.mi, sc.ma, sc.cr, sc.o)
    from sc order by sc.v, sc.t desc
$$;

-- Everything the quality screens need in one call.
create or replace function mfg.qm_overview(p_tenant uuid, p_days int default 365)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_from date := current_date - greatest(least(coalesce(p_days, 365), 3650), 1);
begin
  perform mfg.qm_role(p_tenant);
  return jsonb_build_object(
    'ncrs', coalesce((select jsonb_agg(to_jsonb(x) - 'tenant_id' - 'created_by' order by x.found_on desc, x.ref desc)
                        from mfg.qm_ncrs x where x.tenant_id = p_tenant and (x.found_on >= v_from or x.status <> 'closed')), '[]'::jsonb),
    'capas', coalesce((select jsonb_agg((to_jsonb(c) - 'tenant_id') || jsonb_build_object('ncr_ref', x.ref,
                          'overdue', c.status = 'open' and c.due_on < current_date) order by c.status, c.due_on nulls last)
                        from mfg.qm_capas c left join mfg.qm_ncrs x on x.id = c.ncr_id
                       where c.tenant_id = p_tenant and (c.status = 'open' or c.created_at >= v_from)), '[]'::jsonb),
    'audits', coalesce((select jsonb_agg((to_jsonb(a) - 'tenant_id') || jsonb_build_object(
                          'overdue', a.done_on is null and a.planned_on < current_date) order by a.planned_on desc)
                        from mfg.qm_audits a where a.tenant_id = p_tenant and (a.planned_on >= v_from or a.done_on is null)), '[]'::jsonb),
    'costs', coalesce((select jsonb_agg(to_jsonb(k) - 'tenant_id' order by k.spent_on desc)
                        from mfg.qm_costs k where k.tenant_id = p_tenant and k.spent_on >= v_from), '[]'::jsonb),
    'cost_totals', jsonb_build_object(
      'prevention', (select coalesce(sum(amount), 0) from mfg.qm_costs where tenant_id = p_tenant and category = 'prevention' and spent_on >= v_from),
      'appraisal', (select coalesce(sum(amount), 0) from mfg.qm_costs where tenant_id = p_tenant and category = 'appraisal' and spent_on >= v_from),
      'internal_failure', (select coalesce(sum(cost_scrap + cost_rework + cost_other), 0) from mfg.qm_ncrs
                            where tenant_id = p_tenant and source in ('production', 'internal', 'audit', 'supplier') and found_on >= v_from),
      'external_failure', (select coalesce(sum(cost_scrap + cost_rework + cost_other), 0) from mfg.qm_ncrs
                            where tenant_id = p_tenant and source = 'customer' and found_on >= v_from)),
    'suppliers', coalesce((select jsonb_agg(to_jsonb(s)) from mfg.qm_supplier_scores(p_tenant) s), '[]'::jsonb));
end $$;

revoke all on function mfg.qm_role(uuid), mfg.qm_txt(jsonb, text, int), mfg.qm_supplier_scores(uuid, date) from public, anon, authenticated;
revoke all on function mfg.qm_save_ncr(uuid, uuid, jsonb), mfg.qm_save_capa(uuid, uuid, jsonb), mfg.qm_save_audit(uuid, uuid, jsonb),
  mfg.qm_add_cost(uuid, text, numeric, date, text), mfg.qm_delete(uuid, text, uuid), mfg.qm_overview(uuid, int) from public, anon;
grant execute on function mfg.qm_save_ncr(uuid, uuid, jsonb), mfg.qm_save_capa(uuid, uuid, jsonb), mfg.qm_save_audit(uuid, uuid, jsonb),
  mfg.qm_add_cost(uuid, text, numeric, date, text), mfg.qm_delete(uuid, text, uuid), mfg.qm_overview(uuid, int) to authenticated;
