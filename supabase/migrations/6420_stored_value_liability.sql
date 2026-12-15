-- 6420 Gift card and points liability.
--
-- Money a customer has already paid for, or been given, and has not spent yet is money the business owes them. It sits in
-- four places, none of which shows the whole picture, so this reads them all (read only, no new tables) and adds them up:
--   gift_card     gift cards and referral reward cards: commerce.gift_cards kind 'gift', status 'active' (migrations 135, 876).
--                 Ledger: account 2250 Gift Cards Outstanding, credited when the card is sold or the reward is given.
--   store_credit  customer wallets from refunds to store credit: commerce.gift_cards kind 'store_credit' (877). Ledger: 2250.
--   points        shop loyalty points: commerce.loyalty x commerce.settings.point_value (064). Ledger: none. Points are
--                 never booked, so this is a promise to customers that is not on the balance sheet.
--   hotel_points  hotel guest points: sum of scheduler.hotel_loyalty_ledger x hotel_loyalty_settings.point_value (380). Ledger: none.
-- Customer deposits (6020, build/deposits) are a separate promise and are NOT counted here.
-- Only the company's base currency is added up; cards in another currency are counted and left out.
--
-- Age is days since the money or points arrived, first in first out: spending uses the oldest value first, so what is
-- left is the newest. Cards and wallets use their own ledger (gift_card_ledger, positive rows are money in), shop points use
-- orders.points_earned, hotel points use the hotel ledger. Dormant is days since the balance last moved.
--   expiring       cards and wallets whose expires_on falls inside the next p_expiry_days (default 90).
--   expired        past expires_on and still holding money. The app refuses to spend them, yet the money is still booked
--                  in 2250 as owed. Whether it may be released as income depends on local law, so it is shown, not moved.
--   breakage       gift cards only (a wallet is topped up again and again, so its history says nothing). Among gift cards
--                  sold more than p_mature_months ago, the share of the balance still unspent that has lapsed (past expiry,
--                  or nothing has moved for p_dormant_months). Applied to the balance not yet lapsed this gives the
--                  expected breakage. It needs at least 20 such cards; otherwise no estimate is made. A lower bound, not a promise.
-- The books check compares what the sources that post to the ledger (gift cards and store credit) add up to with the balance
-- of account 2250 (or any liability account named gift card, voucher or store credit). The difference is shown, not hidden.
-- Rules only, no AI. Owners, admins and accountants (analytics.ceo_role).

-- Every balance held, one row each (base currency)
create or replace function analytics.sv_items(p_tenant uuid)
returns table (source text, party text, ref text, amount numeric, points numeric, since date, last_activity date,
               expires_on date, in_ledger boolean)
language sql stable security definer set search_path to '' as $$
  with cur as (select coalesce(accounting.base_currency(p_tenant), 'USD') c),
  g as (
    select x.id, x.kind, x.code, x.current_balance, x.expires_on, x.created_at, c.name
      from commerce.gift_cards x
      left join accounting.customers c on c.id = x.customer_id
     where x.tenant_id = p_tenant and x.status = 'active' and x.current_balance > 0.005
       and x.currency = (select c from cur)
  ), gpos as (
    select l.gift_card_id, l.created_at::date d,
           coalesce(sum(l.amount) over (partition by l.gift_card_id order by l.created_at desc, l.id
                                        rows between unbounded preceding and 1 preceding), 0) before_amt
      from commerce.gift_card_ledger l
     where l.tenant_id = p_tenant and l.amount > 0
       and l.gift_card_id in (select id from g)
  ), gact as (
    select l.gift_card_id, max(l.created_at)::date d from commerce.gift_card_ledger l
     where l.tenant_id = p_tenant and l.gift_card_id in (select id from g) group by 1
  ), pv as (
    select coalesce((select s.point_value from commerce.settings s where s.tenant_id = p_tenant), 0.01) v
  ), lo as (
    select y.customer_id, y.points, c.name
      from commerce.loyalty y join accounting.customers c on c.id = y.customer_id and c.tenant_id = y.tenant_id
     where y.tenant_id = p_tenant and y.points > 0
  ), opos as (
    select o.customer_id, coalesce(o.paid_at, o.created_at)::date d,
           coalesce(sum(o.points_earned) over (partition by o.customer_id order by coalesce(o.paid_at, o.created_at) desc, o.id
                                               rows between unbounded preceding and 1 preceding), 0) before_amt
      from commerce.orders o
     where o.tenant_id = p_tenant and o.points_earned > 0 and o.customer_id in (select customer_id from lo)
  ), hs as (
    select s.point_value v from scheduler.hotel_loyalty_settings s where s.tenant_id = p_tenant and s.point_value > 0
  ), hb as (
    select h.guest_id, sum(h.points) pts, max(h.created_at)::date last_d from scheduler.hotel_loyalty_ledger h
     where h.tenant_id = p_tenant and exists (select 1 from hs) group by h.guest_id having sum(h.points) > 0
  ), hpos as (
    select h.guest_id, h.created_at::date d,
           coalesce(sum(h.points) over (partition by h.guest_id order by h.created_at desc, h.id
                                        rows between unbounded preceding and 1 preceding), 0) before_amt
      from scheduler.hotel_loyalty_ledger h
     where h.tenant_id = p_tenant and h.points > 0 and h.guest_id in (select guest_id from hb)
  )
  select case g.kind when 'store_credit' then 'store_credit' else 'gift_card' end,
         coalesce(g.name, 'Not linked to a customer'),
         case g.kind when 'store_credit' then null else 'card ending ' || right(g.code, 4) end,
         round(g.current_balance, 2), null::numeric,
         coalesce((select min(p.d) from gpos p where p.gift_card_id = g.id and p.before_amt < g.current_balance), g.created_at::date),
         coalesce((select a.d from gact a where a.gift_card_id = g.id), g.created_at::date),
         g.expires_on, true
    from g
  union all
  select 'points', lo.name, null::text, round(lo.points * (select v from pv), 2), lo.points::numeric,
         coalesce((select min(p.d) from opos p where p.customer_id = lo.customer_id and p.before_amt < lo.points), current_date),
         coalesce((select max(p.d) from opos p where p.customer_id = lo.customer_id), current_date),
         null::date, false
    from lo where (select v from pv) > 0
  union all
  select 'hotel_points', gu.name, null::text, round(hb.pts * (select v from hs), 2), hb.pts::numeric,
         coalesce((select min(p.d) from hpos p where p.guest_id = hb.guest_id and p.before_amt < hb.pts), hb.last_d),
         hb.last_d, null::date, false
    from hb join scheduler.hotel_guests gu on gu.id = hb.guest_id and gu.tenant_id = p_tenant
$$;

-- Balance of the account the cards and wallets are booked to
create or replace function analytics.sv_accounts(p_tenant uuid)
returns table (code text, name text, balance numeric)
language sql stable security definer set search_path to '' as $$
  select a.code, a.name, round(coalesce(sum(jl.credit - jl.debit), 0), 2)
    from accounting.accounts a
    left join accounting.journal_lines jl on jl.account_id = a.id and jl.tenant_id = p_tenant
   where a.tenant_id = p_tenant and a.type = 'liability'
     and (a.code = '2250' or a.name ~* '(gift ?cards?|gift vouchers?|store credit)')
   group by a.id, a.code, a.name
   order by a.code
$$;

-- The balances as a jsonb array, back to rows (a stable function cannot keep a temp table)
create or replace function analytics.sv_unpack(p_items jsonb)
returns table (source text, party text, ref text, amount numeric, points numeric, since date, last_activity date,
               expires_on date, in_ledger boolean, age int, dormant int)
language sql immutable set search_path to '' as $$
  select * from jsonb_to_recordset(p_items) as x(source text, party text, ref text, amount numeric, points numeric, since date,
    last_activity date, expires_on date, in_ledger boolean, age int, dormant int)
$$;

-- Gift card history: has the balance left on old cards lapsed? Gift cards only, every status but cancelled.
create or replace function analytics.sv_breakage(p_tenant uuid, p_mature_months int, p_dormant_months int, p_open_gift numeric, p_lapsed_open numeric)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  n int; n_left int; sold numeric; remaining numeric; lapsed numeric; v_rate numeric; v_exp numeric;
begin
  with c as (
    select x.id, x.initial_balance, x.current_balance, x.status, x.expires_on,
           coalesce((select max(l.created_at)::date from commerce.gift_card_ledger l where l.gift_card_id = x.id), x.created_at::date) last_d
      from commerce.gift_cards x
     where x.tenant_id = p_tenant and x.kind = 'gift' and x.status in ('active', 'used') and x.currency = v_cur
       and x.created_at < now() - make_interval(months => p_mature_months)
  )
  select count(*), count(*) filter (where status = 'active' and current_balance > 0.005),
         coalesce(sum(initial_balance), 0),
         coalesce(sum(current_balance) filter (where status = 'active'), 0),
         coalesce(sum(current_balance) filter (where status = 'active'
                   and (expires_on < current_date or last_d < current_date - make_interval(months => p_dormant_months))), 0)
    into n, n_left, sold, remaining, lapsed from c;

  if n_left < 20 or remaining <= 0 then
    return jsonb_build_object('status', 'not_enough_history', 'mature_cards', n, 'cards_with_balance', n_left,
      'mature_months', p_mature_months, 'dormant_months', p_dormant_months, 'sold', round(sold, 2), 'expected', null,
      'sentence', case when n = 0 then 'No gift cards are old enough yet to learn from.'
        else format('Only %s gift cards sold over %s months ago still hold money; at least 20 are needed to estimate breakage.', n_left, p_mature_months) end);
  end if;
  v_rate := round(lapsed / remaining, 4);
  v_exp := round(greatest(p_open_gift - p_lapsed_open, 0) * v_rate, 2);
  return jsonb_build_object('status', 'estimated', 'mature_cards', n, 'cards_with_balance', n_left,
    'mature_months', p_mature_months, 'dormant_months', p_dormant_months, 'sold', round(sold, 2),
    'left_unspent', round(remaining, 2), 'lapsed', round(lapsed, 2), 'rate', v_rate, 'expected', v_exp,
    'sentence', format('Of the %s still unspent on gift cards sold over %s months ago, %s%% has lapsed (past expiry, or untouched for %s months). The same share of the rest, about %s, is likely never to be spent.',
      to_char(remaining, 'FM999,999,999,990'), p_mature_months, to_char(round(v_rate * 100, 1), 'FM990.0'), p_dormant_months, to_char(v_exp, 'FM999,999,999,990')));
end $$;

-- The whole answer for one company. No role check: callers are stored_value_liability (checks) and the monthly job.
create or replace function analytics.sv_build(p_tenant uuid, p_expiry_days int default 90, p_mature_months int default 12, p_dormant_months int default 12)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_exp_days int := least(greatest(coalesce(p_expiry_days, 90), 7), 365);
  v_mature int := least(greatest(coalesce(p_mature_months, 12), 6), 60);
  v_dorm int := least(greatest(coalesce(p_dormant_months, 12), 3), 60);
  v_cur text := coalesce(accounting.base_currency(p_tenant), 'USD');
  v_total numeric; v_n int; v_tracked numeric; v_ledger numeric; v_diff numeric; v_status text; v_recon text;
  v_soon_amt numeric; v_soon_n int; v_expired_amt numeric; v_expired_n int; v_dorm_amt numeric; v_dorm_n int;
  v_gift numeric; v_lapsed_gift numeric; v_other_cur int; v_points numeric;
  v_items jsonb; v_sources jsonb; v_buckets jsonb; v_holders jsonb; v_soon jsonb; v_expired jsonb; v_accts jsonb; v_break jsonb; v_sentence text;
begin
  select coalesce(jsonb_agg(to_jsonb(q)), '[]'::jsonb) into v_items
    from (select i.source, i.party, i.ref, i.amount, i.points, i.since, i.last_activity, i.expires_on, i.in_ledger,
                 greatest(current_date - i.since, 0) as age, greatest(current_date - i.last_activity, 0) as dormant
            from analytics.sv_items(p_tenant) i) q;

  select coalesce(sum(amount), 0), count(*) into v_total, v_n from analytics.sv_unpack(v_items);
  select coalesce(sum(amount) filter (where in_ledger), 0), coalesce(sum(amount) filter (where source in ('points', 'hotel_points')), 0)
    into v_tracked, v_points from analytics.sv_unpack(v_items);
  select coalesce(sum(amount), 0), count(*) into v_soon_amt, v_soon_n from analytics.sv_unpack(v_items)
   where expires_on >= current_date and expires_on <= current_date + v_exp_days;
  select coalesce(sum(amount), 0), count(*) into v_expired_amt, v_expired_n from analytics.sv_unpack(v_items) where expires_on < current_date;
  select coalesce(sum(amount), 0), count(*) into v_dorm_amt, v_dorm_n from analytics.sv_unpack(v_items)
   where dormant >= v_dorm * 30 and (expires_on is null or expires_on >= current_date);
  select coalesce(sum(amount) filter (where source = 'gift_card'), 0),
         coalesce(sum(amount) filter (where source = 'gift_card' and (expires_on < current_date or dormant >= v_dorm * 30)), 0)
    into v_gift, v_lapsed_gift from analytics.sv_unpack(v_items);
  select count(*) into v_other_cur from commerce.gift_cards x
   where x.tenant_id = p_tenant and x.status = 'active' and x.current_balance > 0.005 and x.currency <> v_cur;

  select coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'balance', balance)), '[]'::jsonb),
         coalesce(sum(balance), 0) into v_accts, v_ledger from analytics.sv_accounts(p_tenant);
  v_diff := round(v_ledger - v_tracked, 2);
  v_status := case when jsonb_array_length(v_accts) = 0 then (case when v_tracked > 0.5 then 'no_account' else 'none' end)
                   when abs(v_diff) <= 1 then 'matches'
                   when v_diff > 0 then 'ledger_higher' else 'cards_higher' end;
  v_recon := case v_status
    when 'matches' then 'Gift cards and store credit match the liability account in the books.'
    when 'ledger_higher' then format('The books hold %s more than the cards and wallets can explain. Look for a journal posted straight to the account, or cards that were cancelled without reversing the entry.', to_char(v_diff, 'FM999,999,999,990'))
    when 'cards_higher' then format('Cards and wallets add up to %s more than the books show. A card may have been booked to another account.', to_char(-v_diff, 'FM999,999,999,990'))
    when 'no_account' then 'Gift cards or store credit are held but the books have no gift card liability account to show them in.'
    else 'No gift cards or store credit are held and the books show no balance.' end;

  select coalesce(jsonb_agg(jsonb_build_object('source', s.source, 'label', s.label, 'count', s.n, 'amount', s.amt, 'points', s.pts,
           'expiring', s.soon, 'expired', s.gone, 'in_ledger', s.in_ledger) order by s.amt desc), '[]'::jsonb) into v_sources
    from (select x.source,
                 case x.source when 'gift_card' then 'Gift cards' when 'store_credit' then 'Store credit' when 'points' then 'Shop loyalty points'
                   else 'Hotel loyalty points' end label,
                 count(*) n, round(sum(x.amount), 2) amt, round(coalesce(sum(x.points), 0), 0) pts,
                 round(coalesce(sum(x.amount) filter (where x.expires_on >= current_date and x.expires_on <= current_date + v_exp_days), 0), 2) soon,
                 round(coalesce(sum(x.amount) filter (where x.expires_on < current_date), 0), 2) gone, bool_and(x.in_ledger) in_ledger
            from analytics.sv_unpack(v_items) x group by x.source) s;

  select coalesce(jsonb_agg(jsonb_build_object('label', b.label, 'amount', b.amt, 'count', b.n) order by b.o), '[]'::jsonb) into v_buckets
    from (select o, label, round(coalesce(sum(amount), 0), 2) amt, count(x.*) n
            from (values (1, '0-90 days', 0, 90), (2, '91-180 days', 91, 180), (3, '181-365 days', 181, 365), (4, 'Over 1 year', 366, 100000)) g(o, label, lo, hi)
            left join analytics.sv_unpack(v_items) x on x.age between g.lo and g.hi
           group by o, label) b;

  select coalesce(jsonb_agg(c order by (c->>'amount')::numeric desc), '[]'::jsonb) into v_holders
    from (select jsonb_build_object('name', min(party), 'amount', round(sum(amount), 2), 'items', count(*), 'oldest_days', max(age)) c
            from analytics.sv_unpack(v_items) where party <> 'Not linked to a customer'
           group by lower(btrim(party)) order by sum(amount) desc limit 10) q;

  select coalesce(jsonb_agg(jsonb_build_object('source', source, 'party', party, 'ref', ref, 'amount', amount, 'expires_on', expires_on,
           'days_left', expires_on - current_date) order by expires_on, amount desc), '[]'::jsonb) into v_soon
    from (select * from analytics.sv_unpack(v_items) where expires_on >= current_date and expires_on <= current_date + v_exp_days
           order by expires_on, amount desc limit 25) s;

  select coalesce(jsonb_agg(jsonb_build_object('source', source, 'party', party, 'ref', ref, 'amount', amount, 'expired_on', expires_on,
           'days_ago', current_date - expires_on) order by amount desc), '[]'::jsonb) into v_expired
    from (select * from analytics.sv_unpack(v_items) where expires_on < current_date order by amount desc limit 25) s;

  v_break := analytics.sv_breakage(p_tenant, v_mature, v_dorm, v_gift, v_lapsed_gift);

  v_sentence := case when v_n = 0 then 'No gift cards, store credit or loyalty points are owed to customers.'
    else format('%s is owed to customers across %s %s%s%s.', to_char(v_total, 'FM999,999,999,990'), v_n,
         case when v_n = 1 then 'balance' else 'balances' end,
         case when v_soon_n > 0 then format('; %s on %s %s runs out within %s days', to_char(v_soon_amt, 'FM999,999,999,990'), v_soon_n,
              case when v_soon_n = 1 then 'balance' else 'balances' end, v_exp_days) else '' end,
         case when v_expired_n > 0 then format('; %s on %s %s is past its expiry and still booked as owed', to_char(v_expired_amt, 'FM999,999,999,990'), v_expired_n,
              case when v_expired_n = 1 then 'balance' else 'balances' end) else '' end) end;

  return jsonb_build_object(
    'currency', v_cur, 'as_of', current_date, 'expiry_days', v_exp_days,
    'total_owed', round(v_total, 2), 'balances', v_n, 'points_not_in_books', round(v_points, 2), 'other_currency_cards', v_other_cur,
    'expiring_amount', round(v_soon_amt, 2), 'expiring_count', v_soon_n,
    'expired_amount', round(v_expired_amt, 2), 'expired_count', v_expired_n,
    'dormant_amount', round(v_dorm_amt, 2), 'dormant_count', v_dorm_n, 'dormant_months', v_dorm,
    'sources', v_sources, 'age_buckets', v_buckets, 'holders', v_holders, 'expiring', v_soon, 'expired', v_expired,
    'breakage', v_break,
    'reconciliation', jsonb_build_object('status', v_status, 'accounts', v_accts, 'ledger_balance', round(v_ledger, 2),
        'tracked_in_ledger', round(v_tracked, 2), 'difference', v_diff, 'sentence', v_recon),
    'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.stored_value_liability(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.sv_build(p_tenant);
end $$;

-- Monthly: tell the owners about balances about to expire, money past expiry still booked as owed, and when the books and the
-- cards do not match. Each at most once a month.
create or replace function analytics.stored_value_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; r jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from commerce.gift_cards x where x.tenant_id = m.tenant_id and x.status = 'active' and x.current_balance > 0)
         or exists (select 1 from commerce.loyalty y where y.tenant_id = m.tenant_id and y.points > 0)
         or exists (select 1 from scheduler.hotel_loyalty_ledger h where h.tenant_id = m.tenant_id))
  loop
    begin
      g := analytics.sv_build(t.tenant_id);
      r := g->'reconciliation';
      if (g->>'expiring_count')::int > 0 or (g->>'expired_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Gift cards and store credit expiring', g->>'sentence',
               '/dashboard/shop/gift-cards#stored-value', 'stored-value:expiry:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
      if r->>'status' in ('ledger_higher', 'cards_higher', 'no_account') then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Gift cards and store credit do not match the books', r->>'sentence',
               '/dashboard/shop/gift-cards#stored-value', 'stored-value:recon:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.sv_items(uuid), analytics.sv_unpack(jsonb), analytics.sv_accounts(uuid),
  analytics.sv_breakage(uuid, int, int, numeric, numeric), analytics.sv_build(uuid, int, int, int),
  analytics.stored_value_notify_all() from public, anon, authenticated;
revoke all on function analytics.stored_value_liability(uuid) from public, anon;
grant execute on function analytics.stored_value_liability(uuid) to authenticated;

select cron.schedule('stored-value-monthly', '34 10 1 * *', 'select analytics.stored_value_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'stored-value-monthly');
