-- 8250 Campaign advisor (Marketing Automation + Campaign Management gaps: campaign optimisation, real-time
-- adjustments, campaign ROI).
--
-- For every email campaign sent in the last 90 days with at least 20 real (non-test) emails, a health score out of
-- 100 and plain-English advice, each with a Why? line showing the numbers behind it. Rules only, no AI:
--   low_open      open rate under 15%                       -25  "Try a shorter, clearer subject line"
--   low_click     clicks under 10% of opens (opens >= 10)   -20  "Make the main button clearer"
--   bounces       bounce rate over 5%                       -25  "Clean the list before the next send"
--   unsubscribes  unsubscribe rate over 1% or any complaint -20  "Send less often or to a narrower group"
--   no_sales      cost above zero and no sales tied to it   -10  "Spending with nothing to show yet"
-- Sales tied to a campaign: invoices (not draft/void/cancelled) to an address that clicked an email from it,
-- dated within 30 days after the click (same rule as marketing.performance in 442). ROI = (sales - cost) / cost.
--
-- Reused: marketing.campaigns, marketing.sends, accounting.invoices, marketing.is_member. The one new table keeps
-- "hide this advice" choices so a team can clear advice they have acted on. Nothing is sent or changed by this.

create table if not exists marketing.campaign_advice_hidden (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  campaign_id uuid not null references marketing.campaigns(id) on delete cascade,
  rule text not null check (rule in ('low_open', 'low_click', 'bounces', 'unsubscribes', 'no_sales')),
  hidden_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  unique (tenant_id, campaign_id, rule)
);
create index if not exists idx_campaign_advice_hidden_tenant on marketing.campaign_advice_hidden (tenant_id);

alter table marketing.campaign_advice_hidden enable row level security;
drop policy if exists tenant_rows on marketing.campaign_advice_hidden;
create policy tenant_rows on marketing.campaign_advice_hidden for select to authenticated
  using (exists (select 1 from public.tenant_members tm where tm.tenant_id = campaign_advice_hidden.tenant_id
                   and tm.user_id = auth.uid()));
revoke all on marketing.campaign_advice_hidden from public, anon;
grant select on marketing.campaign_advice_hidden to authenticated;

-- One row per campaign with its figures. No access check (callers do it).
create or replace function marketing.ca8250_compute(p_tenant uuid)
returns table (campaign_id uuid, name text, sent bigint, opened bigint, clicked bigint, bounced bigint,
               unsubscribed bigint, complained bigint, cost numeric, sales numeric, orders bigint, last_sent timestamptz)
language sql stable security definer set search_path to '' as $$
  with s as (
    select x.campaign_id, count(*) filter (where x.status = 'sent') sent, count(x.opened_at) opened,
           count(x.clicked_at) clicked, count(x.bounced_at) bounced, count(x.unsubscribed_at) unsubscribed,
           count(x.complained_at) complained, max(x.created_at) last_sent
      from marketing.sends x
     where x.tenant_id = p_tenant and x.channel = 'email' and x.kind = 'campaign' and x.campaign_id is not null
       and not coalesce(x.test_mode, false) and x.created_at >= now() - interval '90 days'
     group by x.campaign_id),
  v as (
    select k.campaign_id, count(distinct i.id) orders, coalesce(sum(distinct_amt.amt), 0) sales
      from (select distinct x.campaign_id, lower(x.address) addr, min(x.clicked_at) first_click
              from marketing.sends x
             where x.tenant_id = p_tenant and x.kind = 'campaign' and x.clicked_at is not null
               and x.created_at >= now() - interval '90 days'
             group by x.campaign_id, lower(x.address)) k
      join accounting.invoices i on i.tenant_id = p_tenant and lower(i.customer_email) = k.addr
       and i.status not in ('draft', 'void', 'cancelled')
       and coalesce(i.invoice_date::timestamptz, i.created_at) between k.first_click and k.first_click + interval '30 days'
      cross join lateral (select coalesce(i.base_amount, i.amount) amt) distinct_amt
     group by k.campaign_id)
  select c.id, c.name, s.sent, s.opened, s.clicked, s.bounced, s.unsubscribed, s.complained,
         coalesce(c.cost, 0), coalesce(v.sales, 0), coalesce(v.orders, 0), s.last_sent
    from s join marketing.campaigns c on c.id = s.campaign_id and c.tenant_id = p_tenant
    left join v on v.campaign_id = s.campaign_id
   where s.sent >= 20;
$$;

create or replace function marketing.ca8250_advice(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_out jsonb;
begin
  if not marketing.is_member(p_tenant) then raise exception 'Not found' using errcode = '42501'; end if;
  with f as (
    select r.*, round(100.0 * r.opened / r.sent, 1) open_pct,
           case when r.opened > 0 then round(100.0 * r.clicked / r.opened, 1) end click_pct,
           round(100.0 * r.bounced / r.sent, 1) bounce_pct, round(100.0 * r.unsubscribed / r.sent, 2) unsub_pct
      from marketing.ca8250_compute(p_tenant) r),
  a as (
    select f.campaign_id, t.rule, t.points, t.title, t.why
      from f cross join lateral (values
        ('low_open', 25, 'Try a shorter, clearer subject line',
         'Only ' || f.open_pct || '% opened it (' || f.opened || ' of ' || f.sent || '). Under 15% is low.', f.open_pct < 15),
        ('low_click', 20, 'Make the main button clearer',
         'Of ' || f.opened || ' people who opened it, ' || coalesce(f.click_pct, 0) || '% clicked. Under 10% is low.',
         f.opened >= 10 and coalesce(f.click_pct, 0) < 10),
        ('bounces', 25, 'Clean the list before the next send',
         f.bounce_pct || '% bounced (' || f.bounced || ' emails). Over 5% can get your emails marked as spam.', f.bounce_pct > 5),
        ('unsubscribes', 20, 'Send less often or to a narrower group',
         f.unsubscribed || ' unsubscribed (' || f.unsub_pct || '%) and ' || f.complained || ' marked it as spam.',
         f.unsub_pct > 1 or f.complained > 0),
        ('no_sales', 10, 'Spending with nothing to show yet',
         'It cost ' || f.cost || ' and no sale came from anyone who clicked within 30 days.', f.cost > 0 and f.sales = 0)
      ) t(rule, points, title, why, hit)
     where t.hit and not exists (select 1 from marketing.campaign_advice_hidden h
                                  where h.tenant_id = p_tenant and h.campaign_id = f.campaign_id and h.rule = t.rule))
  select jsonb_build_object(
    'as_of', now(),
    'campaigns', coalesce(jsonb_agg(jsonb_build_object(
      'id', f.campaign_id, 'name', f.name, 'sent', f.sent, 'opened', f.opened, 'clicked', f.clicked,
      'open_pct', f.open_pct, 'click_pct', f.click_pct, 'bounce_pct', f.bounce_pct, 'unsub_pct', f.unsub_pct,
      'cost', f.cost, 'sales', f.sales, 'orders', f.orders, 'last_sent', f.last_sent,
      'roi_pct', case when f.cost > 0 then round(100 * (f.sales - f.cost) / f.cost, 0) end,
      'score', greatest(0, 100 - coalesce((select sum(a.points) from a where a.campaign_id = f.campaign_id), 0)),
      'advice', coalesce((select jsonb_agg(jsonb_build_object('rule', a.rule, 'title', a.title, 'why', a.why, 'points', a.points)
                                           order by a.points desc) from a where a.campaign_id = f.campaign_id), '[]'::jsonb))
      order by f.last_sent desc), '[]'::jsonb))
  into v_out from f;
  return v_out;
end $$;

create or replace function marketing.ca8250_hide(p_tenant uuid, p_campaign uuid, p_rule text)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  if not marketing.is_member(p_tenant) then raise exception 'Not found' using errcode = '42501'; end if;
  if not exists (select 1 from marketing.campaigns c where c.id = p_campaign and c.tenant_id = p_tenant) then
    raise exception 'Campaign not found';
  end if;
  if p_rule not in ('low_open', 'low_click', 'bounces', 'unsubscribes', 'no_sales') then
    raise exception 'Unknown advice';
  end if;
  insert into marketing.campaign_advice_hidden (tenant_id, campaign_id, rule)
  values (p_tenant, p_campaign, p_rule) on conflict (tenant_id, campaign_id, rule) do nothing;
end $$;

revoke all on function marketing.ca8250_compute(uuid) from public, anon, authenticated;
revoke all on function marketing.ca8250_advice(uuid), marketing.ca8250_hide(uuid, uuid, text) from public, anon;
grant execute on function marketing.ca8250_advice(uuid), marketing.ca8250_hide(uuid, uuid, text) to authenticated;
