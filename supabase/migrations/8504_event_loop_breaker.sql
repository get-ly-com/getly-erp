-- 8504 Loop breaker for change events.
--
-- A workflow, flow or connected system can react to "contact.updated" by changing the same contact again
-- (for example a CRM that writes a field back through the API). Each change makes a new event, which makes
-- another change, forever. The steps here are external, so the loop cannot be seen from inside one
-- transaction; it is caught by rate instead.
--
-- Rule: one record may produce at most 20 events of one type in 5 minutes. Past that, further change events
-- for that record are not written (the business change itself always goes through), and the company's
-- owners and admins get one notice per record per hour naming the record. Normal editing never gets close.

create or replace function core.emit_change(p_table text, p_entity text, p_new jsonb, p_old jsonb)
returns void language plpgsql security definer set search_path to '' as $$
declare
  noise constant text := '^(updated_at|modified_at|last_[a-z_]*_at|search_[a-z_]*|fts|tsv|embedding[a-z_]*|view_count|version)$';
  -- Whole name parts only, so "shipping" is not caught by "pin"
  secret constant text := '(^|_)(token|secret|password|passcode|hash|salt|iban|cvv|pin)(_|$)|bank_account|account_number|card_number';
  loop_limit constant int := 20;
  loop_window constant interval := '5 minutes';
  rec jsonb := coalesce(p_new, p_old);
  changed text[];
  payload jsonb;
  ev_type text;
  next_version integer;
  recent int;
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

  -- Loop breaker
  select count(*) into recent from core.events e
  where e.entity_table = p_table and e.entity_id = (rec->>'id')::uuid and e.event_type = ev_type
    and e.occurred_at > now() - loop_window;
  if recent >= loop_limit then
    raise warning 'event loop stopped: % % on %', ev_type, rec->>'id', p_table;
    insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    select m.tenant_id, m.user_id, 'Events paused for one record',
      left(format('%s happened %s times in 5 minutes for the same record (%s). Something is probably changing it back and forth, '
        'such as a workflow or a connected system. No more %s events are sent for it until it calms down.',
        ev_type, recent, rec->>'id', ev_type), 500),
      '/dashboard/integrations/events',
      'evloop:' || p_table || ':' || (rec->>'id') || ':' || to_char(now(), 'YYYYMMDDHH24')
    from public.tenant_members m
    where m.tenant_id = (rec->>'tenant_id')::uuid and m.role in ('owner', 'admin')
    on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
    return;
  end if;

  select coalesce(max(e.version), 0) + 1 into next_version
  from core.events e
  where e.entity_table = p_table and e.entity_id = (rec->>'id')::uuid and e.event_type = ev_type;

  perform core.emit((rec->>'tenant_id')::uuid, ev_type, p_table, (rec->>'id')::uuid, payload, next_version);
end;
$$;
revoke all on function core.emit_change(text, text, jsonb, jsonb) from public, anon, authenticated;
