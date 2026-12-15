-- 8350 Compliance obligations and calendar.
--
-- Frameworks (grc frameworks + items) say what a standard asks; key dates (grc.key_dates) hold company filings.
-- Missing was a plain register of "what the law or a regulator makes us do, how often, and who does it":
--   grc.obligations          one row per duty: the regulation or law it comes from, the clause, how often, next due,
--                            owner, an optional link to a control that proves it (grc.controls).
--   grc.obligation_log       each time it was done (who, when, note), so the history is kept.
--   grc.ob8350_list          register + a 12-month compliance calendar that merges obligations with key dates.
--   grc.ob8350_save / ob8350_done / ob8350_delete
-- Status is rule-based, with a Why? line: late (past due), due soon (within remind_days), on track, or paused.
-- Read: any member. Change: owner, admin, accountant. No AI.

create table if not exists grc.obligations (
  id           uuid primary key default gen_random_uuid(),
  tenant_id    uuid not null references public.tenants(id) on delete cascade,
  title        text not null check (length(btrim(title)) between 1 and 200),
  regulation   text not null default '' check (length(regulation) <= 200),
  clause       text not null default '' check (length(clause) <= 100),
  regulator    text not null default '' check (length(regulator) <= 200),
  country      text not null default '' check (length(country) <= 60),
  frequency    text not null default 'yearly' check (frequency in ('once', 'monthly', 'quarterly', 'half_yearly', 'yearly')),
  next_due     date,
  remind_days  int not null default 14 check (remind_days between 0 and 365),
  owner_id     uuid references auth.users(id) on delete set null,
  control_id   uuid references grc.controls(id) on delete set null,
  active       boolean not null default true,
  note         text not null default '' check (length(note) <= 2000),
  created_at   timestamptz not null default now(),
  created_by   uuid default auth.uid(),
  updated_at   timestamptz not null default now()
);
create index if not exists obligations_tenant_due_idx on grc.obligations (tenant_id, next_due);

create table if not exists grc.obligation_log (
  id            uuid primary key default gen_random_uuid(),
  tenant_id     uuid not null references public.tenants(id) on delete cascade,
  obligation_id uuid not null references grc.obligations(id) on delete cascade,
  due_on        date,
  done_on       date not null,
  done_by       uuid references auth.users(id) on delete set null,
  note          text not null default '' check (length(note) <= 2000),
  created_at    timestamptz not null default now()
);
create index if not exists obligation_log_ob_idx on grc.obligation_log (tenant_id, obligation_id, done_on desc);

alter table grc.obligations enable row level security;
alter table grc.obligation_log enable row level security;
revoke all on grc.obligations, grc.obligation_log from public, anon;
grant select on grc.obligations, grc.obligation_log to authenticated;

drop policy if exists obligations_member_read on grc.obligations;
create policy obligations_member_read on grc.obligations for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = obligations.tenant_id and m.user_id = (select auth.uid())));
drop policy if exists obligation_log_member_read on grc.obligation_log;
create policy obligation_log_member_read on grc.obligation_log for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = obligation_log.tenant_id and m.user_id = (select auth.uid())));

-- Shared role check for 8350-8352. p_write true = owner, admin or accountant.
create or replace function grc.cg8350_role(p_tenant uuid, p_write boolean)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = (select auth.uid())
                 and (not p_write or m.role in ('owner', 'admin', 'accountant'))) then
    raise exception '%', case when p_write then 'Only owners, admins and accountants can change this' else 'You are not a member of this company' end
      using errcode = '42501';
  end if;
end $$;

-- People in the company, for owner pickers (id = user id)
create or replace function grc.cg8350_people(p_tenant uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'name', coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email),
           'email', u.email, 'role', m.role, 'is_me', u.id = (select auth.uid())) order by coalesce(u.raw_user_meta_data->>'full_name', u.email)), '[]')
    from public.tenant_members m join auth.users u on u.id = m.user_id where m.tenant_id = p_tenant
$$;

create or replace function grc.ob8350_next(p_from date, p_frequency text)
returns date language sql immutable set search_path to '' as $$
  select case p_frequency when 'monthly' then (p_from + interval '1 month')::date
                          when 'quarterly' then (p_from + interval '3 months')::date
                          when 'half_yearly' then (p_from + interval '6 months')::date
                          when 'yearly' then (p_from + interval '1 year')::date
                          else null end
$$;

create or replace function grc.ob8350_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_obs jsonb; v_cal jsonb; v_today date := current_date;
begin
  perform grc.cg8350_role(p_tenant, false);
  select coalesce(jsonb_agg(x order by (x->>'next_due') nulls last, x->>'title'), '[]') into v_obs from (
    select jsonb_build_object(
      'id', o.id, 'title', o.title, 'regulation', o.regulation, 'clause', o.clause, 'regulator', o.regulator, 'country', o.country,
      'frequency', o.frequency, 'next_due', o.next_due, 'remind_days', o.remind_days, 'owner_id', o.owner_id,
      'owner', coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email), 'control_id', o.control_id,
      'control', c.title, 'active', o.active, 'note', o.note,
      'last_done', (select max(l.done_on) from grc.obligation_log l where l.obligation_id = o.id),
      'times_done', (select count(*) from grc.obligation_log l where l.obligation_id = o.id),
      'late_count', (select count(*) from grc.obligation_log l where l.obligation_id = o.id and l.due_on is not null and l.done_on > l.due_on),
      'status', case when not o.active then 'paused' when o.next_due is null then 'done'
                     when o.next_due < v_today then 'late' when o.next_due <= v_today + o.remind_days then 'soon' else 'ok' end,
      'why', case when not o.active then 'Paused, so it is left out of the calendar.'
                  when o.next_due is null then 'A one-off duty that has been done.'
                  when o.next_due < v_today then 'Was due ' || to_char(o.next_due, 'DD Mon YYYY') || ', ' || (v_today - o.next_due) || ' days ago, and is not marked done.'
                  when o.next_due <= v_today + o.remind_days then 'Due in ' || (o.next_due - v_today) || ' days, inside the ' || o.remind_days || '-day reminder window.'
                  else 'Due in ' || (o.next_due - v_today) || ' days. Nothing to do yet.' end) x
    from grc.obligations o
    left join auth.users u on u.id = o.owner_id
    left join grc.controls c on c.id = o.control_id
    where o.tenant_id = p_tenant) s;

  -- 12-month calendar: obligations (with repeats rolled forward) + open key dates
  with ob as (
    select o.id, o.title, o.regulation, o.frequency, o.next_due d from grc.obligations o
     where o.tenant_id = p_tenant and o.active and o.next_due is not null),
  rolled as (
    select ob.id, ob.title, ob.regulation, g.d::date d
      from ob cross join lateral generate_series(ob.d::timestamp,
        (case when ob.frequency = 'once' then ob.d else greatest(ob.d, v_today + 365) end)::timestamp,
        case ob.frequency when 'monthly' then interval '1 month' when 'quarterly' then interval '3 months'
                          when 'half_yearly' then interval '6 months' else interval '1 year' end) g(d)
     where g.d <= v_today + 365),
  ev as (
    select 'obligation' kind, r.id, r.title, r.regulation detail, r.d from rolled r
    union all
    select 'key_date', k.id, k.title, k.kind, k.due_on from grc.key_dates k
     where k.tenant_id = p_tenant and k.done_on is null and k.due_on <= v_today + 365)
  select coalesce(jsonb_agg(jsonb_build_object('kind', ev.kind, 'id', ev.id, 'title', ev.title, 'detail', ev.detail, 'due_on', ev.d,
           'late', ev.d < v_today) order by ev.d, ev.title), '[]') into v_cal from ev;

  return jsonb_build_object('obligations', v_obs, 'calendar', v_cal, 'people', grc.cg8350_people(p_tenant),
    'controls', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'title', c.title) order by c.title), '[]')
                   from grc.controls c where c.tenant_id = p_tenant));
end $$;

create or replace function grc.ob8350_save(p_tenant uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid; v_owner uuid := nullif(p_data->>'owner_id', '')::uuid; v_control uuid := nullif(p_data->>'control_id', '')::uuid;
begin
  perform grc.cg8350_role(p_tenant, true);
  if v_owner is not null and not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = v_owner) then
    raise exception 'The owner must be a member of this company';
  end if;
  if v_control is not null and not exists (select 1 from grc.controls c where c.id = v_control and c.tenant_id = p_tenant) then
    raise exception 'That control was not found';
  end if;
  if p_id is null then
    insert into grc.obligations (tenant_id, title, regulation, clause, regulator, country, frequency, next_due, remind_days, owner_id, control_id, note)
    values (p_tenant, btrim(p_data->>'title'), coalesce(p_data->>'regulation', ''), coalesce(p_data->>'clause', ''),
            coalesce(p_data->>'regulator', ''), coalesce(p_data->>'country', ''), coalesce(p_data->>'frequency', 'yearly'),
            nullif(p_data->>'next_due', '')::date, coalesce(nullif(p_data->>'remind_days', '')::int, 14), v_owner, v_control,
            coalesce(p_data->>'note', ''))
    returning id into v_id;
  else
    update grc.obligations set title = btrim(p_data->>'title'), regulation = coalesce(p_data->>'regulation', ''),
           clause = coalesce(p_data->>'clause', ''), regulator = coalesce(p_data->>'regulator', ''), country = coalesce(p_data->>'country', ''),
           frequency = coalesce(p_data->>'frequency', 'yearly'), next_due = nullif(p_data->>'next_due', '')::date,
           remind_days = coalesce(nullif(p_data->>'remind_days', '')::int, 14), owner_id = v_owner, control_id = v_control,
           active = coalesce((p_data->>'active')::boolean, true), note = coalesce(p_data->>'note', ''), updated_at = now()
     where id = p_id and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Obligation not found'; end if;
  end if;
  return v_id;
end $$;

-- Mark done: log it and roll next_due forward (one-off duties clear next_due)
create or replace function grc.ob8350_done(p_tenant uuid, p_id uuid, p_done_on date, p_note text)
returns date language plpgsql security definer set search_path to '' as $$
declare o grc.obligations; v_next date;
begin
  perform grc.cg8350_role(p_tenant, true);
  select * into o from grc.obligations where id = p_id and tenant_id = p_tenant for update;
  if o.id is null then raise exception 'Obligation not found'; end if;
  insert into grc.obligation_log (tenant_id, obligation_id, due_on, done_on, done_by, note)
  values (p_tenant, p_id, o.next_due, coalesce(p_done_on, current_date), auth.uid(), coalesce(p_note, ''));
  v_next := case when o.next_due is null then null else grc.ob8350_next(o.next_due, o.frequency) end;
  update grc.obligations set next_due = v_next, updated_at = now() where id = p_id;
  return v_next;
end $$;

create or replace function grc.ob8350_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform grc.cg8350_role(p_tenant, true);
  delete from grc.obligations where id = p_id and tenant_id = p_tenant;
end $$;

revoke all on function grc.cg8350_role(uuid, boolean), grc.cg8350_people(uuid), grc.ob8350_next(date, text) from public, anon, authenticated;
revoke all on function grc.ob8350_list(uuid), grc.ob8350_save(uuid, uuid, jsonb), grc.ob8350_done(uuid, uuid, date, text),
  grc.ob8350_delete(uuid, uuid) from public, anon;
grant execute on function grc.ob8350_list(uuid), grc.ob8350_save(uuid, uuid, jsonb), grc.ob8350_done(uuid, uuid, date, text),
  grc.ob8350_delete(uuid, uuid) to authenticated;
