-- 6831: plan_billing_record no longer writes sysadmin.audit. That log needs a platform admin
-- (admin_id not null), and the billing service calls this with no signed-in user, so every
-- "paid" or "failed" record failed and rolled back: Stripe charged but the plan stayed free.
-- sysadmin.plan_charges already records each invoice and its result.
-- Rollback: re-apply plan_billing_record from 6829 (which would bring the bug back).

create or replace function integrations.plan_billing_record(p_tenant uuid, p_status text, p_invoice text, p_url text, p_error text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s sysadmin.plan_subscriptions%rowtype; v_done text;
begin
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant for update;
  if not found then raise exception 'No subscription for this company'; end if;
  if p_invoice is not null then
    select status into v_done from sysadmin.plan_charges where invoice = p_invoice;
    if v_done is not null and exists (select 1 from sysadmin.plan_charges where invoice = p_invoice and tenant_id <> p_tenant) then
      raise exception 'That invoice belongs to another company';
    end if;
  end if;

  if p_status = 'pending' then
    if p_invoice is null then raise exception 'An invoice is needed'; end if;
    insert into sysadmin.plan_charges (invoice, tenant_id, status) values (p_invoice, p_tenant, 'pending')
    on conflict (invoice) do nothing;
    update sysadmin.plan_subscriptions set last_invoice = p_invoice, last_invoice_url = coalesce(p_url, last_invoice_url), updated_at = now()
     where tenant_id = p_tenant;
  elsif p_status = 'paid' then
    if p_invoice is null then raise exception 'An invoice is needed'; end if;
    if v_done = 'paid' then
      null;  -- already credited: never a second month for one payment
    else
      insert into sysadmin.plan_charges (invoice, tenant_id, status) values (p_invoice, p_tenant, 'paid')
      on conflict (invoice) do update set status = 'paid', error = null, updated_at = now();
      update sysadmin.plan_subscriptions
         set status = 'active', failed_count = 0, last_error = null, last_charged_at = now(),
             last_invoice = p_invoice, last_invoice_url = coalesce(p_url, last_invoice_url),
             paid_through = greatest(coalesce(paid_through, now()), now()) + interval '1 month', updated_at = now()
       where tenant_id = p_tenant;
      insert into sysadmin.tenant_plans (tenant_id, plan, reason, set_by, set_at)
      values (p_tenant, 'paid', 'card subscription', null, now())
      on conflict (tenant_id) do update set plan = 'paid', reason = 'card subscription', set_by = null, set_at = now();
    end if;
  elsif p_status = 'failed' then
    if v_done = 'paid' then
      null;  -- that invoice was paid after all
    else
      if p_invoice is not null then
        insert into sysadmin.plan_charges (invoice, tenant_id, status, error) values (p_invoice, p_tenant, 'failed', left(p_error, 300))
        on conflict (invoice) do update set status = 'failed', error = excluded.error, updated_at = now();
      end if;
      update sysadmin.plan_subscriptions
         set status = case when s.status in ('active', 'past_due') then 'past_due' else s.status end,
             failed_count = failed_count + 1, last_error = left(coalesce(p_error, 'The card was declined'), 300),
             last_charged_at = now(), last_invoice = coalesce(p_invoice, last_invoice), last_invoice_url = coalesce(p_url, last_invoice_url),
             updated_at = now()
       where tenant_id = p_tenant;
    end if;
  else
    raise exception 'Unknown charge status %', p_status;
  end if;
  select * into s from sysadmin.plan_subscriptions where tenant_id = p_tenant;
  return jsonb_build_object('status', s.status, 'paid_through', s.paid_through, 'plan', sysadmin.tenant_plan(p_tenant), 'last_invoice', s.last_invoice);
end;
$$;
