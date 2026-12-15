-- 6700 Idle user seats.
--
-- Who has access to the company but has not used it? For every member of the company this finds the last time the person
-- signed in (auth.users.last_sign_in_at, the same value the Team page already shows from team_roster 1609) and the last
-- time they changed anything in this company (accounting.audit_log, which every audited table writes to with the user id).
-- The later of the two is "last seen". A member with neither is measured from the day they joined (tenant_members.created_at).
--
-- A member is idle when last seen is 30 or more days ago (the card can ask for 14 to 365 days). Rules, no AI:
--   owner                                    keep    (the owner always keeps access)
--   idle for twice the limit, or never used  remove  (60+ days by default, or never signed in or did anything)
--   idle, but under twice the limit          keep    (a month away can be leave, so check first)
-- can_remove is false for an admin looking at another admin, because only the owner can manage admins (same rule as the Team page).
-- Read only: no new tables, nothing is removed by this. Removing is still done by hand on the Team page. Owners and admins only.
-- Sign-in is account-wide, so someone who only uses another company still shows as seen here; that errs on the side of keep.

-- One row per member with the idle days and the suggestion
create or replace function analytics.iul_build(p_tenant uuid, p_days int, p_viewer_role text, p_viewer uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 30), 14), 365);
  v_now timestamptz := now();
  v_rows jsonb;
  v_idle int; v_remove int; v_keep int; v_total int;
  v_sentence text;
begin
  select coalesce(jsonb_agg(to_jsonb(x) order by x.idle_days desc, x.email), '[]'::jsonb),
         count(*), count(*) filter (where x.suggestion = 'remove'), count(*) filter (where x.suggestion = 'keep')
    into v_rows, v_idle, v_remove, v_keep
  from (
    select b.user_id, b.email, b.role, b.joined_at, b.last_sign_in, b.last_activity_at,
           b.last_seen, (b.last_seen is null) as never_active, b.idle_days,
           case when b.role = 'owner' then 'keep'
                when b.last_seen is null or b.idle_days >= 2 * v_days then 'remove'
                else 'keep' end as suggestion,
           case when b.role = 'owner' then 'The owner always keeps access.'
                when b.last_seen is null then 'Has never signed in or changed anything since joining ' || b.idle_days || ' days ago.'
                when b.idle_days >= 2 * v_days then 'Nothing for ' || b.idle_days || ' days (last seen ' || to_char(b.last_seen, 'DD Mon YYYY') || ').'
                else 'Quiet for ' || b.idle_days || ' days (last seen ' || to_char(b.last_seen, 'DD Mon YYYY') || '). Could be leave, so check before removing.' end as reason,
           (b.role <> 'owner' and (b.role <> 'admin' or p_viewer_role = 'owner')) as can_remove
    from (
      select m.user_id, u.email::text as email, m.role, m.created_at as joined_at, u.last_sign_in_at as last_sign_in,
             a.last_at as last_activity_at,
             greatest(u.last_sign_in_at, a.last_at) as last_seen,
             floor(extract(epoch from (v_now - coalesce(greatest(u.last_sign_in_at, a.last_at), m.created_at at time zone 'UTC'))) / 86400)::int as idle_days
      from public.tenant_members m
      join auth.users u on u.id = m.user_id
      left join lateral (
        select max(l.created_at at time zone 'UTC') as last_at
          from accounting.audit_log l where l.tenant_id = p_tenant and l.user_id = m.user_id) a on true
      where m.tenant_id = p_tenant and m.user_id <> p_viewer
    ) b
    where b.idle_days >= v_days
  ) x;

  select count(*) into v_total from public.tenant_members where tenant_id = p_tenant;

  v_sentence := case
    when v_idle = 0 then format('Everyone has been active in the last %s days.', v_days)
    else format('%s of %s people have not signed in or changed anything for %s days or more: %s to remove, %s to keep.',
                v_idle, v_total, v_days, v_remove, v_keep) end;

  return jsonb_build_object('days', v_days, 'today', current_date, 'members_total', v_total,
    'idle_count', v_idle, 'remove_count', v_remove, 'keep_count', v_keep,
    'members', v_rows, 'sentence', v_sentence);
end $$;

-- What the card calls
create or replace function analytics.idle_user_seats(p_tenant uuid, p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_role text;
begin
  v_role := accounting.require_manager(p_tenant);
  return analytics.iul_build(p_tenant, p_days, v_role, (select auth.uid()));
end $$;

-- Daily: tell owners and admins once a month if anyone is worth removing (viewer = nobody, so the caller is not left out)
create or replace function analytics.iul_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; g jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM');
begin
  for t in
    select m.tenant_id from public.tenant_members m group by m.tenant_id having count(*) > 1
  loop
    begin
      g := analytics.iul_build(t.tenant_id, 30, 'owner', '00000000-0000-0000-0000-000000000000'::uuid);
      if (g->>'remove_count')::int > 0 then
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id,
               case when (g->>'remove_count')::int = 1 then '1 person has an unused seat' else (g->>'remove_count') || ' people have unused seats' end,
               g->>'sentence', '/dashboard/team#idle-seats', 'iul:idle:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role in ('owner', 'admin')
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.iul_build(uuid, int, text, uuid), analytics.iul_notify_all() from public, anon, authenticated;
revoke all on function analytics.idle_user_seats(uuid, int) from public, anon;
grant execute on function analytics.idle_user_seats(uuid, int) to authenticated;

select cron.schedule('iul-idle-user-seats-daily', '0 12 * * *', 'select analytics.iul_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'iul-idle-user-seats-daily');
