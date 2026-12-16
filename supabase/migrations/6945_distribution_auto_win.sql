-- 6945 Close the money loop: when a company a distributor brought in moves from the free
-- plan to paid, its open distribution deal is marked won (commission then accrues on the
-- next autopilot run) and the distributor counts as active. Never blocks a plan change.

create or replace function distribution._win_on_paid() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.plan = 'free' or (tg_op = 'UPDATE' and old.plan is not distinct from new.plan) then return new; end if;
  begin
    with won as (
      update distribution.deals set stage = 'won', stage_changed_at = now(), closed_at = now()
      where tenant_id = new.tenant_id and stage not in ('won','lost')
      returning id, distributor_id, lead_id
    ), l as (
      update distribution.leads set status = 'won' where id in (select lead_id from won where lead_id is not null)
    ), d as (
      update distribution.distributors set last_activity_at = now() where id in (select distributor_id from won)
    )
    insert into distribution.autopilot_log (action, subject_id, detail)
    select 'deal_won_on_payment', id, jsonb_build_object('tenant', new.tenant_id, 'plan', new.plan) from won;
  exception when others then
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('auto_win_error', new.tenant_id, jsonb_build_object('error', sqlerrm));
  end;
  return new;
end $$;

drop trigger if exists distribution_win_on_paid on sysadmin.tenant_plans;
create trigger distribution_win_on_paid after insert or update of plan on sysadmin.tenant_plans
  for each row execute function distribution._win_on_paid();
