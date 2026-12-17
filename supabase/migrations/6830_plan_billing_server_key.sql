-- 6830: let the integration-service's billing key (SERVER_KEY_BILLING) call the plan billing
-- functions through public.svc_call. Railway services have no service-role key (migration 3214).
insert into sysadmin.server_key_functions (service, fn)
select 'billing', f from unnest(array[
  'integrations.plan_billing_info', 'integrations.plan_billing_set_customer', 'integrations.plan_billing_set_card',
  'integrations.plan_billing_due', 'integrations.plan_billing_record', 'integrations.plan_billing_lapse'
]) f
where not exists (select 1 from sysadmin.server_key_functions k where k.service = 'billing' and k.fn = f);
