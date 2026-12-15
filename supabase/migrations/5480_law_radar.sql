-- 5480 Tax and law radar.
--
-- Country packs (accounting.country_packs, verified with sources) already hold dated rules: e-invoicing start dates,
-- phases with "appoint a provider by" deadlines (UAE), ZATCA waves with revenue thresholds (Saudi), turnover tiers
-- (Malaysia) and tax rates with a future "from". Today nothing looks ahead: core.country_pack_notices only tells a
-- company after a pack was edited. The radar reads the packs for every country a company works in and lists what is
-- coming in the next 3 years (and what started in the last 90 days), says whether it applies to this company from
-- its own revenue in the books, counts down, and warns owners 90, 30 and 7 days before each date that applies.
--
-- Nothing here is invented: every item comes from a pack and carries the pack's sources and verified status.
-- Where a pack says a mandate is planned but holds no date, the radar says exactly that. Rules only, no AI.

create table if not exists core.radar_acks (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  item_key text not null,
  acked_by uuid not null,
  acked_at timestamptz not null default now(),
  task_id uuid,
  primary key (tenant_id, item_key)
);
alter table core.radar_acks enable row level security;
revoke all on core.radar_acks from public, anon, authenticated;

-- Revenue in the base currency for one calendar year, from the ledger
create or replace function core.radar_revenue(p_tenant uuid, p_from date, p_to date)
returns numeric language sql stable security definer set search_path to '' as $$
  select coalesce(sum(l.credit - l.debit), 0)
  from accounting.journal_lines l join accounting.journal_entries e on e.id = l.entry_id
  join accounting.accounts a on a.id = l.account_id
  where l.tenant_id = p_tenant and a.type = 'revenue' and e.entry_date between p_from and p_to
$$;

-- "Revenue AED 50 million or more" / "below AED 50 million" / "RM25 million to RM100 million" / "Up to RM5 million"
-- -> {lo, hi} in units (hi exclusive). null when the text names no amount.
create or replace function core.radar_band(p_text text)
returns jsonb language plpgsql immutable set search_path to '' as $$
declare t text := lower(coalesce(p_text, '')); nums numeric[]; m text[];
begin
  for m in select regexp_matches(t, '([0-9]+(?:\.[0-9]+)?)\s*(million|billion|m\b|bn\b)?', 'g') loop
    nums := nums || (m[1]::numeric * case when m[2] in ('million', 'm') then 1e6 when m[2] in ('billion', 'bn') then 1e9 else 1 end);
  end loop;
  if nums is null then return null; end if;
  if array_length(nums, 1) >= 2 and t ~ '\d\s*(million|m)?\s*(to|-|–)\s*[a-z]*\s*\d' then
    return jsonb_build_object('lo', nums[1], 'hi', nums[2]);
  elsif t ~ '(below|under|up to|less than)' then
    return jsonb_build_object('lo', 0, 'hi', nums[1]);
  elsif t ~ '(or more|above|over|at least|exceed)' then
    return jsonb_build_object('lo', nums[1], 'hi', null);
  end if;
  return null;
end $$;

-- Every dated item for one company, with whether it applies. Called by the view and the nightly warning.
create or replace function core.radar_items(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  base text := accounting.base_currency(p_tenant);
  out jsonb := '[]'::jsonb; c record; ph jsonb; w jsonb; tx jsonb; r jsonb;
  cur text; rev_12 numeric; band jsonb; applies text; why text; y text; yrev numeric; hit boolean;
  horizon date := current_date + 1100; back date := current_date - 90;
begin
  rev_12 := core.radar_revenue(p_tenant, current_date - 365, current_date);
  for c in
    select cp.country, cp.name, cp.status, cp.verified_by, cp.pack, cp.updated_at,
           coalesce(tc.is_home, false) is_home
    from (select distinct code from core.country_pack_tenant_codes(p_tenant)) u
    join accounting.country_packs cp on cp.country = u.code
    left join core.tenant_countries tc on tc.tenant_id = p_tenant and tc.country = cp.country
  loop
    cur := c.pack->'locale'->>'currency';

    -- e-invoicing: phases (UAE, Malaysia)
    for ph in select v from jsonb_array_elements(coalesce(c.pack->'einvoicing'->'phases', '[]'::jsonb)) v loop
      band := core.radar_band(ph->>'who');
      if band is null then
        applies := case when ph->>'who' ~* 'voluntary|pilot' then 'optional' when ph->>'who' ~* 'government' then 'no' else 'check' end;
        why := case applies when 'optional' then 'Voluntary: you can start early' when 'no' then 'Only for government bodies' else 'Check whether this group includes you' end;
      elsif cur is distinct from base then
        applies := 'check'; why := 'Your books are in ' || coalesce(base, '?') || ', the threshold is in ' || coalesce(cur, '?') || ': check your revenue against it';
      else
        hit := rev_12 >= (band->>'lo')::numeric and (band->>'hi' is null or rev_12 < (band->>'hi')::numeric);
        applies := case when hit then 'yes' else 'no' end;
        why := 'Your revenue in the last 12 months: ' || to_char(round(rev_12), 'FM999,999,999,990') || ' ' || base;
      end if;
      if (ph->>'appoint_asp_by')::date between back and horizon then
        out := out || jsonb_build_object('key', c.country || ':einv:asp:' || (ph->>'appoint_asp_by'), 'country', c.country, 'country_name', c.name,
          'area', 'e-invoicing', 'date', ph->>'appoint_asp_by',
          'title', 'Appoint an e-invoicing service provider (' || (ph->>'who') || ')',
          'detail', coalesce(c.pack->'einvoicing'->>'system', 'E-invoicing') || '. Go-live for this group: ' || coalesce(to_char((coalesce(ph->>'live', ph->>'from'))::date, 'FMDD Mon YYYY'), 'not set') || '.',
          'applies', applies, 'why', why, 'penalties', c.pack->'einvoicing'->'penalties');
      end if;
      if (coalesce(ph->>'live', ph->>'from'))::date between back and horizon then
        out := out || jsonb_build_object('key', c.country || ':einv:live:' || coalesce(ph->>'live', ph->>'from'), 'country', c.country, 'country_name', c.name,
          'area', 'e-invoicing', 'date', coalesce(ph->>'live', ph->>'from'),
          'title', 'E-invoicing becomes compulsory: ' || (ph->>'who'),
          'detail', coalesce(c.pack->'einvoicing'->>'system', 'E-invoicing') || coalesce(', format ' || (c.pack->'einvoicing'->>'format_version'), coalesce(', format ' || (c.pack->'einvoicing'->>'format'), '')) || '.',
          'applies', applies, 'why', why, 'penalties', c.pack->'einvoicing'->'penalties');
      end if;
    end loop;

    -- e-invoicing: ZATCA waves (deadline to integrate; threshold on revenue in any of the named years)
    for w in select v from jsonb_array_elements(coalesce(c.pack->'einvoicing'->'waves', '[]'::jsonb)) v loop
      continue when coalesce((w->>'deadline')::date, (w->>'start')::date) is null
                 or coalesce((w->>'deadline')::date, (w->>'start')::date) not between back and horizon;
      if cur is distinct from base then
        applies := 'check'; why := 'Threshold is in ' || coalesce(cur, '?') || ', your books are in ' || coalesce(base, '?');
      else
        applies := 'no'; why := 'Revenue under ' || to_char((w->>'threshold')::numeric, 'FM999,999,999,990') || ' ' || cur || ' in ' || (select string_agg(x, ', ') from jsonb_array_elements_text(w->'years') x);
        for y in select x from jsonb_array_elements_text(coalesce(w->'years', '[]'::jsonb)) x loop
          yrev := core.radar_revenue(p_tenant, make_date(y::int, 1, 1), make_date(y::int, 12, 31));
          if yrev > (w->>'threshold')::numeric then
            applies := 'yes'; why := 'Your ' || y || ' revenue was ' || to_char(round(yrev), 'FM999,999,999,990') || ' ' || cur || ', over ' || to_char((w->>'threshold')::numeric, 'FM999,999,999,990');
            exit;
          end if;
        end loop;
      end if;
      out := out || jsonb_build_object('key', c.country || ':einv:wave:' || (w->>'wave'), 'country', c.country, 'country_name', c.name,
        'area', 'e-invoicing', 'date', coalesce(w->>'deadline', w->>'start'),
        'title', 'ZATCA e-invoicing wave ' || (w->>'wave') || ': integrate with Fatoora',
        'detail', 'For VAT payers whose revenue went over ' || to_char((w->>'threshold')::numeric, 'FM999,999,999,990') || ' ' || coalesce(cur, '') || ' in ' || (select string_agg(x, ', ') from jsonb_array_elements_text(w->'years') x) || '.'
                  || case when w->>'confidence' <> 'high' then ' (date on file at medium confidence)' else '' end,
        'applies', applies, 'why', why, 'source', w->>'source', 'penalties', c.pack->'einvoicing'->'penalties');
    end loop;

    -- e-invoicing: a single start date with no phases or waves (Germany, UK)
    if not (c.pack->'einvoicing' ? 'phases') and not (c.pack->'einvoicing' ? 'waves')
       and (c.pack->'einvoicing'->>'from')::date between back and horizon then
      out := out || jsonb_build_object('key', c.country || ':einv:from:' || (c.pack->'einvoicing'->>'from'), 'country', c.country, 'country_name', c.name,
        'area', 'e-invoicing', 'date', c.pack->'einvoicing'->>'from',
        'title', 'E-invoicing starts (' || coalesce(c.pack->'einvoicing'->>'mandate', 'mandate') || ')',
        'detail', coalesce(c.pack->'einvoicing'->>'system', '') || coalesce(', format ' || (c.pack->'einvoicing'->>'format'), '') || '.'
                  || case when c.pack->'einvoicing'->>'mandate' = 'phased' then ' Phased: who goes first depends on turnover.' else '' end,
        'applies', 'check', 'why', 'The pack has the start date but not who it covers first: check with your adviser');
    end if;

    -- planned but no date on file
    if c.pack->'einvoicing'->>'mandate' in ('planned', 'phased') and (c.pack->'einvoicing'->>'from') is null
       and not (c.pack->'einvoicing' ? 'phases') then
      out := out || jsonb_build_object('key', c.country || ':einv:undated', 'country', c.country, 'country_name', c.name,
        'area', 'e-invoicing', 'date', null,
        'title', 'E-invoicing is ' || (c.pack->'einvoicing'->>'mandate') || ', no date on file',
        'detail', coalesce(c.pack->'einvoicing'->>'system', '') || '. ErpJoy has no confirmed start date for this country yet.',
        'applies', 'check', 'why', 'Watch for an announcement');
    end if;

    -- tax rates that change
    for tx in select v from jsonb_array_elements(coalesce(c.pack->'taxes', '[]'::jsonb)) v loop
      for r in select v from jsonb_array_elements(coalesce(tx->'rates', '[]'::jsonb)) v loop
        continue when (r->>'from')::date is null or (r->>'from')::date not between back + 1 and horizon;
        out := out || jsonb_build_object('key', c.country || ':tax:' || (tx->>'code') || ':' || (r->>'category') || ':' || (r->>'from'), 'country', c.country, 'country_name', c.name,
          'area', 'tax rate', 'date', r->>'from',
          'title', coalesce(tx->>'name', tx->>'code') || ' ' || (r->>'category') || ' rate becomes ' || coalesce(r->>'rate', '?') || '%',
          'detail', 'Prices, quotes, subscriptions and recurring invoices that run past this date may need the new rate.',
          'applies', case when c.is_home then 'yes' else 'check' end,
          'why', case when c.is_home then 'This is your home country' else 'You work in this country' end);
      end loop;
    end loop;
  end loop;

  return (select coalesce(jsonb_agg(x || jsonb_build_object(
            'days', case when x->>'date' is not null then (x->>'date')::date - current_date end,
            'acked', exists (select 1 from core.radar_acks a where a.tenant_id = p_tenant and a.item_key = x->>'key'))
          order by (x->>'date') nulls last, x->>'key'), '[]'::jsonb)
          from jsonb_array_elements(out) x);
end $$;

-- Screen
create or replace function core.radar_view(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  select m.role into v_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = (select auth.uid());
  if v_role is null then raise exception 'Not found' using errcode = 'P0002'; end if;
  -- items quote the company's revenue, so the radar is for owners, admins and managers only
  if v_role not in ('owner', 'admin', 'manager') then
    raise exception 'Only owners, admins and managers can see the tax and law radar' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'can_act', true,
    'base', accounting.base_currency(p_tenant),
    'items', core.radar_items(p_tenant),
    'countries', coalesce((select jsonb_agg(jsonb_build_object('country', cp.country, 'name', cp.name, 'status', cp.status,
                     'verified_by', cp.verified_by, 'updated_at', cp.updated_at,
                     'sources', jsonb_array_length(coalesce(cp.pack->'sources', '[]'::jsonb))) order by cp.country)
                   from (select distinct code from core.country_pack_tenant_codes(p_tenant)) u
                   join accounting.country_packs cp on cp.country = u.code), '[]'::jsonb));
end $$;

-- Mark seen, optionally adding a to-do due 30 days before the date (or tomorrow if that has passed)
create or replace function core.radar_ack(p_tenant uuid, p_key text, p_task boolean default false)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare it jsonb; v_task uuid; v_role text;
begin
  select m.role into v_role from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = (select auth.uid());
  if coalesce(v_role, '') not in ('owner', 'admin', 'manager') then raise exception 'Only owners, admins and managers can do this' using errcode = '42501'; end if;
  select x into it from jsonb_array_elements(core.radar_items(p_tenant)) x where x->>'key' = p_key;
  if it is null then raise exception 'That item is no longer on the radar' using errcode = 'P0002'; end if;
  if p_task then
    insert into crm.activities (tenant_id, kind, subject, body, due_on, owner_id, created_by)
    values (p_tenant, 'task', left(it->>'title', 200),
            coalesce(it->>'detail', '') || chr(10) || coalesce(it->>'why', '') || chr(10) || 'From the tax and law radar.',
            greatest(current_date + 1, coalesce((it->>'date')::date - 30, current_date + 1)), (select auth.uid()), (select auth.uid()))
    returning id into v_task;
  end if;
  insert into core.radar_acks (tenant_id, item_key, acked_by, task_id) values (p_tenant, p_key, (select auth.uid()), v_task)
  on conflict (tenant_id, item_key) do update set acked_by = excluded.acked_by, acked_at = now(), task_id = coalesce(excluded.task_id, core.radar_acks.task_id);
  return jsonb_build_object('key', p_key, 'task_id', v_task);
end $$;

-- Nightly: warn owners 90, 30 and 7 days before each date that applies (or may apply). One notice per item per mark.
create or replace function core.radar_warn_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; x jsonb; n int := 0;
begin
  for t in select distinct u.tenant_id from (
             select tenant_id from core.tenant_countries union select tenant_id from accounting.tenant_packs where kind = 'country') u
  loop
    begin
      for x in select v from jsonb_array_elements(core.radar_items(t)) v
                where v->>'applies' in ('yes', 'check') and (v->>'days')::int in (90, 30, 7) loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t, m.user_id, (x->>'days') || ' days: ' || left(x->>'title', 150),
               left(coalesce(x->>'country_name', x->>'country') || ', ' || to_char((x->>'date')::date, 'FMDD Mon YYYY') || '. '
                    || coalesce(x->>'detail', '') || E'\n' || coalesce(x->>'why', ''), 2000),
               '/dashboard/accounting/tax-deadlines#radar', 'radar:' || (x->>'key') || ':' || (x->>'days'), 'compliance'
        from public.tenant_members m where m.tenant_id = t and m.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end loop;
    exception when others then
      raise warning 'radar % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function core.radar_revenue(uuid, date, date), core.radar_band(text), core.radar_items(uuid), core.radar_warn_all() from public, anon, authenticated;
revoke all on function core.radar_view(uuid), core.radar_ack(uuid, text, boolean) from public, anon;
grant execute on function core.radar_view(uuid), core.radar_ack(uuid, text, boolean) to authenticated;

select cron.schedule('law-radar-daily', '20 5 * * *', 'select core.radar_warn_all()')
 where not exists (select 1 from cron.job where jobname = 'law-radar-daily');
