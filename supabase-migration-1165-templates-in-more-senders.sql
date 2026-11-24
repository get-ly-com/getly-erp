-- 1165: saved templates also drive subscription emails, field job messages and Marketing's template list.
-- Nothing changes for a company until it saves its own version on the Templates page.
--   Subscription emails  subscriptions/email/renewal, failed (payment_failed), trial_ending, plan_change
--   Field messages        field/sms/on_way, arrived, done   (field.alert_info hands them to the job page)
--   Marketing             saving any marketing email adds/updates it in Marketing > Templates

-- ---------- Subscription emails ----------
do $$ begin
  if not exists (select 1 from pg_proc where proname = 'sub_email_build_builtin' and pronamespace = 'billing'::regnamespace) then
    alter function billing.sub_email_build(uuid, text, jsonb, uuid) rename to sub_email_build_builtin;
  end if;
end $$;

-- Same arguments as the original (p_sub first; callers pass three)
drop function if exists billing.sub_email_build(uuid, text, jsonb, uuid);
create function billing.sub_email_build(p_sub uuid, p_kind text, p_detail jsonb default null, p_tenant uuid default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r jsonb; t jsonb; k text; tenant uuid; sub billing.subscriptions; ms marketing.settings;
  vars jsonb; v_text text; v_subject text; m text[]; v_button text; v_url text; company text; v_body text := ''; ln text; plans text;
begin
  r := billing.sub_email_build_builtin(p_sub, p_kind, p_detail, p_tenant);
  if r is null then return r; end if;
  k := case p_kind when 'renewal' then 'renewal' when 'payment_failed' then 'failed' when 'trial_ending' then 'trial_ending' when 'plan_change' then 'plan_change' end;
  if k is null then return r; end if;
  if p_sub is not null then select * into sub from billing.subscriptions where id = p_sub; end if;
  tenant := coalesce(sub.tenant_id, p_tenant);
  t := core.saved_template(tenant, 'subscriptions', 'email', k);
  if t is null or coalesce(btrim(t->'body'->>'body'), '') = '' then return r; end if;

  company := coalesce(marketing.company_name(tenant), 'Our team');
  if p_sub is not null then
    select string_agg(p.name, ', ' order by p.name) into plans
      from billing.subscription_lines l join billing.plans p on p.id = l.plan_id where l.subscription_id = p_sub;
  end if;
  -- keep the builder's button (manage / pay now) and its link
  m := regexp_match(r->>'text', E'\\n((?:Manage my subscription|Pay now|Pay the difference)): (\\S+)\\n');
  v_button := m[1]; v_url := m[2];
  vars := jsonb_build_object('name', coalesce(nullif(split_part(btrim(coalesce(r->>'name', '')), ' ', 1), ''), 'there'),
    'company', company, 'plan', coalesce(plans, 'your plan'),
    'amount', case when p_sub is not null then marketing.notice_money(billing.period_amount(p_sub), sub.currency) else '' end,
    'renewal_date', coalesce(to_char(sub.next_billing_date, 'FMDD Mon YYYY'), ''),
    'end_date', coalesce(to_char(coalesce(sub.trial_end, sub.next_billing_date), 'FMDD Mon YYYY'), ''),
    'link', coalesce(v_url, ''));
  v_subject := left(core.tpl_render(coalesce(t->'body'->>'subject', r->>'subject'), vars), 200);
  v_text := core.tpl_render(t->'body'->>'body', vars);
  if v_url is not null and position(v_url in v_text) = 0 then v_text := v_text || E'\n\n' || v_button || ': ' || v_url; end if;
  foreach ln in array regexp_split_to_array(v_text, E'\n\\s*\n') loop
    if btrim(ln) <> '' and (v_url is null or position(v_url in ln) = 0) then v_body := v_body || marketing.notice_para(btrim(ln)); end if;
  end loop;
  select * into ms from marketing.settings where tenant_id = tenant;
  return r || jsonb_build_object('subject', v_subject, 'text', v_text,
    'html', marketing.notice_email_html(coalesce(ms.button_color, ms.brand_color), ms.logo_url, v_subject, v_body,
      coalesce(v_button, 'Manage my subscription'), v_url,
      marketing.esc(company) || coalesce('<br>' || marketing.esc(nullif(btrim(ms.physical_address), '')), '')));
end $$;
revoke all on function billing.sub_email_build(uuid, text, jsonb, uuid) from public, anon, authenticated;

-- ---------- Field job messages ----------
create or replace function field.alert_info(p_tenant uuid, p_job uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare j field.jobs; zone text; saved jsonb := '{}';
begin
  perform field.require_member(p_tenant);
  select * into j from field.jobs where id = p_job and tenant_id = p_tenant;
  if not found then raise exception 'Job not found'; end if;
  zone := field.zone(p_tenant);
  select coalesce(jsonb_object_agg(case t.key when 'on_way' then 'on_my_way' else t.key end, t.body->>'body'), '{}') into saved
    from core.tenant_templates t
   where t.tenant_id = p_tenant and t.module_key = 'field' and t.kind = 'sms' and t.key in ('on_way', 'arrived', 'done')
     and coalesce(btrim(t.body->>'body'), '') <> '';
  return jsonb_build_object(
    'company', (select name from public.tenants where id = p_tenant),
    'whatsapp_mode', (select mode from marketing.wa_connections where tenant_id = p_tenant),
    'token', j.token,
    'customer_name', j.customer_name, 'phone', j.customer_phone, 'email', j.customer_email,
    'technician', (select split_part(t.display_name, ' ', 1) from field.technicians t where t.id = j.technician_id),
    'eta_time', to_char(j.eta_at at time zone zone, 'HH24:MI'),
    'saved', saved,
    'sent', coalesce((select jsonb_agg(jsonb_build_object('kind', a.kind, 'channel', a.channel, 'status', a.status, 'created_at', a.created_at) order by a.created_at desc)
      from field.customer_alerts a where a.job_id = j.id), '[]'));
end $$;

insert into core.module_templates(scope, module_key, kind, key, title, body) values
('', 'field', 'sms', 'arrived', 'Technician arrived', '{"body": "{company}: {technician} has arrived for your job."}'),
('', 'field', 'sms', 'done', 'Job done, rate us', '{"body": "{company}: your job is done. Thank you, {name}. How did we do? {link}"}')
on conflict (scope, module_key, kind, key) do update set title = excluded.title, body = excluded.body, updated_at = now();

insert into core.module_templates(scope, module_key, kind, key, title, body) values
('', 'subscriptions', 'email', 'trial_ending', 'Trial ending', jsonb_build_object('subject', 'Your trial ends on {end_date}', 'body', E'Hi {name},

Your trial of {plan} with {company} ends on {end_date}. After that it carries on at {amount}. You do not need to do anything to keep it.

If you would rather not continue, you can cancel before then.')),
('', 'subscriptions', 'email', 'plan_change', 'Plan changed', jsonb_build_object('subject', 'Your {company} plan has changed', 'body', E'Hi {name},

Your plan with {company} is now {plan} at {amount}.

Thank you for staying with us.'))
on conflict (scope, module_key, kind, key) do update set title = excluded.title, body = excluded.body, updated_at = now();

-- ---------- Marketing template list ----------
create or replace function marketing.sync_template_email(p_tenant uuid, p_title text, p_body jsonb)
returns void language plpgsql security definer set search_path to '' as $$
declare v_name text := left('From Templates: ' || btrim(p_title), 120); company text := (select name from public.tenants where id = p_tenant);
  conv text; blocks jsonb := '[]'; para text;
begin
  conv := replace(replace(coalesce(p_body->>'body', ''), '{name}', '{{first_name}}'), '{company}', coalesce(company, ''));
  foreach para in array regexp_split_to_array(conv, E'\n\\s*\n') loop
    if btrim(para) <> '' then blocks := blocks || jsonb_build_array(jsonb_build_object('type', 'text', 'text', btrim(para))); end if;
  end loop;
  insert into marketing.email_templates (tenant, id, name, subject, blocks)
  values (p_tenant, gen_random_uuid(), v_name, left(replace(coalesce(p_body->>'subject', btrim(p_title)), '{company}', coalesce(company, '')), 200), blocks)
  on conflict (tenant, name) do update set subject = excluded.subject, blocks = excluded.blocks, updated_at = now();
end $$;
revoke all on function marketing.sync_template_email(uuid, text, jsonb) from public, anon, authenticated;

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
  elsif p_module = 'marketing' and p_kind = 'email' then
    perform marketing.sync_template_email(p_tenant, p_title, p_body);
  end if;
end $$;
