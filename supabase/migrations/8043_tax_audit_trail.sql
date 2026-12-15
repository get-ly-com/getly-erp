-- 8043 Tax audit trail.
--
-- Every change to tax set-up is written down automatically, so a tax inspector can see who changed what and when:
-- tax rates (accounting.tax_rates), tax authority links and submissions (8040), transfer pricing policies and deals (8041),
-- customs tariffs and entries (8042) and rate change notices (8044 adds its own trigger). Rows hold the before and after
-- values. The log can only be added to by the trigger; nobody can edit or delete it through the app.
-- A rule-based check lists audit points: rate changes made after documents already used the rate, deleted tax rows,
-- and changes by people who are no longer in the company. Needs 8040.

create table if not exists accounting.tax_audit_log (
  id          bigint generated always as identity primary key,
  tenant_id   uuid not null, -- no foreign key: rows written while a company is being deleted must not block it
  at          timestamptz not null default now(),
  actor       uuid,
  area        text not null,
  action      text not null check (action in ('added', 'changed', 'deleted')),
  record_id   text,
  before      jsonb,
  after       jsonb,
  changed     text[]
);
create index if not exists ix_tax_audit_log_tenant on accounting.tax_audit_log (tenant_id, at desc);
alter table accounting.tax_audit_log enable row level security;
revoke all on accounting.tax_audit_log from public, anon, authenticated;
grant select on accounting.tax_audit_log to authenticated;
drop policy if exists tax_audit_log_read on accounting.tax_audit_log;
create policy tax_audit_log_read on accounting.tax_audit_log for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = tax_audit_log.tenant_id and m.user_id = (select auth.uid())
                 and m.role in ('owner', 'admin', 'accountant')));

-- Generic trigger: area name comes from the trigger argument
create or replace function accounting.tc8043_log()
returns trigger language plpgsql security definer set search_path to '' as $$
declare o jsonb := case when tg_op <> 'INSERT' then to_jsonb(old) end;
        n jsonb := case when tg_op <> 'DELETE' then to_jsonb(new) end;
        v_changed text[];
        v_tenant uuid := coalesce(n->>'tenant_id', o->>'tenant_id')::uuid;
begin
  -- company being deleted (cascade): nothing to keep
  if v_tenant is null or not exists (select 1 from public.tenants t where t.id = v_tenant) then
    return coalesce(new, old);
  end if;
  if tg_op = 'UPDATE' then
    select array_agg(k order by k) into v_changed from jsonb_object_keys(n) k
     where k not in ('updated_at') and (o->k) is distinct from (n->k);
    if v_changed is null then return new; end if;
  end if;
  insert into accounting.tax_audit_log (tenant_id, actor, area, action, record_id, before, after, changed)
  values (v_tenant, (select auth.uid()), tg_argv[0],
          case tg_op when 'INSERT' then 'added' when 'UPDATE' then 'changed' else 'deleted' end,
          coalesce(n->>'id', o->>'id'), o, n, v_changed);
  return coalesce(new, old);
end $$;
revoke all on function accounting.tc8043_log() from public, anon, authenticated;

drop trigger if exists tr8043_tax_rates on accounting.tax_rates;
create trigger tr8043_tax_rates after insert or update or delete on accounting.tax_rates
  for each row execute function accounting.tc8043_log('Tax rate');
drop trigger if exists tr8043_authority_links on accounting.tax_authority_links;
create trigger tr8043_authority_links after insert or update or delete on accounting.tax_authority_links
  for each row execute function accounting.tc8043_log('Tax authority link');
drop trigger if exists tr8043_authority_submissions on accounting.tax_authority_submissions;
create trigger tr8043_authority_submissions after insert or update or delete on accounting.tax_authority_submissions
  for each row execute function accounting.tc8043_log('Tax authority submission');
drop trigger if exists tr8043_tp_policies on accounting.tp_policies;
create trigger tr8043_tp_policies after insert or update or delete on accounting.tp_policies
  for each row execute function accounting.tc8043_log('Transfer pricing policy');
drop trigger if exists tr8043_tp_deals on accounting.tp_deals;
create trigger tr8043_tp_deals after insert or update or delete on accounting.tp_deals
  for each row execute function accounting.tc8043_log('Transfer pricing deal');
drop trigger if exists tr8043_customs_tariffs on accounting.customs_tariffs;
create trigger tr8043_customs_tariffs after insert or update or delete on accounting.customs_tariffs
  for each row execute function accounting.tc8043_log('Customs tariff');
drop trigger if exists tr8043_customs_entries on accounting.customs_entries;
create trigger tr8043_customs_entries after insert or update or delete on accounting.customs_entries
  for each row execute function accounting.tc8043_log('Customs entry');

-- The log with names, filtered, plus the audit points
create or replace function accounting.tax_audit_trail(p_tenant uuid, p_from date default null, p_to date default null, p_area text default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_from date := coalesce(p_from, current_date - 90); v_to date := coalesce(p_to, current_date);
begin
  perform accounting.tc8040_role(p_tenant, true);
  return jsonb_build_object('from', v_from, 'to', v_to,
    'areas', coalesce((select jsonb_agg(distinct a.area) from accounting.tax_audit_log a where a.tenant_id = p_tenant), '[]'::jsonb),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'id', a.id, 'at', a.at, 'area', a.area, 'action', a.action, 'record_id', a.record_id, 'changed', a.changed,
        'before', a.before - 'tenant_id', 'after', a.after - 'tenant_id',
        'who', coalesce(u.raw_user_meta_data->>'full_name', u.email, 'System'),
        'still_member', a.actor is null or exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = a.actor))
        order by a.at desc)
      from (select * from accounting.tax_audit_log x where x.tenant_id = p_tenant and x.at::date between v_from and v_to
              and (p_area is null or x.area = p_area) order by x.at desc limit 500) a
      left join auth.users u on u.id = a.actor), '[]'::jsonb),
    'points', coalesce((select jsonb_agg(p) from (
        -- a rate changed after invoice lines already used it
        select jsonb_build_object('kind', 'rate_changed_after_use', 'at', a.at, 'record_id', a.record_id,
               'why', 'Tax rate "' || coalesce(a.after->>'name', '') || '" changed from ' || coalesce(a.before->>'rate', '?') || '% to '
                      || coalesce(a.after->>'rate', '?') || '% after ' || u.n || ' invoice(s) already used it. Old invoices keep the old amounts; make sure new ones are right.') p
          from accounting.tax_audit_log a
          cross join lateral (select count(*) n from accounting.invoices i, jsonb_array_elements(
                                case when jsonb_typeof(i.line_items) = 'array' then i.line_items else '[]' end) l
                               where i.tenant_id = p_tenant and l->>'tax_rate_id' = a.record_id and i.created_at < a.at) u
         where a.tenant_id = p_tenant and a.area = 'Tax rate' and a.action = 'changed' and 'rate' = any (a.changed)
           and a.at::date between v_from and v_to and u.n > 0
        union all
        select jsonb_build_object('kind', 'deleted', 'at', a.at, 'record_id', a.record_id,
               'why', a.area || ' deleted. Keep the paper trail: tax offices may ask for it for up to 6 to 10 years.')
          from accounting.tax_audit_log a
         where a.tenant_id = p_tenant and a.action = 'deleted' and a.at::date between v_from and v_to
        union all
        select jsonb_build_object('kind', 'former_member', 'at', max(a.at), 'record_id', null,
               'why', count(*) || ' tax change(s) were made by someone who is no longer in the company. Check they were approved.')
          from accounting.tax_audit_log a
         where a.tenant_id = p_tenant and a.actor is not null and a.at::date between v_from and v_to
           and not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = a.actor)
         group by a.actor
      ) z), '[]'::jsonb));
end $$;
revoke all on function accounting.tax_audit_trail(uuid, date, date, text) from public, anon;
grant execute on function accounting.tax_audit_trail(uuid, date, date, text) to authenticated;
