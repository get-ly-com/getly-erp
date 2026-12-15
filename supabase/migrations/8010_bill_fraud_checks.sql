-- 8010 Bill fraud checks (Accounts Payable).
-- Duplicates are already covered (5660 duplicate payment stopper, 1645 three-way match). This adds the other
-- warning signs auditors look for on supplier bills, as plain rules with a "Why?" for every point:
--   new_supplier_big_bill   supplier added in the last 30 days and this bill is 3x the company's typical bill or more
--   round_amount            1,000 or more and an exact multiple of 1,000
--   just_under_limit        within 5% under the company's approval limit (set on the screen; default 5,000)
--   split_bills             same supplier, same day, two or more bills each under the limit that together go over it
--   amount_spike            3x or more the supplier's own average over at least 3 earlier bills
--   weekend_entry           keyed in on a Saturday or Sunday
--   shared_contact          supplier shares an email or phone with another supplier
-- Score = sum of rule weights (capped at 99). Rules only, read-only on bills: it never blocks or pays. People decide.
--   analytics.ap_fraud_report(tenant, days)          flagged open and recent bills with reasons
--   analytics.ap_fraud_settings_save(tenant, limit, min_score)
--   analytics.ap_fraud_review(tenant, bill, verdict, note)   'cleared' or 'escalated'; 'reopen' removes the review
-- Undo: supabase/rollback/8010_bill_fraud_checks_down.sql

create table if not exists analytics.ap_fraud_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  approval_limit numeric not null default 5000 check (approval_limit > 0),
  min_score int not null default 30 check (min_score between 1 and 99),
  updated_by uuid,
  updated_at timestamptz not null default now()
);
alter table analytics.ap_fraud_settings enable row level security;
revoke all on analytics.ap_fraud_settings from public, anon, authenticated;

create table if not exists analytics.ap_fraud_reviews (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  bill_id uuid not null,
  verdict text not null check (verdict in ('cleared', 'escalated')),
  note text,
  reviewed_by uuid not null,
  reviewed_at timestamptz not null default now(),
  primary key (tenant_id, bill_id)
);
alter table analytics.ap_fraud_reviews enable row level security;
revoke all on analytics.ap_fraud_reviews from public, anon, authenticated;

-- Members can read their own company's rows (writes go only through the functions below).
drop policy if exists ap_fraud_settings_read on analytics.ap_fraud_settings;
create policy ap_fraud_settings_read on analytics.ap_fraud_settings for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = ap_fraud_settings.tenant_id and m.user_id = (select auth.uid())));
drop policy if exists ap_fraud_reviews_read on analytics.ap_fraud_reviews;
create policy ap_fraud_reviews_read on analytics.ap_fraud_reviews for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = ap_fraud_reviews.tenant_id and m.user_id = (select auth.uid())));

create or replace function analytics.ap_fraud_role(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid()));
begin
  if r is null or r not in ('owner', 'admin', 'accountant') or access.gate(p_tenant, 'accounting.view') = 'deny' then
    raise exception 'Only the owner, admins and accountants can see bill fraud checks' using errcode = '42501';
  end if;
  return r;
end $$;

create or replace function analytics.ap_fraud_flags(p_tenant uuid, p_days int)
returns table (bill_id uuid, score int, reasons jsonb)
language sql stable security definer set search_path to '' as $$
  with cfg as (
    select coalesce((select s.approval_limit from analytics.ap_fraud_settings s where s.tenant_id = p_tenant), 5000) lim
  ), bl as (
    select b.id, b.vendor_id, b.amount, b.bill_date, b.created_at, b.status, v.created_at v_created,
           lower(nullif(btrim(v.email), '')) email, nullif(regexp_replace(coalesce(v.phone, ''), '[^0-9]', '', 'g'), '') phone
      from accounting.bills b join accounting.vendors v on v.id = b.vendor_id
     where b.tenant_id = p_tenant and b.status <> 'void' and b.bill_date >= current_date - p_days
  ), typical as (
    select percentile_cont(0.5) within group (order by b.amount) med
      from accounting.bills b where b.tenant_id = p_tenant and b.status <> 'void' and b.bill_date >= current_date - 365
  ), hits as (
    select x.id, 'new_supplier_big_bill' rule, 30 w,
           'Supplier was added ' || (current_date - x.v_created::date) || ' days ago and this bill is '
             || round((x.amount / t.med)::numeric, 1) || ' times your typical bill.' why
      from bl x, typical t
     where x.v_created >= now() - interval '30 days' and t.med > 0 and x.amount >= 3 * t.med
    union all
    select x.id, 'round_amount', 10, 'The amount is an exact round number (' || x.amount || '). Real invoices rarely are.'
      from bl x where x.amount >= 1000 and mod(x.amount, 1000) = 0
    union all
    select x.id, 'just_under_limit', 25, 'The amount is just under your approval limit of ' || c.lim || ', so it skips a second sign-off.'
      from bl x, cfg c where x.amount >= c.lim * 0.95 and x.amount < c.lim
    union all
    select x.id, 'split_bills', 30, 'This supplier has ' || g.n || ' bills on ' || x.bill_date || ' that are each under the limit but add up to '
             || g.total || '. That can be one purchase split to avoid approval.'
      from bl x, cfg c,
           lateral (select count(*) n, sum(y.amount) total from bl y
                     where y.vendor_id = x.vendor_id and y.bill_date = x.bill_date and y.amount < c.lim) g
     where x.amount < c.lim and g.n >= 2 and g.total >= c.lim
    union all
    select x.id, 'amount_spike', 20, 'This bill is ' || round(x.amount / h.avg_amt, 1) || ' times this supplier''s usual bill of '
             || round(h.avg_amt, 2) || ' (from ' || h.n || ' earlier bills).'
      from bl x,
           lateral (select avg(e.amount) avg_amt, count(*) n from accounting.bills e
                     where e.tenant_id = p_tenant and e.vendor_id = x.vendor_id and e.status <> 'void'
                       and e.id <> x.id and e.bill_date < x.bill_date and e.bill_date >= x.bill_date - 365) h
     where h.n >= 3 and h.avg_amt > 0 and x.amount >= 3 * h.avg_amt
    union all
    select x.id, 'weekend_entry', 5, 'Keyed in on a ' || trim(to_char(x.created_at, 'Day')) || '.'
      from bl x where extract(isodow from x.created_at) in (6, 7)
    union all
    select x.id, 'shared_contact', 25, 'Another supplier (' || o.name || ') has the same '
             || case when x.email is not null and lower(o.email) = x.email then 'email' else 'phone number' end
             || '. Two supplier records for one person is a classic fake-supplier sign.'
      from bl x,
           lateral (select v2.name, v2.email from accounting.vendors v2
                     where v2.tenant_id = p_tenant and v2.id <> x.vendor_id
                       and ((x.email is not null and lower(nullif(btrim(v2.email), '')) = x.email)
                         or (x.phone is not null and length(x.phone) >= 7
                             and regexp_replace(coalesce(v2.phone, ''), '[^0-9]', '', 'g') = x.phone))
                     limit 1) o
  )
  select h.id, least(99, sum(h.w))::int,
         jsonb_agg(jsonb_build_object('rule', h.rule, 'points', h.w, 'why', h.why) order by h.w desc)
    from hits h group by h.id
$$;

create or replace function analytics.ap_fraud_report(p_tenant uuid, p_days int default 90)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_days int := least(greatest(coalesce(p_days, 90), 7), 365);
        v_lim numeric; v_min int; v_rows jsonb;
begin
  perform analytics.ap_fraud_role(p_tenant);
  select coalesce(s.approval_limit, 5000), coalesce(s.min_score, 30) into v_lim, v_min
    from (select 1) z left join analytics.ap_fraud_settings s on s.tenant_id = p_tenant;

  select coalesce(jsonb_agg(jsonb_build_object(
           'bill_id', b.id, 'number', b.bill_number, 'vendor', v.name, 'date', b.bill_date, 'amount', b.amount,
           'paid', b.amount_paid, 'currency', b.currency, 'status', b.status, 'score', f.score, 'reasons', f.reasons,
           'verdict', r.verdict, 'note', r.note, 'reviewed_at', r.reviewed_at)
           order by (r.verdict is null) desc, f.score desc, b.amount desc), '[]'::jsonb)
    into v_rows
    from (select * from analytics.ap_fraud_flags(p_tenant, v_days) where score >= v_min order by score desc limit 300) f
    join accounting.bills b on b.id = f.bill_id and b.tenant_id = p_tenant
    join accounting.vendors v on v.id = b.vendor_id
    left join analytics.ap_fraud_reviews r on r.tenant_id = p_tenant and r.bill_id = b.id;

  return jsonb_build_object('days', v_days, 'approval_limit', v_lim, 'min_score', v_min, 'bills', v_rows);
end $$;

create or replace function analytics.ap_fraud_settings_save(p_tenant uuid, p_limit numeric, p_min_score int)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare r text := analytics.ap_fraud_role(p_tenant);
begin
  if r not in ('owner', 'admin') then
    raise exception 'Only the owner or an admin can change these settings' using errcode = '42501';
  end if;
  if p_limit is null or p_limit <= 0 then raise exception 'Approval limit must be more than zero' using errcode = '22023'; end if;
  if p_min_score is null or p_min_score < 1 or p_min_score > 99 then
    raise exception 'Minimum score must be between 1 and 99' using errcode = '22023';
  end if;
  insert into analytics.ap_fraud_settings (tenant_id, approval_limit, min_score, updated_by, updated_at)
  values (p_tenant, p_limit, p_min_score, (select auth.uid()), now())
  on conflict (tenant_id) do update set approval_limit = excluded.approval_limit, min_score = excluded.min_score,
    updated_by = excluded.updated_by, updated_at = now();
  return analytics.ap_fraud_report(p_tenant);
end $$;

create or replace function analytics.ap_fraud_review(p_tenant uuid, p_bill uuid, p_verdict text, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  perform analytics.ap_fraud_role(p_tenant);
  if not exists (select 1 from accounting.bills b where b.id = p_bill and b.tenant_id = p_tenant) then
    raise exception 'Bill not found' using errcode = 'P0002';
  end if;
  if p_verdict = 'reopen' then
    delete from analytics.ap_fraud_reviews where tenant_id = p_tenant and bill_id = p_bill;
  elsif p_verdict in ('cleared', 'escalated') then
    insert into analytics.ap_fraud_reviews (tenant_id, bill_id, verdict, note, reviewed_by)
    values (p_tenant, p_bill, p_verdict, left(nullif(btrim(p_note), ''), 500), (select auth.uid()))
    on conflict (tenant_id, bill_id) do update set verdict = excluded.verdict, note = excluded.note,
      reviewed_by = excluded.reviewed_by, reviewed_at = now();
  else
    raise exception 'Choose cleared, escalated or reopen' using errcode = '22023';
  end if;
  return analytics.ap_fraud_report(p_tenant);
end $$;

revoke all on function analytics.ap_fraud_role(uuid), analytics.ap_fraud_flags(uuid, int) from public, anon, authenticated;
revoke all on function analytics.ap_fraud_report(uuid, int), analytics.ap_fraud_settings_save(uuid, numeric, int),
  analytics.ap_fraud_review(uuid, uuid, text, text) from public, anon;
grant execute on function analytics.ap_fraud_report(uuid, int), analytics.ap_fraud_settings_save(uuid, numeric, int),
  analytics.ap_fraud_review(uuid, uuid, text, text) to authenticated;
