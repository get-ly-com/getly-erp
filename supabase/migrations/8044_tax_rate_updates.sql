-- 8044 Tax rate updates.
--
-- Rate change notices: "UK standard VAT goes from 20% to 22% on 1 April". A notice is either published for everyone
-- (tenant_id null, added by the platform team with the service key) or added by a company for itself (from its adviser).
-- Each company sees the notices for the countries it works in (core.tenant_countries) and its own, and can:
--   apply    once the start date has come: adds a new tax rate (accounting.tax_rates) at the new rate. Old rates are not
--            changed, so documents already sent keep their tax. The 8043 trail records the new rate.
--   dismiss  not relevant to this company.
-- A second rule compares the company's active rates with the country packs (core.country_packs): a country the company
-- works in whose standard rate is not among its active rates is listed with the reason. Rules only, no AI. Needs 8040, 8043.

create table if not exists accounting.tax_rate_notices (
  id              uuid primary key default gen_random_uuid(),
  tenant_id       uuid references public.tenants(id) on delete cascade,  -- null = published for every company
  country         text not null check (country ~ '^[A-Z]{2}$'),
  tax_name        text not null check (length(tax_name) between 1 and 80),
  old_rate        numeric check (old_rate is null or old_rate between 0 and 100),
  new_rate        numeric not null check (new_rate between 0 and 100),
  effective_from  date not null,
  source          text check (source is null or length(source) <= 300),
  created_at      timestamptz not null default now()
);
create index if not exists ix_tax_rate_notices_country on accounting.tax_rate_notices (country, effective_from desc);

create table if not exists accounting.tax_rate_notice_status (
  tenant_id    uuid not null references public.tenants(id) on delete cascade,
  notice_id    uuid not null references accounting.tax_rate_notices(id) on delete cascade,
  status       text not null check (status in ('applied', 'dismissed')),
  tax_rate_id  uuid,
  decided_by   uuid references auth.users(id) on delete set null,
  decided_at   timestamptz not null default now(),
  primary key (tenant_id, notice_id)
);

alter table accounting.tax_rate_notices enable row level security;
alter table accounting.tax_rate_notice_status enable row level security;
revoke all on accounting.tax_rate_notices, accounting.tax_rate_notice_status from public, anon, authenticated;
grant select on accounting.tax_rate_notices, accounting.tax_rate_notice_status to authenticated;
drop policy if exists tax_rate_notices_read on accounting.tax_rate_notices;
create policy tax_rate_notices_read on accounting.tax_rate_notices for select to authenticated
  using (tenant_id is null or exists (select 1 from public.tenant_members m where m.tenant_id = tax_rate_notices.tenant_id and m.user_id = (select auth.uid())));
drop policy if exists tax_rate_notice_status_read on accounting.tax_rate_notice_status;
create policy tax_rate_notice_status_read on accounting.tax_rate_notice_status for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = tax_rate_notice_status.tenant_id and m.user_id = (select auth.uid())));

drop trigger if exists tr8043_tax_rate_notices on accounting.tax_rate_notices;
create trigger tr8043_tax_rate_notices after insert or update or delete on accounting.tax_rate_notices
  for each row execute function accounting.tc8043_log('Tax rate notice');
drop trigger if exists tr8043_tax_rate_notice_status on accounting.tax_rate_notice_status;
create trigger tr8043_tax_rate_notice_status after insert or update or delete on accounting.tax_rate_notice_status
  for each row execute function accounting.tc8043_log('Tax rate notice decision');

create or replace function accounting.tax_rate_updates(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform accounting.tc8040_role(p_tenant, false);
  return jsonb_build_object(
    'countries', coalesce((select jsonb_agg(tc.country order by tc.is_home desc, tc.country) from core.tenant_countries tc where tc.tenant_id = p_tenant), '[]'::jsonb),
    'notices', coalesce((select jsonb_agg(jsonb_build_object(
        'id', n.id, 'own', n.tenant_id is not null, 'country', n.country, 'tax_name', n.tax_name, 'old_rate', n.old_rate,
        'new_rate', n.new_rate, 'effective_from', n.effective_from, 'source', n.source,
        'status', coalesce(s.status, case when n.effective_from > current_date then 'coming' else 'due' end),
        'days_to_go', greatest(n.effective_from - current_date, 0),
        'has_rate', exists (select 1 from accounting.tax_rates r where r.tenant_id = p_tenant and coalesce(r.is_active, true) and r.rate = n.new_rate),
        'why', case when s.status = 'applied' then 'Added as a new tax rate on ' || to_char(s.decided_at, 'DD Mon YYYY') || '.'
                    when s.status = 'dismissed' then 'Marked as not relevant.'
                    when n.effective_from > current_date then 'Starts in ' || (n.effective_from - current_date) || ' day(s). You can add the new rate from the start date.'
                    when exists (select 1 from accounting.tax_rates r where r.tenant_id = p_tenant and coalesce(r.is_active, true) and r.rate = n.new_rate)
                      then 'In force, and you already have an active ' || n.new_rate || '% rate. Check items use it.'
                    else 'In force since ' || to_char(n.effective_from, 'DD Mon YYYY') || ' and you have no active ' || n.new_rate || '% rate yet.' end)
        order by n.effective_from desc)
      from accounting.tax_rate_notices n
      left join accounting.tax_rate_notice_status s on s.notice_id = n.id and s.tenant_id = p_tenant
     where n.tenant_id = p_tenant
        or (n.tenant_id is null and n.country in (select tc.country from core.tenant_countries tc where tc.tenant_id = p_tenant))), '[]'::jsonb),
    'gaps', coalesce((select jsonb_agg(jsonb_build_object('country', cp.code, 'standard', cp.tax_standard,
        'why', 'You work in ' || cp.code || ', where the standard rate is ' || cp.tax_standard || '%, but none of your active tax rates is '
               || cp.tax_standard || '%. Add it, or check the country pack if the rate has changed.'))
      from core.tenant_countries tc join core.country_packs cp on cp.code = tc.country
     where tc.tenant_id = p_tenant and cp.tax_standard is not null and cp.tax_standard > 0
       and not exists (select 1 from accounting.tax_rates r where r.tenant_id = p_tenant and coalesce(r.is_active, true) and r.rate = cp.tax_standard)), '[]'::jsonb));
end $$;

create or replace function accounting.tax_rate_notice_add(p_tenant uuid, p_country text, p_tax_name text, p_old numeric, p_new numeric,
                                                         p_effective date, p_source text default null)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform accounting.tc8040_role(p_tenant, true);
  insert into accounting.tax_rate_notices (tenant_id, country, tax_name, old_rate, new_rate, effective_from, source)
  values (p_tenant, upper(trim(p_country)), trim(p_tax_name), p_old, p_new, p_effective, nullif(trim(p_source), ''))
  returning id into v_id;
  return v_id;
end $$;

create or replace function accounting.tax_rate_notice_decide(p_tenant uuid, p_notice uuid, p_action text)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare n accounting.tax_rate_notices; v_rate uuid;
begin
  perform accounting.tc8040_role(p_tenant, true);
  if p_action not in ('apply', 'dismiss') then raise exception 'Choose apply or dismiss' using errcode = '22023'; end if;
  select * into n from accounting.tax_rate_notices x where x.id = p_notice and (x.tenant_id = p_tenant or x.tenant_id is null);
  if n.id is null then raise exception 'That notice was not found' using errcode = 'P0002'; end if;
  if exists (select 1 from accounting.tax_rate_notice_status s where s.tenant_id = p_tenant and s.notice_id = p_notice) then
    raise exception 'This notice has already been dealt with' using errcode = '23505';
  end if;
  if p_action = 'apply' then
    if n.effective_from > current_date then
      raise exception 'This rate starts on %. Add it from that day so earlier sales keep the old rate.', to_char(n.effective_from, 'DD Mon YYYY') using errcode = '22023';
    end if;
    insert into accounting.tax_rates (tenant_id, name, rate, is_active)
    values (p_tenant, left(n.tax_name || ' ' || n.new_rate || '% (' || n.country || ' from ' || to_char(n.effective_from, 'DD Mon YYYY') || ')', 100), n.new_rate, true)
    returning id into v_rate;
  end if;
  insert into accounting.tax_rate_notice_status (tenant_id, notice_id, status, tax_rate_id, decided_by)
  values (p_tenant, p_notice, case p_action when 'apply' then 'applied' else 'dismissed' end, v_rate, (select auth.uid()));
  return jsonb_build_object('status', p_action, 'tax_rate_id', v_rate);
end $$;

revoke all on function accounting.tax_rate_updates(uuid) from public, anon;
revoke all on function accounting.tax_rate_notice_add(uuid, text, text, numeric, numeric, date, text) from public, anon;
revoke all on function accounting.tax_rate_notice_decide(uuid, uuid, text) from public, anon;
grant execute on function accounting.tax_rate_updates(uuid) to authenticated;
grant execute on function accounting.tax_rate_notice_add(uuid, text, text, numeric, numeric, date, text) to authenticated;
grant execute on function accounting.tax_rate_notice_decide(uuid, uuid, text) to authenticated;
