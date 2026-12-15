-- 5440 WhatsApp front door: field staff run their jobs from WhatsApp.
--
--   "LINK 123456"            links this phone to the staff member who made the code in ErpJoy (15 minutes)
--   "jobs" / "today"         today's jobs
--   "on my way 20"           job -> travelling, ETA 20 minutes
--   "arrived"                job -> on site
--   "used 2 glass cleaner"   parts from the van (inventory.items, closest name match)
--   "done 3h ..."            job -> completed with 3 hours labour; the message becomes the work summary;
--                            "come back" / "return" books a return visit. Parts in the same message go on first.
--   "#123" or "job 123"      picks the job; otherwise the job on site, then travelling, then next today.
--
-- Rules only, no AI. Every action runs the normal field functions (set_status, add_part) as the linked
-- staff member, so their own role and permissions apply and invoices draft exactly as in the app.
-- Only phones linked from inside ErpJoy (signed in with two-step) are listed; everyone else gets nothing.

create table if not exists field.wa_links (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  technician_id uuid not null references field.technicians(id) on delete cascade,
  phone text not null,
  linked_at timestamptz not null default now(),
  primary key (tenant_id, phone),
  unique (tenant_id, technician_id)
);
create table if not exists field.wa_link_codes (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  technician_id uuid not null references field.technicians(id) on delete cascade,
  code text not null,
  expires_at timestamptz not null,
  primary key (tenant_id, technician_id)
);
create table if not exists field.wa_log (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  wa_id text not null,
  phone text not null,
  technician_id uuid,
  job_id uuid,
  body text,
  action text not null,
  reply text,
  ok boolean not null default true,
  created_at timestamptz not null default now(),
  unique (tenant_id, wa_id)
);
create index if not exists wa_log_recent_idx on field.wa_log (tenant_id, created_at desc);
alter table field.wa_links enable row level security;
alter table field.wa_link_codes enable row level security;
alter table field.wa_log enable row level security;
revoke all on field.wa_links, field.wa_link_codes, field.wa_log from public, anon, authenticated;

-- Signed-in staff member: a one-time code to send from their WhatsApp
create or replace function field.wa_link_code(p_tenant uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare t field.technicians; c text;
begin
  perform field.require_editor(p_tenant);
  select * into t from field.technicians where tenant_id = p_tenant and user_id = (select auth.uid()) and active;
  if not found then
    raise exception 'Only staff set up as technicians can link WhatsApp. Ask your manager to add you in Field settings.';
  end if;
  c := lpad((floor(random() * 1000000))::int::text, 6, '0');
  insert into field.wa_link_codes (tenant_id, technician_id, code, expires_at)
  values (p_tenant, t.id, c, now() + interval '15 minutes')
  on conflict (tenant_id, technician_id) do update set code = excluded.code, expires_at = excluded.expires_at;
  return jsonb_build_object('code', c, 'message', 'LINK ' || c, 'expires_in_minutes', 15,
    'linked_phone', (select l.phone from field.wa_links l where l.tenant_id = p_tenant and l.technician_id = t.id));
end $$;

-- Signed-in staff member: stop WhatsApp working for them
create or replace function field.wa_unlink(p_tenant uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform field.require_member(p_tenant);
  delete from field.wa_links l using field.technicians t
   where l.tenant_id = p_tenant and t.id = l.technician_id and t.user_id = (select auth.uid());
end $$;

-- Managers: who is linked and the last 50 messages
create or replace function field.wa_door(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r text := field.require_member(p_tenant); me uuid := (select auth.uid()); boss boolean;
begin
  boss := r in ('owner', 'admin', 'manager');
  return jsonb_build_object(
    'can_see_all', boss,
    'me', (select jsonb_build_object('technician', t.display_name, 'phone', l.phone, 'linked_at', l.linked_at)
             from field.technicians t left join field.wa_links l on l.technician_id = t.id and l.tenant_id = p_tenant
            where t.tenant_id = p_tenant and t.user_id = me and t.active limit 1),
    'links', case when boss then coalesce((select jsonb_agg(jsonb_build_object('technician', t.display_name, 'phone', l.phone, 'linked_at', l.linked_at) order by t.display_name)
                    from field.wa_links l join field.technicians t on t.id = l.technician_id where l.tenant_id = p_tenant), '[]') else '[]' end,
    'log', coalesce((select jsonb_agg(x order by x->>'at' desc) from (
              select jsonb_build_object('at', g.created_at, 'technician', t.display_name, 'body', g.body, 'action', g.action,
                       'reply', g.reply, 'ok', g.ok, 'job', field.label(j.number), 'job_id', g.job_id) x
                from field.wa_log g left join field.technicians t on t.id = g.technician_id left join field.jobs j on j.id = g.job_id
               where g.tenant_id = p_tenant and (boss or t.user_id = me)
               order by g.created_at desc limit 50) s), '[]'));
end $$;

-- Parts named in a message: "used 2 glass cleaner, 1 mop head and 3 bin bags"
create or replace function field.wa_parse_parts(p_text text)
returns table (qty int, phrase text) language sql immutable set search_path to '' as $$
  -- split the text after "used" into pieces at , ; . and "and"/"plus", then read "<number> <name>" from each piece;
  -- a piece's name stops at words that start the next part of the message ("done", "in", "for", "on")
  with tail as (select lower(coalesce(substring(p_text from '(?i)\m(?:used|use|took)\M(.*)$'), '')) s),
  piece as (select btrim(x) p from tail, regexp_split_to_table(tail.s, '\s*(?:,|;|\.(?!\d)|\mand\M|\mplus\M|&)\s*') x),
  m as (select substring(p from '^(\d{1,4})')::int q,
               btrim(regexp_replace(substring(p from '^\d{1,4}\s*(?:x\s*)?([a-z][a-z0-9 .\-]*)'),
                                    '\s+\m(?:done|finished|completed|in|for|on|at|today)\M.*$', '')) n
          from piece)
  select q, regexp_replace(n, '\s+', ' ', 'g') from m where q is not null and coalesce(n, '') <> ''
$$;

-- Closest stock item to a phrase ("bottles of glass cleaner" -> "Glass cleaner 500ml")
create or replace function field.wa_find_item(p_tenant uuid, p_phrase text)
returns jsonb language sql stable set search_path to '' as $$
  with w as (select regexp_replace(regexp_replace(lower(p_phrase), '\m(bottles?|boxes|box|packs?|pcs|pieces?|units?|of|the|a)\M', ' ', 'g'), '\s+', ' ', 'g') q),
  c as (
    select i.id, i.name, greatest(extensions.similarity(lower(i.name), btrim(w.q)),
                                  extensions.word_similarity(btrim(w.q), lower(i.name)),
                                  extensions.similarity(lower(i.name), regexp_replace(btrim(w.q), 's\M', '', 'g'))) score
      from inventory.items i, w
     where i.tenant_id = p_tenant and btrim(w.q) <> '')
  select jsonb_build_object('best', (select jsonb_build_object('id', id, 'name', name, 'score', round(score::numeric, 2)) from c order by score desc, name limit 1),
                            'next', (select jsonb_build_object('id', id, 'name', name, 'score', round(score::numeric, 2)) from c order by score desc, name offset 1 limit 1))
$$;

-- Run one staff message as that staff member. Returns {action, reply, job_id, ok}.
create or replace function field.wa_run(p_tenant uuid, p_tech uuid, p_text text)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  t field.technicians; j field.jobs; txt text := btrim(coalesce(p_text, '')); low text := lower(btrim(coalesce(p_text, '')));
  num int; eta int; mins int; hrs numeric; act text; part record; hit jsonb; best jsonb; nxt jsonb;
  done_parts text[] := '{}'; skipped text[] := '{}'; d jsonb; reply text; list text;
begin
  select * into t from field.technicians where id = p_tech and tenant_id = p_tenant;
  if t.user_id is null then
    return jsonb_build_object('action', 'refused', 'ok', false, 'reply', 'This phone is linked to a technician with no ErpJoy login. Ask your manager.');
  end if;
  -- act as the staff member: their role and permissions apply to every step below
  perform set_config('request.jwt.claims', jsonb_build_object('sub', t.user_id, 'role', 'authenticated', 'aal', 'aal2', 'via', 'whatsapp')::text, true);
  perform set_config('request.jwt.claim.sub', t.user_id::text, true);

  if low ~ '^(help|\?|menu)$' then
    return jsonb_build_object('action', 'help', 'ok', true, 'reply',
      E'Send:\n- jobs\n- on my way 20\n- arrived\n- used 2 glass cleaner\n- done 3h (add "come back" if it needs a return visit)\nAdd #123 to pick a job.');
  end if;

  if low ~ '^(jobs|today|my jobs)$' then
    select string_agg(field.label(x.number) || ' ' || to_char(x.scheduled_start at time zone 'UTC', 'HH24:MI') || ' ' || left(x.title, 40)
                      || coalesce(', ' || left(x.site_address, 40), '') || ' (' || replace(x.status, '_', ' ') || ')', E'\n' order by x.scheduled_start)
      into list
      from field.jobs x
     where x.tenant_id = p_tenant and x.technician_id = t.id and x.scheduled_start::date = current_date and x.status not in ('cancelled');
    return jsonb_build_object('action', 'jobs', 'ok', true, 'reply', coalesce('Today:' || E'\n' || list, 'No jobs booked for you today.'));
  end if;

  -- which job
  num := coalesce(substring(low from '#\s*(\d{1,7})')::int, substring(low from '\mjob\s*(\d{1,7})')::int);
  if num is not null then
    select * into j from field.jobs where tenant_id = p_tenant and number = num;
    if not found or j.technician_id is distinct from t.id then
      return jsonb_build_object('action', 'unknown_job', 'ok', false, 'reply', 'Job ' || num || ' isn''t one of your jobs. Send "jobs" to see them.');
    end if;
  else
    select * into j from field.jobs x
     where x.tenant_id = p_tenant and x.technician_id = t.id and x.status not in ('completed', 'cancelled')
       and (x.status in ('on_site', 'travelling') or x.scheduled_start::date <= current_date)
     order by case x.status when 'on_site' then 0 when 'travelling' then 1 else 2 end, x.scheduled_start nulls last
     limit 1;
    if not found then
      return jsonb_build_object('action', 'no_job', 'ok', false, 'reply', 'You have no open job right now. Send "jobs" to see today''s list, or add #number.');
    end if;
  end if;

  act := case when low ~ '\m(done|finished|completed|complete|all done|job done)\M' then 'completed'
              when low ~ '\m(arrived|on site|at site|here now|i''m here|im here)\M' then 'on_site'
              when low ~ '\m(on my way|omw|on the way|leaving now|driving)\M' then 'travelling'
              when low ~ '\m(used|use|took)\M' then 'parts'
              else null end;
  if act is null then
    return jsonb_build_object('action', 'not_understood', 'ok', false, 'job_id', j.id,
      'reply', 'Sorry, I didn''t understand that. Send "help" for the words I know.');
  end if;

  -- parts first (also in a "done" message)
  for part in select * from field.wa_parse_parts(txt) loop
    hit := field.wa_find_item(p_tenant, part.phrase);
    best := hit->'best'; nxt := hit->'next';
    if best is null or (best->>'score')::numeric < 0.3 then
      skipped := skipped || (part.qty || ' ' || part.phrase || ' (no matching stock item)');
    elsif nxt is not null and (best->>'score')::numeric - (nxt->>'score')::numeric < 0.05 then
      skipped := skipped || (part.qty || ' ' || part.phrase || ' (did you mean ' || (best->>'name') || ' or ' || (nxt->>'name') || '?)');
    else
      begin
        perform field.add_part(p_tenant, j.id, (best->>'id')::uuid, part.qty, null);
        done_parts := done_parts || (part.qty || ' x ' || (best->>'name'));
      exception when others then
        skipped := skipped || (part.qty || ' ' || (best->>'name') || ' (' || left(sqlerrm, 120) || ')');
      end;
    end if;
  end loop;

  if act = 'parts' then
    reply := field.label(j.number) || ': ' || coalesce('added ' || nullif(array_to_string(done_parts, ', '), ''), 'nothing added');
  elsif act = 'travelling' then
    eta := substring(low from '(\d{1,3})\s*(?:m|min|mins|minutes)?\s*$')::int;
    d := field.set_status(p_tenant, j.id, 'travelling', jsonb_build_object('eta_minutes', eta));
    reply := field.label(j.number) || ' ' || j.title || ': on the way' || coalesce(', about ' || eta || ' minutes', '') || '.';
  elsif act = 'on_site' then
    d := field.set_status(p_tenant, j.id, 'on_site', '{}');
    reply := field.label(j.number) || ' ' || j.title || ': arrived at ' || to_char(now() at time zone 'UTC', 'HH24:MI') || ' UTC.';
  else
    hrs := substring(low from '(\d+(?:\.\d+)?)\s*(?:h|hr|hrs|hour|hours)\M')::numeric;
    mins := coalesce(round(hrs * 60)::int, 0) + coalesce(substring(low from '(\d{1,4})\s*(?:m|min|mins|minutes)\M')::int, 0);
    d := field.set_status(p_tenant, j.id, 'completed', jsonb_build_object(
           'labour_minutes', nullif(mins, 0), 'work_summary', left(txt, 2000),
           'needs_return', low ~ '\m(come back|return|go back|revisit|not fixed)\M'));
    select * into j from field.jobs where id = j.id;
    reply := field.label(j.number) || ' ' || j.title || ': done, ' || coalesce(j.labour_minutes, 0) / 60 || 'h '
             || coalesce(j.labour_minutes, 0) % 60 || 'm labour'
             || coalesce('; parts ' || nullif(array_to_string(done_parts, ', '), ''), '')
             || case when j.invoice_id is not null then '. Invoice drafted for the office to check.' when j.invoice_note is not null then '. ' || j.invoice_note else '.' end
             || case when d->>'follow_up_id' is not null then ' Return visit booked.' else '' end;
  end if;
  if array_length(skipped, 1) > 0 then
    reply := reply || E'\nNot added: ' || array_to_string(skipped, '; ') || '.';
  end if;
  return jsonb_build_object('action', act, 'ok', act <> 'parts' or cardinality(done_parts) > 0, 'job_id', j.id, 'reply', reply);
exception when others then
  return jsonb_build_object('action', coalesce(act, 'error'), 'ok', false, 'job_id', j.id, 'reply', 'That didn''t go through: ' || left(sqlerrm, 200));
end $$;

-- Server (webhook): staff messages in a WhatsApp payload. Returns the replies to send.
create or replace function marketing.wa_srv_staff(p_key text, p_tenant uuid, p_payload jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare
  ch jsonb; msg jsonb; v_phone text; v_body text; v_id text; tech uuid; res jsonb; v_code text; n int;
  replies jsonb := '[]'::jsonb;
begin
  perform einvoice.require_server(p_key, null);
  if jsonb_typeof(p_payload->'entry') is distinct from 'array' then return replies; end if;
  for ch in select c->'value' from jsonb_array_elements(p_payload->'entry') e,
              jsonb_array_elements(case when jsonb_typeof(e->'changes') = 'array' then e->'changes' else '[]'::jsonb end) c loop
    for msg in select * from jsonb_array_elements(case when jsonb_typeof(ch->'messages') = 'array' then ch->'messages' else '[]'::jsonb end) loop
      continue when msg->>'type' is distinct from 'text' or coalesce(msg->>'id', '') = '';
      v_phone := marketing.wa_phone('+' || coalesce(msg->>'from', ''), null);
      v_body := left(btrim(coalesce(msg->'text'->>'body', '')), 2000);
      v_id := left(msg->>'id', 200);
      continue when v_phone is null or v_body = '' or marketing.wa_is_stop(v_body);

      v_code := substring(v_body from '(?i)^\s*link\s+(\d{6})\s*$');
      if v_code is not null and (select count(*) from field.wa_log g where g.tenant_id = p_tenant and g.phone = v_phone
                                   and g.action in ('link_failed', 'link_locked') and g.created_at > now() - interval '1 hour') >= 5 then
        res := jsonb_build_object('action', 'link_locked', 'ok', false, 'reply', 'Too many wrong codes from this phone. Try again in an hour.');
      elsif v_code is not null then
        select c.technician_id into tech from field.wa_link_codes c
         where c.tenant_id = p_tenant and c.code = v_code and c.expires_at > now();
        if tech is null then
          res := jsonb_build_object('action', 'link_failed', 'ok', false, 'reply', 'That code is wrong or has run out. Make a new one in ErpJoy: Field > Today > WhatsApp.');
        else
          delete from field.wa_links where tenant_id = p_tenant and (technician_id = tech or phone = v_phone);
          insert into field.wa_links (tenant_id, technician_id, phone) values (p_tenant, tech, v_phone);
          delete from field.wa_link_codes where tenant_id = p_tenant and technician_id = tech;
          res := jsonb_build_object('action', 'linked', 'ok', true, 'reply', 'Linked. Send "help" to see what you can do from here.');
        end if;
      else
        select l.technician_id into tech from field.wa_links l where l.tenant_id = p_tenant and l.phone = v_phone;
        continue when tech is null;   -- customers and strangers: not a staff message
        res := field.wa_run(p_tenant, tech, v_body);
      end if;

      insert into field.wa_log (tenant_id, wa_id, phone, technician_id, job_id, body, action, reply, ok)
      values (p_tenant, v_id, v_phone, tech, nullif(res->>'job_id', '')::uuid, v_body, res->>'action', res->>'reply', coalesce((res->>'ok')::boolean, false))
      on conflict (tenant_id, wa_id) do nothing;
      get diagnostics n = row_count;
      if n = 1 then   -- WhatsApp retries: answer each message once
        replies := replies || jsonb_build_object('to', v_phone, 'text', res->>'reply');
      end if;
      tech := null;
    end loop;
  end loop;
  return replies;
end $$;

-- Server: how to send a free-text reply for this company (only inside WhatsApp's 24-hour window, which a
-- reply to the staff member's own message always is)
create or replace function marketing.wa_srv_reply_context(p_key text, p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare c marketing.wa_connections;
begin
  perform einvoice.require_server(p_key, null);
  select * into c from marketing.wa_connections where tenant_id = p_tenant;
  if not found or public.is_test_company(p_tenant) then return null; end if;
  return jsonb_build_object('provider', coalesce(c.provider, 'meta'), 'phone_number_id', c.phone_number_id, 'vendor_uid', c.vendor_uid,
    'token', (select s.decrypted_secret from vault.decrypted_secrets s where s.id = c.token_secret_id));
end $$;

revoke all on function field.wa_link_code(uuid), field.wa_unlink(uuid), field.wa_door(uuid) from public, anon;
grant execute on function field.wa_link_code(uuid), field.wa_unlink(uuid), field.wa_door(uuid) to authenticated;
revoke all on function field.wa_parse_parts(text), field.wa_find_item(uuid, text), field.wa_run(uuid, uuid, text) from public, anon, authenticated;
-- reached through lib/serverRpc (anon key + the messaging server key, checked by einvoice.require_server)
revoke all on function marketing.wa_srv_staff(text, uuid, jsonb), marketing.wa_srv_reply_context(text, uuid) from public, authenticated;
grant execute on function marketing.wa_srv_staff(text, uuid, jsonb), marketing.wa_srv_reply_context(text, uuid) to anon;
