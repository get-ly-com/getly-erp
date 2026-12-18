-- 8610: Step 2 of docs/IDENTITY-SSO-SCIM-SIGNIN-RULES-PLAN.md.
-- SCIM itself already exists (migration 922f). Gap: when Okta/Entra switches off someone who is an
-- admin here, remove_member refuses (only the owner can remove an admin) unless the token was made by
-- the owner, so a departed admin kept full admin rights. Now their admin rights go at once (down to
-- viewer), the owner gets a bell alert to finish removing them, and the sync screen says so.
-- The owner is still never touched. Tokens made by the owner remove admins fully, as before.

create or replace function core.scim_sync(p_id uuid)
 returns text
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare u core.scim_users; v_member uuid; v_member_role text; v_invite uuid; r record; v_actor_role text;
begin
  select * into u from core.scim_users where id = p_id;
  select tm.user_id, tm.role into v_member, v_member_role from public.tenant_members tm join auth.users au on au.id = tm.user_id
    where tm.tenant_id = u.tenant_id and lower(au.email) = u.user_name limit 1;
  if u.active then
    if v_member is not null then
      update core.scim_users set user_id = v_member, last_error = null where id = p_id;
      return 'member';
    end if;
    select id into v_invite from public.tenant_invites where tenant_id = u.tenant_id and email = u.user_name and accepted_at is null and expires_at > now()
      order by created_at desc limit 1;
    if v_invite is null then
      v_invite := public.invite_member(u.tenant_id, u.user_name, u.role);
    end if;
    update core.scim_users set invite_id = v_invite, last_error = null where id = p_id;
    return 'invited';
  end if;

  for r in select id from public.tenant_invites where tenant_id = u.tenant_id and email = u.user_name and accepted_at is null loop
    perform public.revoke_invite(u.tenant_id, r.id);
  end loop;

  if v_member is not null then
    v_actor_role := access.base_role(u.tenant_id, (select auth.uid()));
    if v_member_role = 'admin' and coalesce(v_actor_role, '') <> 'owner' then
      update public.tenant_members set role = 'viewer' where tenant_id = u.tenant_id and user_id = v_member;
      insert into public.tenant_member_lifecycle_events (tenant_id, user_id, event_type, old_role, new_role, performed_by)
        values (u.tenant_id, v_member, 'role_changed', 'admin', 'viewer', (select auth.uid()));
      insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
        select u.tenant_id, m.user_id, left('Finish removing ' || u.user_name, 200),
               'Your identity provider switched off this admin. Their admin rights were removed straight away; only you can remove them from the company.',
               '/dashboard/setup/provisioning', 'scim-admin-left:' || u.id
          from public.tenant_members m where m.tenant_id = u.tenant_id and m.role = 'owner'
        on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
      update core.scim_users set invite_id = null,
        last_error = 'Was an admin: admin rights removed. The owner must finish removing them.' where id = p_id;
      return 'demoted';
    end if;
    perform public.remove_member(u.tenant_id, v_member);
  end if;

  update core.scim_users set invite_id = null, last_error = null where id = p_id;
  return 'removed';
end $function$;
