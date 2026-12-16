-- 8370 Key risk indicators and risk appetite by category.
--
-- Already built and reused, not rebuilt: the risk register (811: grc.risks with likelihood x impact scoring, bands,
-- heat map, per-risk appetite flag, mitigation actions and reviews) and the incident log (812: grc.incidents.risk_id).
--
-- New here:
--   grc.risk_appetite      one row per risk category: the highest residual score (1-25) the company will carry,
--                          and a plain statement ("We accept no risk of breaking safety law").
--   grc.risk_kris          key risk indicators: a number watched over time, tied to a risk, with an amber and a red
--                          limit and which way is worse (up or down).
--   grc.risk_kri_readings  dated readings of each indicator.
--
-- Rules (no AI), each with a Why? line:
--   indicator status  red when the latest reading is at or past the red limit, amber at or past amber, else green;
--                     "stale" when no reading for 2x its check interval.
--   appetite breach   an open risk whose residual score is above its category limit.
--   incident pressure a risk with 2+ linked incidents in the last 12 months is flagged: the score may be too low.
-- Gates: accounting.require_member (+ grc.must_read for the role) to read, accounting.require_manager to change. Grants to authenticated only.

create table if not exists grc.risk_appetite (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  category text not null,
  max_score smallint not null check (max_score between 1 and 25),
  statement text not null default '' check (length(statement) <= 1000),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  unique (tenant_id, category)
);

create table if not exists grc.risk_kris (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  risk_id uuid references grc.risks(id) on delete set null,
  name text not null check (length(btrim(name)) between 1 and 200),
  unit text not null default '' check (length(unit) <= 30),
  worse_when text not null default 'up' check (worse_when in ('up', 'down')),
  amber numeric not null,
  red numeric not null,
  check_days int not null default 30 check (check_days between 1 and 366),
  owner_id uuid references auth.users(id) on delete set null,
  active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint risk_kris_limits check ((worse_when = 'up' and red >= amber) or (worse_when = 'down' and red <= amber))
);
create index if not exists risk_kris_tenant on grc.risk_kris (tenant_id, active);
create index if not exists risk_kris_risk on grc.risk_kris (risk_id);
create index if not exists risk_kris_owner on grc.risk_kris (owner_id);
create index if not exists risk_kris_created_by on grc.risk_kris (created_by);

create table if not exists grc.risk_kri_readings (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kri_id uuid not null references grc.risk_kris(id) on delete cascade,
  read_on date not null default current_date,
  value numeric not null,
  note text not null default '' check (length(note) <= 500),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists risk_kri_readings_kri on grc.risk_kri_readings (kri_id, read_on desc);
create index if not exists risk_kri_readings_tenant on grc.risk_kri_readings (tenant_id);
create index if not exists risk_kri_readings_created_by on grc.risk_kri_readings (created_by);
create index if not exists risk_appetite_updated_by on grc.risk_appetite (updated_by);

do $$
declare t text;
begin
  foreach t in array array['risk_appetite', 'risk_kris', 'risk_kri_readings'] loop
    execute format('alter table grc.%I enable row level security', t);
    execute format('revoke all on grc.%I from public, anon', t);
    execute format('drop policy if exists tenant_read on grc.%I', t);
    execute format('create policy tenant_read on grc.%I for select to authenticated using (exists (select 1 from public.tenant_members m where m.tenant_id = %I.tenant_id and m.user_id = auth.uid()))', t, t);
    execute format('grant select on grc.%I to authenticated', t);
  end loop;
end $$;

-- Green, amber or red for one reading
create or replace function grc.kri_level(p_value numeric, p_worse text, p_amber numeric, p_red numeric)
returns text language sql immutable set search_path = '' as $$
  select case
    when p_value is null then 'none'
    when p_worse = 'up' and p_value >= p_red then 'red'
    when p_worse = 'up' and p_value >= p_amber then 'amber'
    when p_worse = 'down' and p_value <= p_red then 'red'
    when p_worse = 'down' and p_value <= p_amber then 'amber'
    else 'green' end;
$$;

create or replace function grc.risk_watch(p_tenant uuid)
returns json language plpgsql stable security definer set search_path = '' as $$
declare v_role text;
begin
  perform accounting.require_member(p_tenant);
  v_role := grc.must_read(p_tenant);
  return json_build_object(
    'can_manage', v_role in ('owner', 'admin'),
    'appetite', coalesce((select json_agg(json_build_object('category', a.category, 'max_score', a.max_score, 'statement', a.statement,
        'updated_at', a.updated_at) order by a.category) from grc.risk_appetite a where a.tenant_id = p_tenant), '[]'::json),
    'breaches', coalesce((
      select json_agg(json_build_object('id', r.id, 'ref', r.ref, 'title', r.title, 'category', r.category,
          'residual_score', r.residual_score, 'max_score', a.max_score, 'owner', grc.person_name(r.owner_id),
          'why', format('Score after controls is %s (likelihood %s x impact %s). The %s limit is %s, so it is %s over.',
            r.residual_score, r.residual_likelihood, r.residual_impact, replace(r.category, '_', ' '), a.max_score, r.residual_score - a.max_score))
        order by r.residual_score - a.max_score desc, r.residual_score desc)
        from grc.risks r join grc.risk_appetite a on a.tenant_id = r.tenant_id and a.category = r.category
       where r.tenant_id = p_tenant and r.status = 'open' and r.residual_score > a.max_score), '[]'::json),
    'incident_pressure', coalesce((
      select json_agg(json_build_object('id', x.id, 'ref', x.ref, 'title', x.title, 'residual_score', x.residual_score,
          'incidents', x.n, 'last_at', x.last_at,
          'why', format('%s incidents linked to this risk in the last 12 months, the latest on %s. Its likelihood after controls is %s of 5; check it still fits what is happening.',
            x.n, to_char(x.last_at, 'DD Mon YYYY'), x.residual_likelihood))
        order by x.n desc, x.residual_score desc)
        from (select r.id, r.ref, r.title, r.residual_score, r.residual_likelihood, count(i.id) n, max(i.detected_at) last_at
                from grc.risks r join grc.incidents i on i.risk_id = r.id and i.tenant_id = r.tenant_id
               where r.tenant_id = p_tenant and r.status = 'open' and i.detected_at > now() - interval '12 months'
               group by r.id having count(i.id) >= 2) x), '[]'::json),
    'kris', coalesce((
      select json_agg(json_build_object('id', k.id, 'name', k.name, 'unit', k.unit, 'worse_when', k.worse_when,
          'amber', k.amber, 'red', k.red, 'check_days', k.check_days, 'owner_id', k.owner_id, 'owner', grc.person_name(k.owner_id),
          'risk_id', k.risk_id, 'risk', (select 'R-' || r.ref || ' ' || r.title from grc.risks r where r.id = k.risk_id),
          'latest', lr.value, 'latest_on', lr.read_on, 'previous', pr.value,
          'level', grc.kri_level(lr.value, k.worse_when, k.amber, k.red),
          'stale', lr.read_on is null or lr.read_on < current_date - k.check_days * 2,
          'why', case when lr.value is null then 'No reading yet. Add the first one to start tracking.'
            else format('Latest %s%s on %s. Amber at %s, red at %s; %s is worse.%s',
              lr.value, coalesce(nullif(' ' || k.unit, ' '), ''), to_char(lr.read_on, 'DD Mon YYYY'), k.amber, k.red,
              case k.worse_when when 'up' then 'higher' else 'lower' end,
              case when pr.value is null then '' when pr.value = lr.value then ' No change from last time.'
                   when (lr.value > pr.value) = (k.worse_when = 'up') then format(' Getting worse (was %s).', pr.value)
                   else format(' Getting better (was %s).', pr.value) end) end,
          'readings', coalesce((select json_agg(json_build_object('id', h.id, 'read_on', h.read_on, 'value', h.value, 'note', h.note) order by h.read_on desc, h.created_at desc)
              from (select * from grc.risk_kri_readings h0 where h0.kri_id = k.id order by h0.read_on desc, h0.created_at desc limit 12) h), '[]'::json))
        order by case grc.kri_level(lr.value, k.worse_when, k.amber, k.red) when 'red' then 0 when 'amber' then 1 when 'none' then 2 else 3 end, k.name)
        from grc.risk_kris k
        left join lateral (select h.value, h.read_on from grc.risk_kri_readings h where h.kri_id = k.id order by h.read_on desc, h.created_at desc limit 1) lr on true
        left join lateral (select h.value from grc.risk_kri_readings h where h.kri_id = k.id order by h.read_on desc, h.created_at desc offset 1 limit 1) pr on true
       where k.tenant_id = p_tenant and k.active), '[]'::json),
    'risks', coalesce((select json_agg(json_build_object('id', r.id, 'ref', r.ref, 'title', r.title, 'category', r.category) order by r.ref)
        from grc.risks r where r.tenant_id = p_tenant and r.status = 'open'), '[]'::json),
    'people', coalesce((select json_agg(json_build_object('id', m.user_id, 'name', grc.person_name(m.user_id), 'email', '', 'role', m.role, 'is_me', m.user_id = auth.uid()))
        from public.tenant_members m where m.tenant_id = p_tenant), '[]'::json));
end $$;

create or replace function grc.save_risk_appetite(p_tenant uuid, p_category text, p_max_score int, p_statement text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform accounting.require_manager(p_tenant);
  if p_category not in ('financial', 'operational', 'compliance', 'cyber', 'strategic', 'people', 'health_safety',
                        'reputational', 'environmental', 'third_party', 'other') then
    raise exception 'Choose a risk category';
  end if;
  if p_max_score is null then
    delete from grc.risk_appetite where tenant_id = p_tenant and category = p_category;
    return;
  end if;
  if p_max_score not between 1 and 25 then raise exception 'The limit must be a score from 1 to 25'; end if;
  insert into grc.risk_appetite (tenant_id, category, max_score, statement, updated_by)
  values (p_tenant, p_category, p_max_score, left(btrim(coalesce(p_statement, '')), 1000), auth.uid())
  on conflict (tenant_id, category) do update
    set max_score = excluded.max_score, statement = excluded.statement, updated_by = excluded.updated_by, updated_at = now();
end $$;

create or replace function grc.save_kri(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_risk uuid := nullif(p_data->>'risk_id', '')::uuid;
  v_owner uuid := nullif(p_data->>'owner_id', '')::uuid;
  v_worse text := coalesce(nullif(p_data->>'worse_when', ''), 'up');
  v_amber numeric; v_red numeric;
begin
  perform accounting.require_manager(p_tenant);
  if length(btrim(coalesce(p_data->>'name', ''))) = 0 then raise exception 'Give the indicator a name'; end if;
  begin
    v_amber := (p_data->>'amber')::numeric; v_red := (p_data->>'red')::numeric;
  exception when others then raise exception 'Amber and red limits must be numbers';
  end;
  if v_amber is null or v_red is null then raise exception 'Set both an amber and a red limit'; end if;
  if v_worse = 'up' and v_red < v_amber then raise exception 'When higher is worse, red must be at or above amber'; end if;
  if v_worse = 'down' and v_red > v_amber then raise exception 'When lower is worse, red must be at or below amber'; end if;
  if v_risk is not null and not exists (select 1 from grc.risks where id = v_risk and tenant_id = p_tenant) then raise exception 'Risk not found'; end if;
  if v_owner is not null and not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = v_owner) then raise exception 'Owner not found'; end if;
  if p_id is null then
    insert into grc.risk_kris (tenant_id, risk_id, name, unit, worse_when, amber, red, check_days, owner_id, created_by)
    values (p_tenant, v_risk, btrim(p_data->>'name'), left(coalesce(p_data->>'unit', ''), 30), v_worse, v_amber, v_red,
            coalesce(nullif(p_data->>'check_days', '')::int, 30), v_owner, auth.uid())
    returning id into v_id;
  else
    update grc.risk_kris set risk_id = v_risk, name = btrim(p_data->>'name'), unit = left(coalesce(p_data->>'unit', ''), 30),
           worse_when = v_worse, amber = v_amber, red = v_red, check_days = coalesce(nullif(p_data->>'check_days', '')::int, 30),
           owner_id = v_owner, updated_at = now()
     where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Indicator not found'; end if;
  end if;
  return v_id;
end $$;

create or replace function grc.archive_kri(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform accounting.require_manager(p_tenant);
  update grc.risk_kris set active = false, updated_at = now() where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Indicator not found'; end if;
end $$;

-- Any member can record a reading (the indicator owner is often not an admin); deleting one needs a manager.
create or replace function grc.add_kri_reading(p_tenant uuid, p_kri uuid, p_value numeric, p_read_on date, p_note text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform accounting.require_member(p_tenant);
  if not exists (select 1 from grc.risk_kris where id = p_kri and tenant_id = p_tenant and active) then raise exception 'Indicator not found'; end if;
  if p_value is null then raise exception 'Enter the reading'; end if;
  if p_read_on > current_date then raise exception 'The reading date can''t be in the future'; end if;
  insert into grc.risk_kri_readings (tenant_id, kri_id, read_on, value, note, created_by)
  values (p_tenant, p_kri, coalesce(p_read_on, current_date), p_value, left(btrim(coalesce(p_note, '')), 500), auth.uid());
end $$;

create or replace function grc.delete_kri_reading(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform accounting.require_manager(p_tenant);
  delete from grc.risk_kri_readings where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Reading not found'; end if;
end $$;

revoke execute on function grc.kri_level(numeric, text, numeric, numeric), grc.risk_watch(uuid),
  grc.save_risk_appetite(uuid, text, int, text), grc.save_kri(uuid, uuid, jsonb), grc.archive_kri(uuid, uuid),
  grc.add_kri_reading(uuid, uuid, numeric, date, text), grc.delete_kri_reading(uuid, uuid) from public, anon;
grant execute on function grc.risk_watch(uuid), grc.save_risk_appetite(uuid, text, int, text), grc.save_kri(uuid, uuid, jsonb),
  grc.archive_kri(uuid, uuid), grc.add_kri_reading(uuid, uuid, numeric, date, text), grc.delete_kri_reading(uuid, uuid) to authenticated;
