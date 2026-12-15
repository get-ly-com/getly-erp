-- 8430 Permission audit.
--
-- Every change to who can do what, searchable, with a plain risk level and the reason for it. The access brain
-- (supabase-migration-127) already writes an append-only log (access.events) from every access_* function; the
-- Access page shows only the last 100 lines. This reads the same log over any window and scores each change by rules:
--
--   high    someone changed their own access (target = the person who made the change); break-glass opened;
--           access frozen; an "allow" exception on a sensitive permission
--   medium  a role given with no end date; an "allow" exception on anything else; security policy or
--           segregation-of-duties rules changed; a change made outside 07:00-20:00 (company server time)
--   low     everything else (removals, denials, requests, closures)
--
-- Read only. No new tables. Owners and admins only (access.require_manager). No AI.

create or replace function public.access_audit(p_tenant uuid, p_days int default 90, p_kind text default null,
                                               p_limit int default 1000)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_rows jsonb; v_days int := least(greatest(coalesce(p_days, 90), 1), 730);
begin
  perform access.require_manager(p_tenant);
  with e as (
    select ev.id, ev.kind, ev.perm_key, ev.detail, ev.created_at, ev.user_id, ev.target_user,
           u.email actor, ut.email target,
           coalesce(p.sensitive, false) sensitive,
           extract(hour from ev.created_at)::int hr
      from access.events ev
      left join auth.users u on u.id = ev.user_id
      left join auth.users ut on ut.id = ev.target_user
      left join access.permissions p on p.key = ev.perm_key
     where ev.tenant_id = p_tenant
       and ev.created_at > now() - make_interval(days => v_days)
       and ev.kind not in ('denied', 'export')
       and (p_kind is null or ev.kind = p_kind)
     order by ev.created_at desc
     limit least(greatest(coalesce(p_limit, 1000), 1), 5000)),
  s as (
    select e.*,
      case
        when e.target_user is not null and e.target_user = e.user_id and e.kind in ('role_assigned', 'override', 'delegated')
          then array['high', 'This person changed their own access.']
        when e.kind = 'break_glass' then array['high', 'Emergency full access was opened.']
        when e.kind = 'frozen' then array['high', 'All access changes were frozen.']
        when e.kind = 'override' and e.detail ->> 'effect' = 'allow' and e.sensitive
          then array['high', 'An exception allows a sensitive permission.']
        when e.kind = 'role_assigned' and coalesce(e.detail ->> 'until', '') = ''
          then array['medium', 'A role was given with no end date.']
        when e.kind = 'override' and e.detail ->> 'effect' = 'allow'
          then array['medium', 'An exception allows something the role does not.']
        when e.kind in ('policy_saved', 'sod_saved', 'role_saved', 'role_deleted')
          then array['medium', 'A rule that affects many people changed.']
        when e.hr < 7 or e.hr >= 20 then array['medium', 'Made outside normal working hours.']
        else array['low', 'Routine change.']
      end r
      from e)
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', s.id, 'kind', s.kind, 'key', s.perm_key, 'actor', s.actor, 'target', s.target, 'detail', s.detail,
           'at', s.created_at, 'risk', s.r[1], 'why', s.r[2]) order by s.created_at desc), '[]'::jsonb)
    into v_rows from s;
  return jsonb_build_object(
    'days', v_days,
    'events', v_rows,
    'high', (select count(*) from jsonb_array_elements(v_rows) x where x ->> 'risk' = 'high'),
    'medium', (select count(*) from jsonb_array_elements(v_rows) x where x ->> 'risk' = 'medium'),
    'kinds', (select coalesce(jsonb_agg(distinct ev.kind), '[]'::jsonb) from access.events ev
               where ev.tenant_id = p_tenant and ev.kind not in ('denied', 'export')));
end $$;

revoke all on function public.access_audit(uuid, int, text, int) from public, anon;
grant execute on function public.access_audit(uuid, int, text, int) to authenticated;
