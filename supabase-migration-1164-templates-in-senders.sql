-- 1164: companies' saved templates (core.tenant_templates) drive the real senders.
-- Nothing changes for a company until it saves its own version on the Templates page.
--   Invoice reminders   accounting/email/reminder_1 (before + on due), reminder_2 (overdue), reminder_final (21+ days)
--                       overdue ones only when the company has not set its own follow-up levels
--   Booking emails      scheduler/email/reminder (appointment), scheduler/email/recall
--   HR checklists       saving hr/checklist/onboarding or leaver adds/updates it in HR's checklist list

-- A company's saved copy, or null
create or replace function core.saved_template(p_tenant uuid, p_module text, p_kind text, p_key text)
returns jsonb language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('title', title, 'body', body) from core.tenant_templates
   where tenant_id = p_tenant and module_key = p_module and kind = p_kind and key = p_key
$$;
revoke all on function core.saved_template(uuid, text, text, text) from public, anon, authenticated;

-- Replace {key} with values; unknown placeholders are left for the reader to see
create or replace function core.tpl_render(p_text text, p_vars jsonb)
returns text language plpgsql immutable set search_path to '' as $$
declare r text := coalesce(p_text, ''); k text; v text;
begin
  for k, v in select key, value from jsonb_each_text(p_vars) loop
    r := replace(r, '{' || k || '}', coalesce(v, ''));
  end loop;
  return r;
end $$;
revoke all on function core.tpl_render(text, jsonb) from public, anon, authenticated;

-- ---------- Invoice reminders ----------
do $$ begin
  if not exists (select 1 from pg_proc where proname = 'reminder_text_builtin' and pronamespace = 'accounting'::regnamespace) then
    alter function accounting.reminder_text(uuid, text, text, text, text, numeric, text, date, text) rename to reminder_text_builtin;
  end if;
end $$;

create or replace function accounting.reminder_text(p_tenant uuid, p_step text, p_message text, p_customer text, p_number text,
  p_amount numeric, p_currency text, p_due date, p_link text, out subject text, out body text)
language plpgsql stable security definer set search_path to '' as $$
declare b record; k text; t jsonb; days int := greatest(current_date - p_due, 0);
  company text := (select name from public.tenants where id = p_tenant);
  amount text := p_currency || ' ' || to_char(p_amount, 'FM999,999,999,990.00');
  vars jsonb; fee text := '';
begin
  select * into b from accounting.reminder_text_builtin(p_tenant, p_step, p_message, p_customer, p_number, p_amount, p_currency, p_due, p_link);
  subject := b.subject; body := b.body;

  k := case
    when p_step in ('before', 'due') then 'reminder_1'
    when p_step like 'after:%' and not exists (select 1 from accounting.followup_levels where tenant_id = p_tenant)
      then case when coalesce(nullif(split_part(p_step, ':', 2), '')::int, 0) >= 21 then 'reminder_final' else 'reminder_2' end
  end;
  if k is null then return; end if;
  t := core.saved_template(p_tenant, 'accounting', 'email', k);
  if t is null and k = 'reminder_final' then t := core.saved_template(p_tenant, 'accounting', 'email', 'reminder_2'); end if;
  if t is null then return; end if;

  vars := jsonb_build_object('name', coalesce(nullif(btrim(p_customer), ''), 'there'), 'invoice_no', p_number, 'total', amount,
    'amount', amount, 'due_date', to_char(p_due, 'FMDD Mon YYYY'), 'days_overdue', days::text, 'company', company, 'link', coalesce(p_link, ''));
  if p_step like 'after:%' then
    begin fee := coalesce(accounting.late_fee_reminder_line(p_tenant, p_number), ''); exception when others then fee := ''; end;
  end if;
  subject := left(core.tpl_render(coalesce(t->'body'->>'subject', b.subject), vars), 200);
  body := core.tpl_render(coalesce(t->'body'->>'body', ''), vars) || fee
    || case when p_link is not null and position(p_link in coalesce(t->'body'->>'body', '')) = 0
              and position('{link}' in coalesce(t->'body'->>'body', '')) = 0
            then E'\n\nPay online in a minute: ' || p_link else '' end;
  if btrim(body) = '' then subject := b.subject; body := b.body; end if;
end $$;
revoke all on function accounting.reminder_text(uuid, text, text, text, text, numeric, text, date, text) from public, anon, authenticated;

-- ---------- Booking reminder and recall emails ----------
create or replace function scheduler.apply_saved_template() returns trigger
language plpgsql security definer set search_path to '' as $$
declare t jsonb; bk record; zone text; vars jsonb;
begin
  t := core.saved_template(new.tenant_id, 'scheduler', 'email', case new.kind when 'appointment' then 'reminder' when 'recall' then 'recall' end);
  if t is null then return new; end if;
  select b.customer_name, b.starts_at, sv.name service, st.display_name staff, tn.name org,
         case when s.booking_enabled and s.booking_key is not null then accounting.app_url() || '/book/' || s.booking_key end link
    into bk
    from scheduler.bookings b
    join scheduler.services sv on sv.id = b.service_id
    join public.tenants tn on tn.id = b.tenant_id
    left join scheduler.staff st on st.tenant_id = b.tenant_id and st.user_id = b.staff_id
    left join scheduler.settings s on s.tenant_id = b.tenant_id
   where b.id = new.booking_id;
  if not found then return new; end if;
  zone := scheduler.tz(new.tenant_id);
  vars := jsonb_build_object('name', coalesce(nullif(btrim(bk.customer_name), ''), 'there'), 'service', bk.service,
    'staff', coalesce(bk.staff, ''), 'company', bk.org, 'link', coalesce(bk.link, ''),
    'date', to_char(bk.starts_at at time zone zone, 'FMDay FMDD FMMonth YYYY'), 'time', to_char(bk.starts_at at time zone zone, 'HH24:MI'));
  if coalesce(btrim(t->'body'->>'body'), '') <> '' then
    new.subject := left(core.tpl_render(coalesce(t->'body'->>'subject', new.subject), vars), 200);
    new.body := core.tpl_render(t->'body'->>'body', vars);
  end if;
  return new;
end $$;
revoke all on function scheduler.apply_saved_template() from public, anon, authenticated;
drop trigger if exists apply_saved_template on scheduler.reminder_emails;
create trigger apply_saved_template before insert on scheduler.reminder_emails
  for each row execute function scheduler.apply_saved_template();

-- Base templates the scheduler uses (also in scripts/module-templates.py)
insert into core.module_templates(scope, module_key, kind, key, title, body) values
('', 'scheduler', 'email', 'reminder', 'Appointment reminder email', jsonb_build_object('subject', 'Reminder: {service} on {date}',
  'body', E'Dear {name},\n\nThis is a reminder of your {service} on {date} at {time}.\n\nIf you need to change or cancel, please reply to this email.\n\n{company}')),
('', 'scheduler', 'email', 'recall', 'Time to book again', jsonb_build_object('subject', 'Time to book your next {service}',
  'body', E'Dear {name},\n\nIt is time to book your next {service}. Book a time that suits you here: {link}\n\n{company}'))
on conflict (scope, module_key, kind, key) do update set title = excluded.title, body = excluded.body, updated_at = now();

-- ---------- HR checklists ----------
-- Spread items over the usual dates: onboarding from a week before the start to a month after; leaving over the last week.
create or replace function hr.sync_template_checklist(p_tenant uuid, p_key text, p_title text, p_body jsonb)
returns void language plpgsql security definer set search_path to '' as $$
declare v_kind text := case p_key when 'onboarding' then 'onboarding' when 'leaver' then 'offboarding' end;
  v_items jsonb; v_name text := left('From Templates: ' || btrim(p_title), 100); n int;
begin
  if v_kind is null then return; end if;
  n := greatest(jsonb_array_length(coalesce(p_body->'items', '[]')), 1);
  select coalesce(jsonb_agg(jsonb_build_object('title', left(x.t, 200), 'who', 'manager',
      'days', case when v_kind = 'onboarding' then -7 + ((x.i - 1) * 37 / greatest(n - 1, 1)) else -7 + ((x.i - 1) * 7 / greatest(n - 1, 1)) end)
      order by x.i), '[]')
    into v_items
    from jsonb_array_elements_text(coalesce(p_body->'items', '[]')) with ordinality x(t, i)
   where btrim(x.t) <> '';
  -- Never delete: offboardings point at checklist rows. Update the one this feature made, or add it.
  update hr.checklist_templates set name = v_name, items = v_items
   where id = (select id from hr.checklist_templates where tenant_id = p_tenant and kind = v_kind
                 and name like 'From Templates: %' order by created_at limit 1);
  if not found then
    insert into hr.checklist_templates (tenant_id, kind, name, items) values (p_tenant, v_kind, v_name, v_items)
    on conflict (tenant_id, lower(name)) do update set items = excluded.items;
  end if;
end $$;
revoke all on function hr.sync_template_checklist(uuid, text, text, jsonb) from public, anon, authenticated;

create or replace function core.save_template(p_tenant uuid, p_module text, p_kind text, p_key text, p_title text, p_body jsonb)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform accounting.require_manager(p_tenant);
  if not exists (select 1 from core.module_templates where module_key = p_module and kind = p_kind and key = p_key) then
    raise exception 'Unknown template';
  end if;
  insert into core.tenant_templates(tenant_id, module_key, kind, key, title, body, updated_by)
  values (p_tenant, p_module, p_kind, p_key, btrim(p_title), p_body, auth.uid())
  on conflict (tenant_id, module_key, kind, key)
  do update set title = excluded.title, body = excluded.body, updated_by = excluded.updated_by, updated_at = now();
  if p_module = 'hr' and p_kind = 'checklist' then
    perform hr.sync_template_checklist(p_tenant, p_key, p_title, p_body);
  end if;
end $$;

-- Reset leaves the HR checklist in place (people may be part-way through it); HR can delete it there.
