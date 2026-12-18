-- 8500 Event coverage: customers, products, employees and 20 other record types now say when they are
-- created, changed or deleted, so a company can send those changes to its other systems.
--
-- Statement-level triggers (one call per write statement, not per row) write <entity>.created / .updated /
-- .deleted into core.events through core.emit. The event bus (3010) then sends each one to every matching
-- subscription. Rules:
--   * Work is only done for companies with something listening for that record type (an event-bus
--     subscription, a workflow or a flow). A bulk write in any other company costs one check per statement.
--   * An update where nothing but bookkeeping columns changed (updated_at, search text, embeddings...) is skipped.
--   * Secret-looking columns (tokens, secrets, passwords, hashes, bank/card numbers) are never sent.
--   * Payload: {"record": {...}, "changed": [cols], "previous": {col: old value}} on update.
--     Over 32 KB the record is cut to id + the changed fields.
--   * Each update gets the next version number for that record, because core.events is unique on
--     (table, record, type, version).
--   * Tables that already announce "created" with their own trigger (invoices, bills) skip it here.
--   * A failing event never stops the business write; it is logged as a warning (caught once per statement).
--   * Only subscriptions on the exact type or <entity>.* switch this on; a bare "*" does not.
-- Rules only, no AI.

-- Does this company have anything listening for this record type?
create or replace function core.wants_entity_events(p_tenant uuid, p_entity text)
returns boolean language plpgsql stable security definer set search_path to '' as $$
begin
  if exists (select 1 from core.event_subscriptions s
             where s.tenant_id = p_tenant and s.enabled
               and exists (select 1 from unnest(s.event_types) t where t = p_entity || '.*' or t in (p_entity || '.created', p_entity || '.updated', p_entity || '.deleted'))) then
    return true;
  end if;
  if exists (select 1 from core.workflows w where w.tenant_id = p_tenant and w.is_active and w.event_type in (p_entity || '.created', p_entity || '.updated', p_entity || '.deleted')) then
    return true;
  end if;
  if to_regclass('integrations.flows') is null then
    return false;
  end if;
  return exists (select 1 from integrations.flows f where f.tenant_id = p_tenant and f.is_active and f.event_type in (p_entity || '.created', p_entity || '.updated', p_entity || '.deleted'));
end;
$$;
revoke all on function core.wants_entity_events(uuid, text) from public, anon, authenticated;

-- Fast path: does any company at all listen for this record type? Most of the time the answer is no.
create or replace function core.anyone_wants_entity_events(p_entity text)
returns boolean language plpgsql stable security definer set search_path to '' as $$
begin
  if exists (select 1 from core.event_subscriptions s
             where s.enabled and exists (select 1 from unnest(s.event_types) t where t = p_entity || '.*' or t in (p_entity || '.created', p_entity || '.updated', p_entity || '.deleted'))) then
    return true;
  end if;
  if exists (select 1 from core.workflows w where w.is_active and w.event_type in (p_entity || '.created', p_entity || '.updated', p_entity || '.deleted')) then
    return true;
  end if;
  if to_regclass('integrations.flows') is null then
    return false;
  end if;
  return exists (select 1 from integrations.flows f where f.is_active and f.event_type in (p_entity || '.created', p_entity || '.updated', p_entity || '.deleted'));
end;
$$;
revoke all on function core.anyone_wants_entity_events(text) from public, anon, authenticated;

-- Build and write one change event. p_old is null for created, p_new is null for deleted.
create or replace function core.emit_change(p_table text, p_entity text, p_new jsonb, p_old jsonb)
returns void language plpgsql security definer set search_path to '' as $$
declare
  noise constant text := '^(updated_at|modified_at|last_[a-z_]*_at|search_[a-z_]*|fts|tsv|embedding[a-z_]*|view_count|version)$';
  -- Whole name parts only, so "shipping" is not caught by "pin"
  secret constant text := '(^|_)(token|secret|password|passcode|hash|salt|iban|cvv|pin)(_|$)|bank_account|account_number|card_number';
  rec jsonb := coalesce(p_new, p_old);
  changed text[];
  payload jsonb;
  ev_type text;
  next_version integer;
begin
  if p_new is not null and p_old is not null then
    select array_agg(n.key order by n.key) into changed
    from jsonb_each(p_new) n
    where n.key !~ noise and n.key !~* secret and n.value is distinct from p_old->n.key;
    if changed is null then
      return;
    end if;
    ev_type := p_entity || '.updated';
  elsif p_new is not null then
    ev_type := p_entity || '.created';
  else
    ev_type := p_entity || '.deleted';
  end if;

  select coalesce(jsonb_object_agg(k.key, k.value), '{}'::jsonb) into rec from jsonb_each(rec) k where k.key !~* secret;
  payload := jsonb_build_object('record', rec);
  if changed is not null then
    payload := payload || jsonb_build_object('changed', to_jsonb(changed),
      'previous', (select coalesce(jsonb_object_agg(c, p_old->c), '{}'::jsonb) from unnest(changed) c));
  end if;
  if octet_length(payload::text) > 32768 then
    payload := jsonb_build_object(
      'record', (select jsonb_object_agg(c, rec->c) from unnest(array_append(coalesce(changed, '{}'), 'id')) c),
      'changed', to_jsonb(changed), 'trimmed', true);
  end if;

  -- Two edits of one record at the same time must not get the same version (the second would be dropped)
  perform pg_advisory_xact_lock(hashtextextended(p_table || ':' || (rec->>'id') || ':' || ev_type, 0));
  select coalesce(max(e.version), 0) + 1 into next_version
  from core.events e
  where e.entity_table = p_table and e.entity_id = (rec->>'id')::uuid and e.event_type = ev_type;

  perform core.emit((rec->>'tenant_id')::uuid, ev_type, p_table, (rec->>'id')::uuid, payload, next_version);
end;
$$;
revoke all on function core.emit_change(text, text, jsonb, jsonb) from public, anon, authenticated;

-- Statement triggers. TG_ARGV[0] = entity name, TG_ARGV[1] = 'skip_created' to leave out created events.
create or replace function core.emit_inserted_rows()
returns trigger language plpgsql security definer set search_path to '' as $$
declare
  listening uuid[];
  r record;
begin
  if coalesce(TG_ARGV[1], '') = 'skip_created' then
    return null;
  end if;
  if not core.anyone_wants_entity_events(TG_ARGV[0]) then
    return null;
  end if;
  select array_agg(x.t) into listening
  from (select distinct n.tenant_id as t from new_rows n where n.tenant_id is not null) x
  where core.wants_entity_events(x.t, TG_ARGV[0]);
  if listening is null then
    return null;
  end if;
  -- One error catch per statement, not per row: an event must never stop the business write
  begin
  for r in select to_jsonb(n) as j from new_rows n where n.tenant_id = any(listening) loop
    perform core.emit_change(TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME, TG_ARGV[0], r.j, null);
  end loop;
  exception when others then
    raise warning 'event coverage on %.%: %', TG_TABLE_SCHEMA, TG_TABLE_NAME, sqlerrm;
  end;
  return null;
end;
$$;

create or replace function core.emit_updated_rows()
returns trigger language plpgsql security definer set search_path to '' as $$
declare
  listening uuid[];
  r record;
begin
  if not core.anyone_wants_entity_events(TG_ARGV[0]) then
    return null;
  end if;
  select array_agg(x.t) into listening
  from (select distinct n.tenant_id as t from new_rows n where n.tenant_id is not null) x
  where core.wants_entity_events(x.t, TG_ARGV[0]);
  if listening is null then
    return null;
  end if;
  -- One error catch per statement, not per row: an event must never stop the business write
  begin
  for r in select to_jsonb(n) as nj, to_jsonb(o) as oj
           from new_rows n join old_rows o on o.id = n.id
           where n.tenant_id = any(listening) loop
    perform core.emit_change(TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME, TG_ARGV[0], r.nj, r.oj);
  end loop;
  exception when others then
    raise warning 'event coverage on %.%: %', TG_TABLE_SCHEMA, TG_TABLE_NAME, sqlerrm;
  end;
  return null;
end;
$$;

create or replace function core.emit_deleted_rows()
returns trigger language plpgsql security definer set search_path to '' as $$
declare
  listening uuid[];
  r record;
begin
  if not core.anyone_wants_entity_events(TG_ARGV[0]) then
    return null;
  end if;
  select array_agg(x.t) into listening
  from (select distinct o.tenant_id as t from old_rows o where o.tenant_id is not null) x
  where core.wants_entity_events(x.t, TG_ARGV[0]);
  if listening is null then
    return null;
  end if;
  -- One error catch per statement, not per row: an event must never stop the business write
  begin
  for r in select to_jsonb(o) as j from old_rows o where o.tenant_id = any(listening) loop
    perform core.emit_change(TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME, TG_ARGV[0], null, r.j);
  end loop;
  exception when others then
    raise warning 'event coverage on %.%: %', TG_TABLE_SCHEMA, TG_TABLE_NAME, sqlerrm;
  end;
  return null;
end;
$$;
revoke all on function core.emit_inserted_rows(), core.emit_updated_rows(), core.emit_deleted_rows() from public, anon, authenticated;

-- Which tables, under which event name. skip_created where the table already sends its own "created".
do $$
declare
  t record;
begin
  for t in select * from (values
    ('accounting.customers', 'customer', ''),
    ('accounting.vendors', 'supplier', ''),
    ('accounting.invoices', 'invoice', 'skip_created'),
    ('accounting.bills', 'bill', 'skip_created'),
    ('accounting.credit_notes', 'credit_note', ''),
    ('accounting.payments', 'payment', ''),
    ('accounting.purchase_orders', 'po', ''),
    ('crm.contacts', 'contact', ''),
    ('crm.companies', 'company', ''),
    ('crm.leads', 'lead', ''),
    ('crm.deals', 'deal', ''),
    ('crm.quotes', 'quote', ''),
    ('inventory.items', 'product', ''),
    ('inventory.movements', 'stock_move', ''),
    ('hr.employees', 'employee', ''),
    ('hr.leave_requests', 'leave', ''),
    ('revenue.orders', 'order', ''),
    ('commerce.orders', 'shop_order', ''),
    ('field.jobs', 'job', ''),
    ('scheduler.bookings', 'booking', ''),
    ('projects.projects', 'project', ''),
    ('projects.tasks', 'task', ''),
    ('chat.tickets', 'ticket', '')
  ) v(tbl, entity, flag) loop
    if to_regclass(t.tbl) is null then
      raise notice 'event coverage: % not found, skipped', t.tbl;
      continue;
    end if;
    execute format('drop trigger if exists ev_rows_inserted on %s', t.tbl);
    execute format('drop trigger if exists ev_rows_updated on %s', t.tbl);
    execute format('drop trigger if exists ev_rows_deleted on %s', t.tbl);
    if t.flag <> 'skip_created' then
      execute format('create trigger ev_rows_inserted after insert on %s referencing new table as new_rows for each statement execute function core.emit_inserted_rows(%L, %L)',
        t.tbl, t.entity, t.flag);
    end if;
    execute format('create trigger ev_rows_updated after update on %s referencing old table as old_rows new table as new_rows for each statement execute function core.emit_updated_rows(%L)',
      t.tbl, t.entity);
    execute format('create trigger ev_rows_deleted after delete on %s referencing old table as old_rows for each statement execute function core.emit_deleted_rows(%L)',
      t.tbl, t.entity);
  end loop;
end;
$$;
