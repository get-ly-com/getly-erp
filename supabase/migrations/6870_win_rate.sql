-- 6870 Quote Win Rate: quote-to-order win rate by salesperson, customer and size band, and where quotes die.
--
-- The Quotes page shows one accept rate (accepted / (accepted + declined)). It hides the quotes that never got an answer,
-- the drafts that were never sent, and the accepted quotes that never became an order or an invoice. This follows every
-- quote of the last 12 months to the place it stopped:
--   never_sent   draft, created 14+ days ago and still not sent
--   open         sent, still inside its validity (or no validity and issued under 60 days ago): no verdict yet, not counted
--   gone_quiet   sent, no valid-until date, issued 60+ days ago, no answer
--   expired      sent and past its valid-until date with no answer
--   declined     the customer said no
--   won_stuck    accepted 14+ days ago but no order (revenue.orders.quote_id, not cancelled) and no invoice: won, then dropped
--   won          accepted (or invoiced) and turned into an order or an invoice (or accepted under 14 days ago)
-- Win rate = (won + won_stuck) / (won + won_stuck + declined + expired + gone_quiet). Conversion rate = won / the same base.
--
-- Reused, nothing duplicated (no new tables, no new columns):
--   crm.quotes                 the "won" (accepted or invoiced) and "expired" (sent, past valid_until) rules are the same as
--                              the quote lab (5750, build/quote-lab) and quote-to-cash (6490). The quote lab explains WHY
--                              quotes win (send speed, margin, new vs returning); this shows WHERE they die and who/which
--                              customer wins them. It does not repeat the lab's margin, send-speed or loss-reason views.
--   crm.deals.owner_id         salesperson = the deal owner, else the quote's creator (same as 6490 and the rep scoreboard)
--   revenue.orders.quote_id    the link 6490 uses for "accepted to order"
--   pipeline hygiene (6110) covers deals, quote chase (6220) open quotes to chase, quote margins (5352) one quote's margin:
--   none of them measures the win rate by customer or size band.
-- Size bands: quartiles of this company's own answered quotes. A salesperson needs 3 answered quotes, a customer 3, else
-- they fold into "Others". Insights are rules (15+ point gaps between bands with 5+ answered each). Fewer than 10 answered
-- quotes = no verdict. Owners, admins and accountants only (analytics.ceo_role): staff win rates are in there.
-- Daily job at 12:51 UTC: tells owners once a month when accepted quotes are stuck with no order or invoice.
-- Undo: supabase/rollback/6870_win_rate_down.sql

create or replace function analytics.wr6870_rules()
returns jsonb language sql immutable set search_path to '' as $$
  select '{"days":365,"draft_stale_days":14,"quiet_days":60,"stuck_days":14,"min_answered":10,"min_band":3,"insight_n":5,"insight_gap":15}'::jsonb
$$;

-- One row per quote in the window with where it ended up. No role check (callers do it).
create or replace function analytics.wr6870_rows(p_tenant uuid, p_today date default current_date)
returns table (quote_id uuid, quote_number text, stage text, total numeric, staff uuid, company_id uuid)
language sql stable security definer set search_path to '' as $$
  with r as (select analytics.wr6870_rules() j)
  select x.id, x.quote_number,
    case
      when x.status = 'declined' then 'declined'
      when x.status = 'accepted' or x.invoice_id is not null then
        case when x.invoice_id is null
              and not exists (select 1 from revenue.orders o where o.tenant_id = p_tenant and o.quote_id = x.id
                                and o.status <> 'cancelled')
              and coalesce(x.accepted_at::date, x.issue_date) <= p_today - (r.j->>'stuck_days')::int
             then 'won_stuck' else 'won' end
      when x.status = 'draft' then
        case when x.created_at::date <= p_today - (r.j->>'draft_stale_days')::int then 'never_sent' end
      when x.status = 'sent' then
        case when x.valid_until is not null and x.valid_until < p_today then 'expired'
             when x.valid_until is null and x.issue_date <= p_today - (r.j->>'quiet_days')::int then 'gone_quiet'
             else 'open' end
    end,
    coalesce(x.total, 0), coalesce(d.owner_id, x.created_by), x.company_id
  from crm.quotes x
  cross join r
  left join crm.deals d on d.id = x.deal_id and d.tenant_id = p_tenant
  where x.tenant_id = p_tenant
    and coalesce(x.issue_date, x.created_at::date) between p_today - (r.j->>'days')::int and p_today
$$;

-- Rows {oc, label, ord, total} -> one band per label with answered, won, win rate
create or replace function analytics.wr6870_bands(p_rows jsonb)
returns jsonb language sql immutable set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'label', b.label, 'answered', b.won + b.lost, 'won', b.won, 'lost', b.lost, 'stuck', b.stuck,
      'win_rate', round(100.0 * b.won / (b.won + b.lost), 1), 'won_value', b.won_value) order by b.ord, b.won + b.lost desc), '[]'::jsonb)
  from (select x->>'label' label, min((x->>'ord')::int) ord,
               count(*) filter (where x->>'oc' in ('won', 'won_stuck')) won,
               count(*) filter (where x->>'oc' in ('declined', 'expired', 'gone_quiet')) lost,
               count(*) filter (where x->>'oc' = 'won_stuck') stuck,
               coalesce(round(sum((x->>'total')::numeric) filter (where x->>'oc' in ('won', 'won_stuck')), 2), 0) won_value
          from jsonb_array_elements(p_rows) x
         where x->>'oc' in ('won', 'won_stuck', 'declined', 'expired', 'gone_quiet')
         group by x->>'label') b
$$;

-- The whole answer for one company. No role check: callers are wr6870_win_rate (checks) and the daily job.
create or replace function analytics.wr6870_build(p_tenant uuid, p_today date default current_date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  j jsonb := analytics.wr6870_rules();
  v_min int := (j->>'min_band')::int;
  v_all jsonb; v_ans jsonb; v_p numeric[]; v_won int; v_lost int; v_conv int;
  v_stages jsonb; v_staff jsonb; v_cust jsonb; v_size jsonb; v_insights jsonb; v_stuck jsonb; v_cur text;
begin
  v_cur := coalesce(accounting.base_currency(p_tenant), 'USD');
  select coalesce(jsonb_agg(jsonb_build_object('id', r.quote_id, 'no', r.quote_number, 'oc', r.stage, 'total', r.total,
                                               'staff', r.staff, 'company', r.company_id)), '[]'::jsonb)
    into v_all from analytics.wr6870_rows(p_tenant, p_today) r where r.stage is not null;

  -- where quotes die: every stage with count and value, in the order a quote travels
  select coalesce(jsonb_agg(jsonb_build_object('stage', s.stage, 'label', s.label, 'quotes', coalesce(z.n, 0), 'value', coalesce(z.v, 0))
                            order by s.ord), '[]'::jsonb)
    into v_stages
    from (values (1, 'never_sent', 'Drafts never sent'), (2, 'open', 'Sent, waiting for an answer'),
                 (3, 'gone_quiet', 'Sent, no answer for 60+ days'), (4, 'expired', 'Expired without an answer'),
                 (5, 'declined', 'Declined'), (6, 'won_stuck', 'Accepted, but no order or invoice'),
                 (7, 'won', 'Won and turned into an order or invoice')) s(ord, stage, label)
    left join (select x->>'oc' oc, count(*) n, round(sum((x->>'total')::numeric), 2) v
                 from jsonb_array_elements(v_all) x group by x->>'oc') z on z.oc = s.stage;

  select coalesce(jsonb_agg(x), '[]'::jsonb) into v_ans
    from jsonb_array_elements(v_all) x where x->>'oc' in ('won', 'won_stuck', 'declined', 'expired', 'gone_quiet');
  select count(*) filter (where x->>'oc' in ('won', 'won_stuck')), count(*) filter (where x->>'oc' not in ('won', 'won_stuck')),
         count(*) filter (where x->>'oc' = 'won')
    into v_won, v_lost, v_conv from jsonb_array_elements(v_ans) x;

  select coalesce(jsonb_agg(jsonb_build_object('quote_id', x->>'id', 'quote_number', x->>'no', 'total', (x->>'total')::numeric)
                            order by (x->>'total')::numeric desc), '[]'::jsonb)
    into v_stuck from (select x from jsonb_array_elements(v_all) x where x->>'oc' = 'won_stuck'
                        order by (x->>'total')::numeric desc limit 5) t(x);

  if v_won + v_lost < (j->>'min_answered')::int then
    return jsonb_build_object('status', 'not_enough', 'currency', v_cur, 'days', j->'days', 'min_answered', j->'min_answered',
      'answered', v_won + v_lost, 'won', v_won, 'stages', v_stages, 'stuck_quotes', v_stuck, 'insights', '[]'::jsonb);
  end if;

  -- size bands: quartiles of this company's own answered quotes
  select array[percentile_cont(0.25) within group (order by (x->>'total')::numeric),
               percentile_cont(0.5) within group (order by (x->>'total')::numeric),
               percentile_cont(0.75) within group (order by (x->>'total')::numeric)]
    into v_p from jsonb_array_elements(v_ans) x;
  select analytics.wr6870_bands(coalesce(jsonb_agg(jsonb_build_object('oc', z.x->>'oc', 'total', z.x->'total', 'ord', z.k, 'label',
      case z.k when 1 then 'Up to ' || to_char(round(v_p[1]), 'FM999,999,999,990')
               when 2 then to_char(round(v_p[1]), 'FM999,999,999,990') || ' to ' || to_char(round(v_p[2]), 'FM999,999,999,990')
               when 3 then to_char(round(v_p[2]), 'FM999,999,999,990') || ' to ' || to_char(round(v_p[3]), 'FM999,999,999,990')
               else 'Over ' || to_char(round(v_p[3]), 'FM999,999,999,990') end)), '[]'::jsonb))
    into v_size
    from (select x, case when (x->>'total')::numeric <= v_p[1] then 1 when (x->>'total')::numeric <= v_p[2] then 2
                         when (x->>'total')::numeric <= v_p[3] then 3 else 4 end k
            from jsonb_array_elements(v_ans) x) z;

  -- salesperson: fewer than 3 answered quotes fold into "Others"
  select analytics.wr6870_bands(coalesce(jsonb_agg(jsonb_build_object('oc', y.oc, 'total', y.total, 'ord', y.ord, 'label', y.label)), '[]'::jsonb))
    into v_staff
    from (select z.oc, z.total, case when z.n >= v_min then z.nm else 'Others (under ' || v_min || ' quotes each)' end label,
                 case when z.n >= v_min then 1 else 2 end ord
            from (select x->>'oc' oc, x->'total' total,
                         case when x->>'staff' is null then 'Not recorded'
                              else coalesce(nullif(u.raw_user_meta_data->>'full_name', ''), u.email, 'Unknown') end nm,
                         count(*) over (partition by x->>'staff') n
                    from jsonb_array_elements(v_ans) x left join auth.users u on u.id = (x->>'staff')::uuid) z) y;

  -- customer: top 8 customers by answered quotes; the rest fold into "Others"
  select coalesce(jsonb_agg(b order by (b->>'answered')::int desc) filter (where rk <= 8 or b->>'label' like 'Others%' or b->>'label' = 'No customer'), '[]'::jsonb)
    into v_cust
    from (select b, row_number() over (order by (b->>'label') like 'Others%' or (b->>'label') = 'No customer', (b->>'answered')::int desc) rk
            from jsonb_array_elements(analytics.wr6870_bands(coalesce((
              select jsonb_agg(jsonb_build_object('oc', z.oc, 'total', z.total, 'ord', 1, 'label',
                       case when z.cid is null then 'No customer' when z.n >= v_min then coalesce(c.name, 'Unknown')
                            else 'Others (under ' || v_min || ' quotes each)' end))
                from (select x->>'oc' oc, x->'total' total, (x->>'company')::uuid cid,
                             count(*) over (partition by x->>'company') n from jsonb_array_elements(v_ans) x) z
                left join crm.companies c on c.id = z.cid and c.tenant_id = p_tenant), '[]'::jsonb))) b) t;

  -- rule-based sentences
  select coalesce(jsonb_agg(i.s order by i.ord, i.gap desc), '[]'::jsonb) into v_insights
  from (
    select 2 ord, d.gap, format('By %s, "%s" wins %s%% of quotes (%s answered) and "%s" only %s%% (%s answered).',
             d.dim, d.best_label, round(d.best_rate), d.best_n, d.worst_label, round(d.worst_rate), d.worst_n) s
      from (select dd.dim,
                   (array_agg(b->>'label' order by (b->>'win_rate')::numeric desc))[1] best_label,
                   max((b->>'win_rate')::numeric) best_rate,
                   (array_agg(b->>'answered' order by (b->>'win_rate')::numeric desc))[1] best_n,
                   (array_agg(b->>'label' order by (b->>'win_rate')::numeric asc))[1] worst_label,
                   min((b->>'win_rate')::numeric) worst_rate,
                   (array_agg(b->>'answered' order by (b->>'win_rate')::numeric asc))[1] worst_n,
                   max((b->>'win_rate')::numeric) - min((b->>'win_rate')::numeric) gap
              from (values ('salesperson', v_staff), ('customer', v_cust), ('quote size', v_size)) dd(dim, bands),
                   lateral jsonb_array_elements(dd.bands) b
             where (b->>'answered')::int >= (j->>'insight_n')::int and b->>'label' not like 'Others%'
             group by dd.dim having count(*) >= 2) d
     where d.gap >= (j->>'insight_gap')::int
    union all
    -- the stage where the most lost value died
    select 1, 0, format('Most lost value dies at "%s": %s quotes worth %s.', lower(s->>'label'), s->>'quotes',
                        to_char((s->>'value')::numeric, 'FM999,999,999,990'))
      from (select s from jsonb_array_elements(v_stages) s
             where s->>'stage' in ('gone_quiet', 'expired', 'declined', 'won_stuck') and (s->>'quotes')::int > 0
             order by (s->>'value')::numeric desc limit 1) t
  ) i;

  return jsonb_build_object(
    'status', 'ok', 'currency', v_cur, 'today', p_today, 'days', j->'days',
    'answered', v_won + v_lost, 'won', v_won, 'lost', v_lost, 'converted', v_conv,
    'win_rate', round(100.0 * v_won / (v_won + v_lost), 1),
    'conversion_rate', round(100.0 * v_conv / (v_won + v_lost), 1),
    'stages', v_stages, 'by_salesperson', v_staff, 'by_customer', v_cust, 'by_size', v_size,
    'stuck_quotes', v_stuck, 'insights', v_insights);
end $$;

-- What the card calls
create or replace function analytics.wr6870_win_rate(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.wr6870_build(p_tenant, current_date);
end $$;

-- Daily: tell owners once a month when accepted quotes have sat 14+ days with no order and no invoice.
create or replace function analytics.wr6870_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; n int := 0; k int; failed int := 0; v_key text := to_char(current_date, 'YYYY-MM'); v_n int; v_v numeric;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and exists (select 1 from crm.quotes q where q.tenant_id = m.tenant_id and q.status = 'accepted' and q.invoice_id is null
                     and q.issue_date >= current_date - 365)
  loop
    begin
      select count(*), coalesce(sum(r.total), 0) into v_n, v_v
        from analytics.wr6870_rows(t.tenant_id, current_date) r where r.stage = 'won_stuck';
      if v_n > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Won quotes with no order or invoice',
               format('%s accepted quote%s worth %s %s ha%s no order and no invoice after 14 days.', v_n,
                      case when v_n = 1 then '' else 's' end, coalesce(accounting.base_currency(t.tenant_id), 'USD'),
                      to_char(v_v, 'FM999,999,999,990'), case when v_n = 1 then 's' else 've' end),
               '/dashboard/crm/quotes#win-rate', 'winrate6870:stuck:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        get diagnostics k = row_count;
        n := n + k;
      end if;
    exception when others then
      failed := failed + 1;
      raise warning 'wr6870_notify_all: company % skipped: %', t.tenant_id, sqlerrm;
    end;
  end loop;
  if failed > 0 then raise warning 'wr6870_notify_all: % companies skipped', failed; end if;
  return n;
end $$;

revoke all on function analytics.wr6870_rules(), analytics.wr6870_rows(uuid, date), analytics.wr6870_bands(jsonb),
  analytics.wr6870_build(uuid, date), analytics.wr6870_notify_all() from public, anon, authenticated;
revoke all on function analytics.wr6870_win_rate(uuid) from public, anon;
grant execute on function analytics.wr6870_win_rate(uuid) to authenticated;

select cron.schedule('win-rate-6870-daily', '51 12 * * *', 'select analytics.wr6870_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'win-rate-6870-daily');
