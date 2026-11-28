-- 1609 Team roster: when each person joined, who invited them, when they last signed in,
-- and invites that lapsed without being used (so they can be sent again).
-- Read-only. No new tables. Owners and admins only (accounting.require_manager, same as invite_member).
-- An inviter's email is shown only while that inviter is still in the company.

create or replace function public.team_roster(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  me_role text := accounting.require_manager(p_tenant);
begin
  return jsonb_build_object(
    'members', coalesce((
      select jsonb_agg(jsonb_build_object(
          'user_id', m.user_id,
          'joined_at', m.created_at,
          'last_sign_in', u.last_sign_in_at,
          'invited_by', (
            select iu.email from public.tenant_invites i
              join public.tenant_members im on im.tenant_id = p_tenant and im.user_id = i.invited_by
              join auth.users iu on iu.id = i.invited_by
            where i.tenant_id = p_tenant and i.email = lower(u.email) and i.accepted_at is not null
            order by i.accepted_at desc limit 1))
        order by m.created_at)
      from public.tenant_members m join auth.users u on u.id = m.user_id
      where m.tenant_id = p_tenant), '[]'::jsonb),
    'lapsed', coalesce((
      select jsonb_agg(jsonb_build_object(
          'email', l.email, 'role', l.role, 'expired_at', l.expires_at,
          'invited_by', (select iu.email from public.tenant_members im join auth.users iu on iu.id = im.user_id
                         where im.tenant_id = p_tenant and im.user_id = l.invited_by),
          'can_resend', l.role <> 'admin' or me_role = 'owner')
        order by l.expires_at desc)
      -- One open invite per email (idx_invites_pending), so a lapsed row here has no newer pending one.
      from public.tenant_invites l
      where l.tenant_id = p_tenant and l.accepted_at is null
        and l.expires_at <= now() and l.expires_at > now() - interval '60 days'
        and not exists (select 1 from public.tenant_members m join auth.users u on u.id = m.user_id
                          where m.tenant_id = p_tenant and lower(u.email) = l.email)), '[]'::jsonb));
end;
$$;

revoke all on function public.team_roster(uuid) from public, anon;
grant execute on function public.team_roster(uuid) to authenticated;

notify pgrst, 'reload schema';
