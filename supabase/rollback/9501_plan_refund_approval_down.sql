-- Undo 9501: first the app, then the integration-service, then this. It stops while any refund waits, because the older service
-- does not remember which ones Stripe holds for approval.
do $$ begin
  if exists (select 1 from sysadmin.plan_refunds where status = 'waiting') then raise exception '9501 undo: a refund is still waiting. Approve or deny it in Stripe first.'; end if;
end $$;
delete from sysadmin.server_key_functions where service = 'billing' and fn = 'integrations.plan_refund_approval';
drop function integrations.plan_refund_approval(uuid, text, text);
create or replace function integrations.plan_refunds_due() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'tenant_id', r.tenant_id, 'invoice', r.invoice, 'amount_cents', r.amount_cents, 'currency', r.currency,
      'status', r.status, 'stripe_refund', r.stripe_refund) order by r.created_at), '[]'::jsonb)
    from sysadmin.plan_refunds r where r.status = 'waiting' or (r.status = 'sent' and coalesce(r.checked_at, '-infinity') < now() - interval '1 hour')
      or (r.status = 'done' and r.done_at > now() - interval '30 days' and r.checked_at < now() - interval '1 day');
$$;

create or replace function public.platform_plan_payments(p_env text default 'live') returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform sysadmin.require_admin();
  perform platform.cc_check_env(p_env);
  return jsonb_build_object(
    'companies', coalesce((select jsonb_agg(jsonb_build_object('tenant_id', s.tenant_id, 'company', t.name, 'status', s.status, 'amount_cents', s.amount_cents, 'currency', s.currency,
        'paid_through', s.paid_through, 'credit_cents', greatest(sysadmin.plan_credit_left(s.tenant_id, s.currency), 0), 'next', sysadmin.plan_next(s.tenant_id, sysadmin.plan_open_invoice(s.tenant_id)) - 'code_use',
        'code', (select k.code from sysadmin.plan_code_uses u join sysadmin.plan_codes k on k.id = u.code_id where u.tenant_id = s.tenant_id and u.ended_at is null and (u.payments_left is null or u.payments_left > 0)),
        'payments_left', (select u.payments_left from sysadmin.plan_code_uses u where u.tenant_id = s.tenant_id and u.ended_at is null and u.payments_left > 0)) order by t.name)
      from sysadmin.plan_subscriptions s join public.tenants t on t.id = s.tenant_id where s.amount_cents is not null and platform.env_of(s.tenant_id) = p_env), '[]'::jsonb),
    'charges', coalesce((select jsonb_agg(x.j order by x.created_at desc) from (
      select c.created_at, sysadmin.plan_charge_lines(c) - 'code_use' || jsonb_build_object('invoice', c.invoice, 'tenant_id', c.tenant_id, 'company', t.name, 'status', c.status, 'error', c.error,
          'at', coalesce(c.paid_at, c.updated_at),
          'refundable_cents', case when c.status = 'paid' then greatest(coalesce(c.total_cents, 0) - coalesce((select sum(r.amount_cents) from sysadmin.plan_refunds r where r.invoice = c.invoice and r.status <> 'failed'), 0), 0) else 0 end,
          'refunds', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'amount_cents', r.amount_cents, 'status', r.status, 'reason', r.reason, 'error', r.error, 'stopped_plan', r.stopped_plan,
              'by', (select u.email from auth.users u where u.id = r.created_by), 'at', r.created_at) order by r.created_at) from sysadmin.plan_refunds r where r.invoice = c.invoice), '[]'::jsonb)) as j
        from sysadmin.plan_charges c join public.tenants t on t.id = c.tenant_id where c.status <> 'void' and platform.env_of(c.tenant_id) = p_env order by c.created_at desc limit 200) x), '[]'::jsonb),
    'credits', coalesce((select jsonb_agg(x.j order by x.id desc) from (
      select c.id, jsonb_build_object('id', c.id, 'company', t.name, 'amount_cents', c.amount_cents, 'currency', c.currency, 'kind', c.kind, 'reason', c.reason,
          'by', (select u.email from auth.users u where u.id = c.created_by), 'at', c.created_at) as j
        from sysadmin.plan_credits c join public.tenants t on t.id = c.tenant_id where platform.env_of(c.tenant_id) = p_env order by c.id desc limit 100) x), '[]'::jsonb));
end $$;

alter table sysadmin.plan_refunds drop column approval, drop column approval_url;
