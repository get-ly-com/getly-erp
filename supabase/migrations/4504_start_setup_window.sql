-- 4504: let a brand-new company finish its setup before its owner has set up two-step sign-in.
--   New companies require two-step sign-in for owners from the first second, so the three setup steps at the
--   end of /start (country pack, trade template, company profile) were refused and the company was left
--   without its currency, accounts and profile.
--   core.start_setup runs exactly those three steps for the company's owner, only in the first 30 minutes
--   after the company was created. Inside its own transaction it lifts the company's two-step rule, runs the
--   steps and puts the rule back before returning, so no other request ever sees the rule lifted.
--   Everything else (every screen, every other function) still asks for two-step sign-in as before.
-- Undo: supabase/rollback/4504_start_setup_window_down.sql

create or replace function core.start_setup(p_tenant uuid, p_country text, p_trade text, p_profile jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  v_created timestamptz;
  v_enforced boolean;
  v_out jsonb := '{}';
begin
  if auth.uid() is null then raise exception 'Not found'; end if;
  if not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid() and role = 'owner') then
    raise exception 'Not found';
  end if;
  select created_at into v_created from public.tenants where id = p_tenant;
  if v_created is null or v_created < now() - interval '30 minutes' then
    raise exception 'Setup has closed for this company. Finish it on Setup > Company';
  end if;
  if p_profile is not null and (jsonb_typeof(p_profile) <> 'object' or length(p_profile::text) > 20000) then
    raise exception 'The company details are not valid';
  end if;

  -- lift the two-step rule for this transaction only (row locked, restored below before anything commits)
  select mfa_enforced into v_enforced from access.policy where tenant_id = p_tenant for update;
  if v_enforced then update access.policy set mfa_enforced = false where tenant_id = p_tenant; end if;

  if nullif(btrim(coalesce(p_country, '')), '') is not null then
    begin
      perform accounting.install_country_pack(p_tenant, p_country);
      v_out := v_out || '{"country": "ok"}';
    exception when others then v_out := v_out || jsonb_build_object('country', sqlerrm);
    end;
  end if;
  if nullif(btrim(coalesce(p_trade, '')), '') is not null then
    begin
      perform accounting.install_industry_template(p_tenant, p_trade);
      v_out := v_out || '{"trade": "ok"}';
    exception when others then v_out := v_out || jsonb_build_object('trade', sqlerrm);
    end;
  end if;
  if p_profile is not null then
    begin
      perform accounting.save_company_profile(p_tenant, p_profile);
      v_out := v_out || '{"profile": "ok"}';
    exception when others then v_out := v_out || jsonb_build_object('profile', sqlerrm);
    end;
  end if;

  if v_enforced then update access.policy set mfa_enforced = true where tenant_id = p_tenant; end if;
  return v_out;
end;
$$;

revoke all on function core.start_setup(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function core.start_setup(uuid, text, text, jsonb) to authenticated;
