-- 1605: "Did the reminder wording work?" on the Templates page.
-- Reads the company's own sent invoice reminders (accounting.reminder_log) and its own
-- payments, and shows per reminder step how many invoices got a payment within 7 and 30 days.
-- Splits the numbers at the date the company last saved its own reminder wording
-- (core.tenant_templates accounting/email/reminder_*), so a manager can see whether the
-- change helped. Plain counts only: no predictions, no other companies' data.
-- Read-only function; no new tables.

create or replace function core.reminder_results(p_tenant uuid, p_days int default 180)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  v_days int := least(greatest(coalesce(p_days, 180), 30), 730);
  v_changed timestamptz;
  v_steps jsonb;
begin
  perform accounting.require_member(p_tenant);

  select max(updated_at) into v_changed from core.tenant_templates
   where tenant_id = p_tenant and module_key = 'accounting' and kind = 'email' and key like 'reminder%';

  with sent as (
    select l.step, l.step_label, l.sent_at,
           (v_changed is not null and l.sent_at >= v_changed) as since,
           (select min(p.payment_date) from accounting.payments p
             where p.tenant_id = p_tenant and p.invoice_id = l.invoice_id
               and p.voided_at is null and p.payment_date >= l.sent_at::date) as paid_on
      from accounting.reminder_log l
     where l.tenant_id = p_tenant and l.status = 'sent' and l.sent_at is not null
       and l.sent_at >= now() - make_interval(days => v_days)
  ), per as (
    select step, max(step_label) as label, since,
           count(*) as sent,
           count(*) filter (where paid_on is not null and paid_on - sent_at::date <= 7) as paid_7,
           count(*) filter (where paid_on is not null and paid_on - sent_at::date <= 30) as paid_30
      from sent group by step, since
  )
  select coalesce(jsonb_agg(x order by x.sort, x.step), '[]') into v_steps from (
    select step,
           max(label) as label,
           case when step = 'before' then -1 when step = 'due' then 0
                when step ~ '^after:[0-9]+$' then split_part(step, ':', 2)::int else 9999 end as sort,
           jsonb_build_object('sent', coalesce(sum(sent) filter (where since), 0),
                              'paid_7', coalesce(sum(paid_7) filter (where since), 0),
                              'paid_30', coalesce(sum(paid_30) filter (where since), 0)) as since,
           jsonb_build_object('sent', coalesce(sum(sent) filter (where not since), 0),
                              'paid_7', coalesce(sum(paid_7) filter (where not since), 0),
                              'paid_30', coalesce(sum(paid_30) filter (where not since), 0)) as before
      from per group by step
  ) x;

  return jsonb_build_object('days', v_days, 'changed_at', v_changed, 'steps', v_steps);
end $$;

revoke all on function core.reminder_results(uuid, int) from public, anon;
grant execute on function core.reminder_results(uuid, int) to authenticated;

notify pgrst, 'reload schema';
