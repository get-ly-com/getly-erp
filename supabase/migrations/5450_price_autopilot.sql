-- 5450 Autopilot with a leash, for prices.
--
-- The price advisor (5203, analytics.price_advice) already suggests rises with reasons: costs went up,
-- the margin is under target, and how sales reacted to earlier changes. Today a person applies each one.
-- Here the owner puts the advisor on a leash and it applies the safe ones itself, every morning:
--
--   mode        off      nothing runs (default)
--               suggest  runs every morning, applies nothing, lists what it would do
--               auto     applies changes inside the leash, holds the rest for a person
--   leash       max_step_pct   largest rise in one step (1-15%, default 5): a bigger suggestion is cut to it
--               cooldown_days  an item whose price changed in the last N days is left alone (default 90)
--               max_items      most items changed in one morning (default 10)
--
-- Every change goes through analytics.price_apply as the owner who set the leash, so it is logged in
-- analytics.price_changes like a hand-made change (drift watch and price-rise follow-ups see it).
-- If that person is no longer an owner, autopilot stops. The company emergency stop (brain.agent_stopped)
-- stops it too. Each change can be undone in one tap while the price is still the one autopilot set.
-- Owners get one notice per morning listing what changed. Rules only, no AI.

create table if not exists analytics.price_leash (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  mode text not null default 'off' check (mode in ('off', 'suggest', 'auto')),
  max_step_pct numeric not null default 5 check (max_step_pct between 1 and 15),
  cooldown_days int not null default 90 check (cooldown_days between 30 and 365),
  max_items int not null default 10 check (max_items between 1 and 100),
  set_by uuid not null,
  set_at timestamptz not null default now()
);
create table if not exists analytics.price_autopilot_log (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  run_id uuid not null,
  item_id uuid not null references inventory.items(id) on delete cascade,
  item_name text,
  status text not null check (status in ('applied', 'would_apply', 'held', 'undone')),
  old_price numeric, new_price numeric, suggested numeric,
  why text, hold_reason text,
  created_at timestamptz not null default now(),
  undone_at timestamptz, undone_by uuid
);
create index if not exists price_autopilot_log_idx on analytics.price_autopilot_log (tenant_id, created_at desc);
alter table analytics.price_leash enable row level security;
alter table analytics.price_autopilot_log enable row level security;
revoke all on analytics.price_leash, analytics.price_autopilot_log from public, anon, authenticated;

-- What one run would do, without changing anything. Called as a person (owner/admin via price_advice).
create or replace function analytics.price_autopilot_plan(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare l analytics.price_leash; adv jsonb; out jsonb := '[]'::jsonb; x jsonb; n int := 0; tgt numeric; last_change timestamptz;
begin
  select * into l from analytics.price_leash where tenant_id = p_tenant;
  if not found then l.max_step_pct := 5; l.cooldown_days := 90; l.max_items := 10; end if;
  adv := analytics.price_advice(p_tenant, null);
  for x in select v from jsonb_array_elements(coalesce(adv->'items', '[]'::jsonb)) v loop
    tgt := least((x->>'suggested')::numeric, round((x->>'list')::numeric * (1 + l.max_step_pct / 100), 2));
    select max(c.changed_at) into last_change from analytics.price_changes c
     where c.tenant_id = p_tenant and c.item_id = (x->>'id')::uuid and c.group_id is null;
    out := out || jsonb_build_object(
      'item_id', x->>'id', 'name', x->>'name', 'old_price', (x->>'list')::numeric, 'suggested', (x->>'suggested')::numeric,
      'new_price', tgt, 'step_pct', round((tgt / (x->>'list')::numeric - 1) * 100, 1),
      'gain_year', x->'gain_year', 'why', coalesce(x->'why'->>0, 'The price advisor suggests it'),
      'hold_reason', case
        when last_change > now() - make_interval(days => l.cooldown_days)
          then 'Price changed on ' || to_char(last_change, 'FMDD Mon') || ', inside the ' || l.cooldown_days || '-day rest'
        when tgt <= (x->>'list')::numeric then 'Rise too small to be worth it'
        when n >= l.max_items then 'Over the ' || l.max_items || ' items a morning limit'
        end);
    if (out->-1->>'hold_reason') is null then n := n + 1; end if;
  end loop;
  return jsonb_build_object('currency', adv->>'currency', 'items', out, 'to_apply', n);
end $$;

-- One morning's run as the owner who set the leash. Returns what happened.
create or replace function analytics.price_autopilot_run(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare l analytics.price_leash; plan jsonb; x jsonb; run uuid := gen_random_uuid(); applied int := 0; held int := 0; lines text;
begin
  select * into l from analytics.price_leash where tenant_id = p_tenant;
  if not found or l.mode = 'off' then return jsonb_build_object('ran', false, 'why', 'Autopilot is off'); end if;
  if coalesce(access.base_role(p_tenant, l.set_by), '') <> 'owner' then
    update analytics.price_leash set mode = 'off' where tenant_id = p_tenant;
    return jsonb_build_object('ran', false, 'why', 'The person who set the leash is no longer an owner, so autopilot was switched off');
  end if;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', l.set_by, 'role', 'authenticated', 'aal', 'aal2', 'via', 'price_autopilot')::text, true);
  perform set_config('request.jwt.claim.sub', l.set_by::text, true);
  if brain.agent_stopped(p_tenant, 'price_autopilot', null) then
    return jsonb_build_object('ran', false, 'why', 'Agents are stopped for this company');
  end if;

  plan := analytics.price_autopilot_plan(p_tenant);
  for x in select v from jsonb_array_elements(plan->'items') v loop
    if x->>'hold_reason' is null and l.mode = 'auto' then
      begin
        perform analytics.price_apply(p_tenant, (x->>'item_id')::uuid, (x->>'new_price')::numeric, left('Autopilot: ' || (x->>'why'), 300));
        insert into analytics.price_autopilot_log (tenant_id, run_id, item_id, item_name, status, old_price, new_price, suggested, why)
        values (p_tenant, run, (x->>'item_id')::uuid, x->>'name', 'applied', (x->>'old_price')::numeric, (x->>'new_price')::numeric, (x->>'suggested')::numeric, x->>'why');
        applied := applied + 1;
      exception when others then
        insert into analytics.price_autopilot_log (tenant_id, run_id, item_id, item_name, status, old_price, new_price, suggested, why, hold_reason)
        values (p_tenant, run, (x->>'item_id')::uuid, x->>'name', 'held', (x->>'old_price')::numeric, (x->>'new_price')::numeric, (x->>'suggested')::numeric, x->>'why', left('Not applied: ' || sqlerrm, 300));
        held := held + 1;
      end;
    else
      insert into analytics.price_autopilot_log (tenant_id, run_id, item_id, item_name, status, old_price, new_price, suggested, why, hold_reason)
      values (p_tenant, run, (x->>'item_id')::uuid, x->>'name', case when x->>'hold_reason' is null then 'would_apply' else 'held' end,
              (x->>'old_price')::numeric, (x->>'new_price')::numeric, (x->>'suggested')::numeric, x->>'why', x->>'hold_reason');
      held := held + case when x->>'hold_reason' is null then 0 else 1 end;
    end if;
  end loop;

  if applied > 0 then
    select string_agg(g.item_name || ': ' || g.old_price || ' to ' || g.new_price, E'\n' order by g.item_name) into lines
      from analytics.price_autopilot_log g where g.run_id = run and g.status = 'applied';
    insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
    select p_tenant, m.user_id, 'Price autopilot changed ' || applied || case when applied = 1 then ' price' else ' prices' end,
           left(lines || E'\n\nEach one can be undone in one tap.', 2000), '/dashboard/analytics/pricing#autopilot',
           'price-autopilot:' || run, 'agents'
      from public.tenant_members m where m.tenant_id = p_tenant and m.role = 'owner'
    on conflict do nothing;
  end if;
  return jsonb_build_object('ran', true, 'run_id', run, 'mode', l.mode, 'applied', applied, 'held', held);
end $$;

-- Owner sets the leash. Turning autopilot on makes the caller the person it acts as.
create or replace function analytics.price_leash_set(p_tenant uuid, p_mode text, p_max_step_pct numeric, p_cooldown_days int, p_max_items int)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
begin
  if coalesce(access.base_role(p_tenant, (select auth.uid())), '') <> 'owner' then
    raise exception 'Only an owner can put prices on autopilot' using errcode = '42501';
  end if;
  if p_mode not in ('off', 'suggest', 'auto') then raise exception 'Choose off, suggest or auto' using errcode = '22023'; end if;
  if p_max_step_pct not between 1 and 15 then raise exception 'One step can be 1%% to 15%%' using errcode = '22023'; end if;
  if p_cooldown_days not between 30 and 365 then raise exception 'Rest between changes can be 30 to 365 days' using errcode = '22023'; end if;
  if p_max_items not between 1 and 100 then raise exception 'Items a morning can be 1 to 100' using errcode = '22023'; end if;
  insert into analytics.price_leash (tenant_id, mode, max_step_pct, cooldown_days, max_items, set_by, set_at)
  values (p_tenant, p_mode, p_max_step_pct, p_cooldown_days, p_max_items, (select auth.uid()), now())
  on conflict (tenant_id) do update set mode = excluded.mode, max_step_pct = excluded.max_step_pct,
    cooldown_days = excluded.cooldown_days, max_items = excluded.max_items, set_by = excluded.set_by, set_at = now();
  return analytics.price_autopilot_view(p_tenant);
end $$;

-- Owner/admin: undo one change, only while the price is still what autopilot set
create or replace function analytics.price_autopilot_undo(p_tenant uuid, p_log uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare g analytics.price_autopilot_log; now_price numeric;
begin
  select * into g from analytics.price_autopilot_log where id = p_log and tenant_id = p_tenant for update;
  if not found then raise exception 'Not found' using errcode = 'P0002'; end if;
  if g.status <> 'applied' then raise exception 'Only an applied change can be undone' using errcode = '22023'; end if;
  select price into now_price from inventory.items where id = g.item_id and tenant_id = p_tenant;
  if now_price is distinct from g.new_price then
    raise exception 'The price has changed since (now %), so it was left as it is', now_price using errcode = '22023';
  end if;
  perform analytics.price_apply(p_tenant, g.item_id, g.old_price, 'Undo of price autopilot');   -- checks owner/admin
  update analytics.price_autopilot_log set status = 'undone', undone_at = now(), undone_by = (select auth.uid()) where id = g.id;
  return jsonb_build_object('item', g.item_name, 'price', g.old_price);
end $$;

-- Screen: leash, today's plan, and the last 60 days of what it did
create or replace function analytics.price_autopilot_view(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r text := access.base_role(p_tenant, (select auth.uid())); l analytics.price_leash;
begin
  if coalesce(r, '') not in ('owner', 'admin') then
    raise exception 'Only the owner and admins can see price autopilot' using errcode = '42501';
  end if;
  select * into l from analytics.price_leash where tenant_id = p_tenant;
  return jsonb_build_object(
    'is_owner', r = 'owner',
    'leash', jsonb_build_object('mode', coalesce(l.mode, 'off'), 'max_step_pct', coalesce(l.max_step_pct, 5),
               'cooldown_days', coalesce(l.cooldown_days, 90), 'max_items', coalesce(l.max_items, 10),
               'set_at', l.set_at, 'set_by', (select coalesce(u.raw_user_meta_data->>'full_name', u.email) from auth.users u where u.id = l.set_by)),
    'plan', analytics.price_autopilot_plan(p_tenant),
    'log', coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'at', g.created_at, 'item', g.item_name, 'status', g.status,
               'old_price', g.old_price, 'new_price', g.new_price, 'why', g.why, 'hold_reason', g.hold_reason, 'undone_at', g.undone_at)
               order by g.created_at desc)
             from (select * from analytics.price_autopilot_log x where x.tenant_id = p_tenant and x.status in ('applied', 'undone')
                     and x.created_at > now() - interval '60 days' order by x.created_at desc limit 100) g), '[]'::jsonb));
end $$;

-- Every morning: each company with autopilot on suggest or auto
create or replace function analytics.price_autopilot_cron()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; n int := 0;
begin
  for t in select tenant_id from analytics.price_leash where mode <> 'off' loop
    begin
      perform analytics.price_autopilot_run(t);
      n := n + 1;
    exception when others then
      raise warning 'price autopilot % failed: %', t, sqlerrm;
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.price_autopilot_plan(uuid), analytics.price_autopilot_run(uuid), analytics.price_autopilot_cron() from public, anon, authenticated;
revoke all on function analytics.price_leash_set(uuid, text, numeric, int, int), analytics.price_autopilot_undo(uuid, uuid), analytics.price_autopilot_view(uuid) from public, anon;
grant execute on function analytics.price_leash_set(uuid, text, numeric, int, int), analytics.price_autopilot_undo(uuid, uuid), analytics.price_autopilot_view(uuid) to authenticated;

select cron.schedule('price-autopilot-daily', '30 6 * * *', 'select analytics.price_autopilot_cron()')
 where not exists (select 1 from cron.job where jobname = 'price-autopilot-daily');
