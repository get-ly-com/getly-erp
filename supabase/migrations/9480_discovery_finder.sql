-- 9480 Discovery finder: ask in plain words, find lookalikes, set up from a website, customer segments,
-- yes/no checks answered from each company's own website, and sorted replies with results per segment.
--
-- All web reading still runs through discovery.research_runs, so the search and spend caps of 151 hold for the new
-- kinds of run as well. Nothing here sends an email: sequences keep their Send step in the CRM outbox.
-- Replies are sorted by rules (no AI), from the shared inbox (802); replies seen only in Gmail or Outlook have a
-- subject but no text, so those are sorted by a person.
-- Additive only, except the list of allowed run modes. Undo: supabase/rollback/9480_discovery_finder_down.sql

-- ---------------------------------------------------------------- tables
create table if not exists discovery.segments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 80),
  who text not null check (length(btrim(who)) between 1 and 600),
  why text check (length(why) <= 400),
  fit int check (fit between 0 and 100),
  active boolean not null default true,
  created_by uuid,
  created_at timestamptz not null default now()
);
create unique index if not exists segments_tenant_name_key on discovery.segments (tenant_id, lower(btrim(name)));

alter table discovery.research_runs add column if not exists ask text check (length(ask) <= 500);
alter table discovery.research_runs add column if not exists segment_id uuid references discovery.segments(id) on delete set null;
alter table discovery.research_runs drop constraint if exists research_runs_mode_check;
alter table discovery.research_runs add constraint research_runs_mode_check
  check (mode in ('research', 'watch', 'new', 'ask', 'similar', 'setup', 'check'));
alter table discovery.prospects add column if not exists segment_id uuid references discovery.segments(id) on delete set null;
create index if not exists prospects_segment_idx on discovery.prospects (segment_id) where segment_id is not null;
create index if not exists research_runs_segment_idx on discovery.research_runs (segment_id) where segment_id is not null;

-- Which companies a search returned, also the ones Discovery already knew
create table if not exists discovery.run_hits (
  run_id uuid not null references discovery.research_runs(id) on delete cascade,
  prospect_id uuid not null references discovery.prospects(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  primary key (run_id, prospect_id)
);
create index if not exists run_hits_prospect_idx on discovery.run_hits (prospect_id);
create index if not exists run_hits_tenant_idx on discovery.run_hits (tenant_id);

create table if not exists discovery.checks (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  question text not null check (length(btrim(question)) between 5 and 200),
  sort int not null default 0,
  created_at timestamptz not null default now()
);
create index if not exists checks_tenant_idx on discovery.checks (tenant_id, sort);

create table if not exists discovery.check_answers (
  prospect_id uuid not null references discovery.prospects(id) on delete cascade,
  check_id uuid not null references discovery.checks(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  answer text not null check (answer in ('yes', 'no', 'unknown')),
  note text check (length(note) <= 300),
  source_url text check (length(source_url) <= 1000),
  checked_at timestamptz not null default now(),
  primary key (prospect_id, check_id),
  check (answer = 'unknown' or source_url ~ '^https?://[^\s]+$')
);
create index if not exists check_answers_check_idx on discovery.check_answers (check_id);
create index if not exists check_answers_tenant_idx on discovery.check_answers (tenant_id);

-- What a person decided about a reply. message_id ties the decision to the message it was made on, so a newer
-- message from the same person is sorted afresh.
create table if not exists discovery.reply_marks (
  email_id uuid primary key references crm.emails(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  message_id uuid,
  kind text check (kind in ('interested', 'question', 'later', 'not_interested', 'wrong_person', 'out_of_office', 'unsubscribe', 'other')),
  handled_at timestamptz,
  marked_by uuid,
  updated_at timestamptz not null default now()
);
create index if not exists reply_marks_tenant_idx on discovery.reply_marks (tenant_id);

alter table discovery.settings add column if not exists booking_link text
  check (booking_link is null or (length(booking_link) <= 500 and booking_link ~ '^https://[^\s<>"]+$'));

create index if not exists email_messages_from_idx on chat.email_messages (tenant_id, lower(btrim(from_address)), created_at desc) where kind = 'inbound';

alter table discovery.segments enable row level security;
alter table discovery.run_hits enable row level security;
alter table discovery.checks enable row level security;
alter table discovery.check_answers enable row level security;
alter table discovery.reply_marks enable row level security;
revoke all on discovery.segments, discovery.run_hits, discovery.checks, discovery.check_answers, discovery.reply_marks from public, anon, authenticated;

-- ---------------------------------------------------------------- helpers (internal)
create or replace function discovery.require_reader(p_tenant uuid)
returns text language plpgsql stable security definer set search_path to '' as $$
declare r text;
begin
  select role into r from public.tenant_members where tenant_id = p_tenant and user_id = auth.uid();
  if r is null then raise exception 'Not found'; end if;
  return r;
end $$;

-- Only what the person wrote: the quoted email under a reply holds our own words (and our unsubscribe line)
create or replace function discovery.reply_text(p_body text)
returns text language sql immutable set search_path to '' as $$
  select btrim(regexp_replace(regexp_replace(left(coalesce(p_body, ''), 20000), '\r', '', 'g'),
    '(^|\n)[ \t]*(>|On [^\n]{5,200}\n?[^\n]{0,120}wrote:|-{2,}[ \t]*Original Message|_{10,}|From:[ \t]).*$', '', 'i'), E' \n\t')
$$;

-- Sorts a reply by its words. English only; anything unclear is 'other' and a person decides.
create or replace function discovery.sort_reply(p_subject text, p_body text)
returns text language plpgsql immutable set search_path to '' as $$
declare s text := replace(coalesce(p_subject, ''), '’', ''''); b text := replace(discovery.reply_text(p_body), '’', '''');
begin
  if b ~* '\m(unsubscribe|opt(ed)?[ -]?out|remove (me|us|my|our)|take (me|us) off|stop (e-?mailing|contacting|sending|messaging)|(do not|don''t) (e-?mail|contact|message) (me|us))\M'
     or b ~* '^stop[.! ]*$' then return 'unsubscribe'; end if;
  if s ~* '(automatic reply|auto[ -]?reply|out of (the )?office|abwesenheit|absence du bureau)'
     or b ~* '\m(out of (the )?office|on (annual|maternity|paternity|parental|sick) leave|(away|on (leave|holiday|vacation)) (until|till|from)|limited access to (my )?e-?mails?)\M' then
    return 'out_of_office'; end if;
  if b = '' then return null; end if;
  if b ~* '\m(wrong (person|contact|address)|no longer (works?|with|employed)|left the (company|business)|not the right (person|contact))\M' then return 'wrong_person'; end if;
  if b ~* '\m(not (be )?(really |currently )?interested|(n''t|not) (be )?of interest|no interest|no,? thank(s| you)|not for us|not a (good )?fit|(already|we) (have|use) (a|an|our)( own)? (system|supplier|provider|solution|software)|(do not|don''t) need)\M'
     or b ~* '\w+n''t (be )?(really |currently )?interested' then return 'not_interested'; end if;
  if b ~* '\m(not right now|not now|maybe later|bad time|not a good time|(get|come|check|circle) back|(next|later this) (month|quarter|year)|in (a few|two|three|six|\d{1,2}) (weeks|months)|after (the )?(new year|ramadan|eid|summer|holidays))\M' then return 'later'; end if;
  if b ~* '\m(interested|sounds (good|great|interesting)|let''?s (talk|chat|meet|speak)|call me|ring me|send (me|us|it|over|more)|tell (me|us) more|more (info|information|details)|(book|arrange|schedule|set up) (a|an|the)|a demo|happy to (talk|chat|meet|speak)|pricing|price|how much|yes,? please)\M' then return 'interested'; end if;
  if b ~ '\?' then return 'question'; end if;
  return 'other';
end $$;

-- One row per person from Discovery who answered: their latest answered email and the message that counts.
-- An automatic answer never hides a real one, and a request to stop is shown until someone has dealt with it.
create or replace function discovery.reply_rows(p_tenant uuid)
returns table (email_id uuid, contact_id uuid, prospect_id uuid, person text, address text, company text, our_subject text,
               subject text, body text, message_id uuid, thread_id uuid, source text, replied_at timestamptz, kind text, by_person boolean, handled_at timestamptz)
language sql stable security definer set search_path to '' as $$
  select x.id, x.contact_id, x.prospect_id, x.name, x.to_address, x.company, x.subject, coalesce(msg.subject, ev.subject),
         discovery.reply_text(msg.body), msg.id, msg.thread_id, x.reply_source, coalesce(msg.created_at, x.replied_at),
         coalesce(mk.kind, discovery.sort_reply(coalesce(msg.subject, ev.subject), msg.body)), mk.kind is not null, mk.handled_at
    from (select distinct on (m.contact_id) m.id, m.contact_id, dc.prospect_id, ct.name, m.to_address, dc.company, m.subject, m.reply_source, m.replied_at, m.sent_at
            from crm.emails m
            join lateral (select coalesce(c.prospect_id, (select p.id from discovery.prospects p where p.tenant_id = p_tenant and p.domain = c.domain)) prospect_id, c.company from discovery.contacts c
                           where c.tenant_id = p_tenant and c.crm_contact_id = m.contact_id order by (c.prospect_id is null), c.created_at limit 1) dc on true
            join crm.contacts ct on ct.id = m.contact_id
           where m.tenant_id = p_tenant and m.status = 'sent' and m.replied_at is not null
           order by m.contact_id, m.sent_at desc) x
    left join lateral (select q.id, q.thread_id, q.subject, q.body, q.created_at from chat.email_messages q
                        where q.tenant_id = p_tenant and q.kind = 'inbound' and lower(btrim(q.from_address)) = lower(btrim(x.to_address))
                          and q.created_at >= x.sent_at at time zone 'UTC'
                        order by (discovery.sort_reply(q.subject, q.body) = 'unsubscribe' and not exists
                            (select 1 from discovery.reply_marks w where w.message_id = q.id and w.handled_at is not null)) desc nulls last,
                          (discovery.sort_reply(q.subject, q.body) is not distinct from 'out_of_office'), q.created_at desc limit 1) msg on true
    left join lateral (select e.subject from crm.email_events e where e.email_id = x.id and e.kind = 'replied' order by e.created_at desc limit 1) ev on true
    left join discovery.reply_marks mk on mk.email_id = x.id and mk.message_id is not distinct from msg.id
$$;

-- ---------------------------------------------------------------- searches, setup and checks
-- Starts a run that reads the web. Budget is checked and the run is logged before any model call.
--   ask      p_ask = what to look for in plain words        similar  p_ask = one to three customer websites
--   setup    p_ask = your own website                       check    p_prospects = who to check (empty = the next 8)
create or replace function discovery.find_start(p_tenant uuid, p_kind text, p_ask text default null, p_segment uuid default null, p_prospects uuid[] default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  prof discovery.profiles; s discovery.settings; seg discovery.segments; b jsonb; n int; v_run uuid;
  v_ask text := nullif(left(btrim(coalesce(p_ask, '')), 500), ''); v_todo jsonb := '[]'; v_checks jsonb := '[]'; v_whole boolean := false;
begin
  perform discovery.require_writer(p_tenant);
  if p_kind is null or p_kind not in ('ask', 'similar', 'setup', 'check') then raise exception 'Unknown kind of run'; end if;
  if coalesce(demo.is_demo_tenant(p_tenant), false) then
    return jsonb_build_object('skipped', true, 'message', 'The demo company doesn’t search the web. In your own company, this finds real prospects.');
  end if;
  select * into prof from discovery.profiles where tenant_id = p_tenant;
  if p_segment is not null then
    select * into seg from discovery.segments where id = p_segment and tenant_id = p_tenant;
    if seg.id is null then raise exception 'Segment not found'; end if;
  end if;
  if p_kind = 'ask' and v_ask is null then v_ask := left(seg.who, 500); v_whole := true; end if;
  if p_kind <> 'check' and v_ask is null then
    raise exception '%', case when p_kind = 'ask' then 'Say who you are looking for' else 'Enter a website, like acme.com' end;
  end if;

  if p_kind = 'check' then
    select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'question', c.question) order by c.sort, c.created_at), '[]') into v_checks
      from discovery.checks c where c.tenant_id = p_tenant;
    if v_checks = '[]'::jsonb then raise exception 'Add a question to check first'; end if;
    select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'company', t.company, 'domain', t.d)), '[]') into v_todo from (
      select p.id, p.company, coalesce(p.domain, discovery.clean_domain(p.website)) d from discovery.prospects p
       where p.tenant_id = p_tenant and p.status in ('new', 'scored') and coalesce(p.domain, discovery.clean_domain(p.website)) is not null
         and case when coalesce(cardinality(p_prospects), 0) > 0 then p.id = any (p_prospects)
             else exists (select 1 from discovery.checks c where c.tenant_id = p_tenant
               and not exists (select 1 from discovery.check_answers a where a.prospect_id = p.id and a.check_id = c.id)) end
       order by p.score desc nulls last, p.created_at desc limit 8) t;
    if v_todo = '[]'::jsonb then raise exception 'Every company with a website has been checked already'; end if;
  end if;

  update discovery.research_runs set status = 'failed', finished_at = now(), error = 'Didn’t finish in time'
   where tenant_id = p_tenant and status = 'running' and started_at < now() - interval '15 minutes';
  perform pg_advisory_xact_lock(hashtext('discovery-research:' || p_tenant));
  if exists (select 1 from discovery.research_runs where tenant_id = p_tenant and status = 'running') then
    raise exception 'Research is already running. Give it a minute or two';
  end if;
  select * into s from discovery.settings where tenant_id = p_tenant;
  b := discovery.budget(p_tenant);
  -- Setup and checks read pages and never search; they hold back the price of one or two searches while they run
  n := least((b->>'searches_left')::int, case p_kind when 'setup' then 1 when 'check' then 2 else least((b->>'run_searches')::int, 20) end);
  if n < 1 then
    raise exception 'Today’s research budget is used up (% of % searches, $% of $% this month). It resets tomorrow, or an owner can raise the caps',
      b->>'searches_today', b->>'daily_search_cap', b->>'spent_this_month', b->>'monthly_spend_cap';
  end if;
  insert into discovery.research_runs (tenant_id, mode, trigger, max_searches, started_by, ask, segment_id)
  values (p_tenant, p_kind, 'manual', n, auth.uid(), v_ask, seg.id) returning id into v_run;
  return jsonb_build_object('run', v_run, 'mode', p_kind, 'max_searches', n, 'ask', coalesce(v_ask, ''), 'segment', case when v_whole then '' else coalesce(seg.who, '') end,
    'company', (select name from public.tenants where id = p_tenant),
    'offer', coalesce(prof.offer, ''), 'ideal_customer', coalesce(prof.ideal_customer, ''),
    'countries', coalesce(to_jsonb(s.countries), '[]'), 'languages', coalesce(to_jsonb(s.languages), '[]'),
    'known', coalesce((select jsonb_agg(d) from (select coalesce(domain, discovery.clean_domain(website)) d from discovery.prospects
        where tenant_id = p_tenant and coalesce(domain, discovery.clean_domain(website)) is not null order by created_at desc limit 200) x), '[]'),
    'watched', '[]'::jsonb, 'checks', v_checks, 'todo', v_todo);
end $$;

-- Saves a search through research_finish (same source rules and duplicate check), then notes what it returned
create or replace function discovery.find_finish(p_tenant uuid, p_run uuid, p_searches int, p_fetches int, p_cost numeric, p_queries jsonb, p_items jsonb, p_error text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r discovery.research_runs; saved jsonb;
begin
  saved := discovery.research_finish(p_tenant, p_run, p_searches, p_fetches, p_cost, p_queries, p_items, p_error);
  select * into r from discovery.research_runs where id = p_run and tenant_id = p_tenant;
  if p_error is null and jsonb_typeof(p_items) = 'array' then
    insert into discovery.run_hits (run_id, prospect_id, tenant_id)
    select distinct p_run, p.id, p_tenant from jsonb_array_elements(p_items) it
      join discovery.prospects p on p.tenant_id = p_tenant and p.domain = discovery.clean_domain(coalesce(nullif(it->>'domain', ''), it->>'website'))
     where p.status <> 'dismissed' and (p.last_checked_at = now() or exists (select 1 from discovery.evidence e where e.prospect_id = p.id and e.run_id = p_run))
    on conflict do nothing;
    if r.segment_id is not null then
      update discovery.prospects p set segment_id = r.segment_id
       where p.tenant_id = p_tenant and p.segment_id is null and exists (select 1 from discovery.run_hits h where h.run_id = p_run and h.prospect_id = p.id);
    end if;
  end if;
  return saved || jsonb_build_object('hits', (select count(*) from discovery.run_hits where run_id = p_run));
end $$;

-- p_answers: [{prospect, check, answer, note, url}]. A yes or no counts only with a page on the company's own website.
create or replace function discovery.check_finish(p_tenant uuid, p_run uuid, p_fetches int, p_cost numeric, p_answers jsonb, p_error text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare a record; v_ok boolean; n int := 0; v_answer text;
begin
  perform discovery.require_writer(p_tenant);
  if not exists (select 1 from discovery.research_runs where id = p_run and tenant_id = p_tenant and mode = 'check') then raise exception 'Run not found'; end if;
  perform discovery.research_finish(p_tenant, p_run, 0, p_fetches, p_cost, '[]', '[]', p_error);
  for a in
    select distinct on (p.id, c.id) p.id pid, c.id cid, coalesce(p.domain, discovery.clean_domain(p.website)) d,
           x->>'answer' answer, left(btrim(x->>'note'), 300) note, left(btrim(x->>'url'), 1000) url
      from jsonb_array_elements(case when jsonb_typeof(p_answers) = 'array' then p_answers else '[]' end) x
      join discovery.prospects p on p.tenant_id = p_tenant and p.id::text = x->>'prospect'
      join discovery.checks c on c.tenant_id = p_tenant and c.id::text = x->>'check'
     order by p.id, c.id limit 100
  loop
    v_ok := coalesce(a.url, '') ~ '^https?://[^\s]+$'
      and (discovery.clean_domain(a.url) = a.d or right(discovery.clean_domain(a.url), length(a.d) + 1) = '.' || a.d);
    v_answer := case when v_ok and a.answer in ('yes', 'no') then a.answer else 'unknown' end;
    insert into discovery.check_answers (prospect_id, check_id, tenant_id, answer, note, source_url)
    values (a.pid, a.cid, p_tenant, v_answer, nullif(a.note, ''), case when v_ok then a.url end)
    on conflict (prospect_id, check_id) do update set answer = excluded.answer, note = excluded.note, source_url = excluded.source_url, checked_at = now();
    n := n + 1;
  end loop;
  return jsonb_build_object('answers', n);
end $$;

-- ---------------------------------------------------------------- segments and questions
create or replace function discovery.save_segment(p_tenant uuid, p_segment uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid; v_name text := left(btrim(coalesce(p_data->>'name', '')), 80); v_who text := left(btrim(coalesce(p_data->>'who', '')), 600);
begin
  perform discovery.require_writer(p_tenant);
  if v_name = '' or v_who = '' then raise exception 'Give the segment a name and say who is in it'; end if;
  if exists (select 1 from discovery.segments where tenant_id = p_tenant and lower(btrim(name)) = lower(v_name) and id is distinct from p_segment) then
    raise exception 'You already have a segment called %', v_name;
  end if;
  if p_segment is null then
    if (select count(*) from discovery.segments where tenant_id = p_tenant) >= 20 then raise exception 'You can keep up to 20 segments. Remove one first'; end if;
    insert into discovery.segments (tenant_id, name, who, why, fit, created_by)
    values (p_tenant, v_name, v_who, nullif(left(btrim(p_data->>'why'), 400), ''),
      case when (p_data->>'fit') ~ '^\d{1,3}$' then least((p_data->>'fit')::int, 100) end, auth.uid()) returning id into v_id;
  else
    update discovery.segments set name = v_name, who = v_who, active = coalesce((p_data->>'active')::boolean, active)
     where id = p_segment and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Segment not found'; end if;
  end if;
  return v_id;
end $$;

create or replace function discovery.remove_segment(p_tenant uuid, p_segment uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
  perform discovery.require_writer(p_tenant);
  delete from discovery.segments where id = p_segment and tenant_id = p_tenant;
  if not found then raise exception 'Segment not found'; end if;
end $$;

-- The full list of questions, in order. A reworded question is a new question, so its old answers go.
create or replace function discovery.save_checks(p_tenant uuid, p_questions text[])
returns void language plpgsql security definer set search_path to '' as $$
declare v text[];
begin
  perform discovery.require_writer(p_tenant);
  select coalesce(array_agg(q order by o), '{}') into v from (
    select distinct on (lower(btrim(q))) btrim(q) q, o from unnest(p_questions) with ordinality t(q, o) where btrim(coalesce(q, '')) <> '' order by lower(btrim(q)), o) x;
  if cardinality(v) > 5 then raise exception 'You can check up to 5 questions'; end if;
  if exists (select 1 from unnest(v) q where length(q) not between 5 and 200) then raise exception 'Keep each question between 5 and 200 characters'; end if;
  perform pg_advisory_xact_lock(hashtext('discovery-checks:' || p_tenant));
  delete from discovery.checks where tenant_id = p_tenant and question <> all (v);
  update discovery.checks c set sort = array_position(v, c.question) where c.tenant_id = p_tenant;
  insert into discovery.checks (tenant_id, question, sort)
  select p_tenant, q, o from unnest(v) with ordinality t(q, o) where not exists (select 1 from discovery.checks c where c.tenant_id = p_tenant and c.question = q);
end $$;

create or replace function discovery.save_booking_link(p_tenant uuid, p_link text)
returns void language plpgsql security definer set search_path to '' as $$
declare v text := nullif(btrim(coalesce(p_link, '')), '');
begin
  perform discovery.require_writer(p_tenant);
  if v is not null and (v !~ '^https://[^\s<>"]+$' or length(v) > 500) then raise exception 'Enter a full link that starts with https://'; end if;
  insert into discovery.settings (tenant_id, booking_link) values (p_tenant, v)
  on conflict (tenant_id) do update set booking_link = excluded.booking_link, updated_at = now();
end $$;

-- ---------------------------------------------------------------- reads
-- Segments with their results, questions, answers, and the companies the latest search returned
create or replace function discovery.finder(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_last discovery.research_runs;
begin
  perform discovery.require_reader(p_tenant);
  select * into v_last from discovery.research_runs where tenant_id = p_tenant and mode in ('ask', 'similar') and status = 'done' order by started_at desc limit 1;
  return jsonb_build_object(
    'segments', coalesce((
      with rp as materialized (select * from discovery.reply_rows(p_tenant)),
      people as materialized (select coalesce(dc.prospect_id, p.id) prospect_id, dc.email, dc.crm_contact_id from discovery.contacts dc
         left join discovery.prospects p on dc.prospect_id is null and p.tenant_id = p_tenant and p.domain = dc.domain where dc.tenant_id = p_tenant),
      sent as materialized (select distinct q.prospect_id from people q
         join crm.emails m on m.contact_id = q.crm_contact_id and m.tenant_id = p_tenant and m.status = 'sent' where q.prospect_id is not null)
      select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'who', g.who, 'why', g.why, 'fit', g.fit, 'active', g.active,
          'found', t.found, 'with_email', t.with_email, 'emailed', t.emailed, 'replied', t.replied, 'hot', t.hot,
          'spent', (select coalesce(round(sum(r.cost_estimate), 2), 0) from discovery.research_runs r where r.tenant_id = p_tenant and r.segment_id is not distinct from g.id))
          order by (g.id is null), g.active desc, g.fit desc nulls last, g.name)
        from (select id, name, who, why, fit, active from discovery.segments where tenant_id = p_tenant
              union all select null, 'No segment', '', null, null, true) g
        cross join lateral (select count(*) found, count(*) filter (where coalesce(p.contact_email, '') <> '' or p.id in (select q.prospect_id from people q where q.prospect_id is not null and coalesce(q.email, '') <> '')) with_email,
            count(*) filter (where p.id in (select prospect_id from sent)) emailed,
            count(*) filter (where exists (select 1 from rp where rp.prospect_id = p.id and rp.kind is distinct from 'out_of_office')) replied,
            count(*) filter (where exists (select 1 from rp where rp.prospect_id = p.id and rp.kind in ('interested', 'question'))) hot
          from discovery.prospects p where p.tenant_id = p_tenant and p.status <> 'dismissed' and p.segment_id is not distinct from g.id) t), '[]'),
    'checks', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'question', c.question) order by c.sort, c.created_at) from discovery.checks c where c.tenant_id = p_tenant), '[]'),
    'answers', coalesce((select jsonb_object_agg(x.prospect_id, x.a) from (
      select ca.prospect_id, jsonb_object_agg(ca.check_id, jsonb_build_object('answer', ca.answer, 'note', ca.note, 'url', ca.source_url)) a
        from discovery.check_answers ca where ca.tenant_id = p_tenant group by ca.prospect_id) x), '{}'),
    'unchecked', (select count(*) from discovery.prospects p where p.tenant_id = p_tenant and p.status in ('new', 'scored')
        and coalesce(p.domain, discovery.clean_domain(p.website)) is not null
        and exists (select 1 from discovery.checks c where c.tenant_id = p_tenant
          and not exists (select 1 from discovery.check_answers a where a.prospect_id = p.id and a.check_id = c.id))),
    'prospect_segments', coalesce((select jsonb_object_agg(p.id, p.segment_id) from discovery.prospects p where p.tenant_id = p_tenant and p.segment_id is not null and p.status <> 'dismissed'), '{}'),
    'last_search', case when v_last.id is not null then jsonb_build_object('mode', v_last.mode, 'ask', v_last.ask, 'at', v_last.started_at,
        'prospects', coalesce((select jsonb_agg(h.prospect_id) from discovery.run_hits h where h.run_id = v_last.id), '[]'),
        -- The page lists the best 300 prospects; what was just found shows even when it ranks below them
        'rows', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'company', p.company, 'website', p.website, 'signal', p.signal, 'link', p.link, 'status', p.status,
            'score', p.score, 'reason', p.reason, 'lead_id', p.lead_id, 'created_at', p.created_at, 'source', null) order by p.score desc nulls last, p.company)
          from discovery.run_hits h join discovery.prospects p on p.id = h.prospect_id where h.run_id = v_last.id and p.status <> 'dismissed'), '[]')) end);
end $$;

create or replace function discovery.replies(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_link text;
begin
  perform discovery.require_reader(p_tenant);
  select booking_link into v_link from discovery.settings where tenant_id = p_tenant;
  return jsonb_build_object(
    'booking_link', v_link,
    -- The company's own online booking page, when it is on and has something to book
    'booking_path', (select '/book/' || s.booking_key from scheduler.settings s where s.tenant_id = p_tenant and s.booking_enabled
        and exists (select 1 from scheduler.services v where v.tenant_id = p_tenant and v.is_active)),
    'replies', coalesce((select jsonb_agg(jsonb_build_object('email', r.email_id, 'contact', r.contact_id, 'person', r.person, 'address', r.address,
        'company', r.company, 'our_subject', r.our_subject, 'subject', r.subject, 'text', left(r.body, 2000), 'source', r.source,
        'at', r.replied_at, 'kind', r.kind, 'by_person', r.by_person, 'handled', r.handled_at is not null,
        'segment', (select g.name from discovery.prospects p join discovery.segments g on g.id = p.segment_id where p.id = r.prospect_id),
        'opted_out', crm.sequence_suppressed(p_tenant, r.contact_id)) order by r.replied_at desc)
      from (select * from discovery.reply_rows(p_tenant) order by replied_at desc limit 200) r), '[]'));
end $$;

-- sort: a person corrects the kind    done / reopen: off or back on the list
-- opt_out: never email this address again    carry_on: the sequence goes on after an out-of-office answer
create or replace function discovery.reply_action(p_tenant uuid, p_email uuid, p_action text, p_kind text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r record; n int := 0; v_since timestamptz;
begin
  perform discovery.require_writer(p_tenant);
  perform 1 from crm.emails where id = p_email and tenant_id = p_tenant for update;
  select * into r from discovery.reply_rows(p_tenant) x where x.email_id = p_email;
  if r.email_id is null then raise exception 'Reply not found'; end if;
  if p_action = 'sort' then
    if p_kind is null or p_kind not in ('interested', 'question', 'later', 'not_interested', 'wrong_person', 'out_of_office', 'unsubscribe', 'other') then
      raise exception 'Choose a kind of reply from the list'; end if;
  elsif p_action = 'opt_out' then
    if marketing.norm_email(r.address) is null then raise exception 'That email address isn’t valid'; end if;
    insert into marketing.consents (tenant_id, channel, address, status, source, name, changed_by)
    values (p_tenant, 'email', marketing.norm_email(r.address), 'unsubscribed', 'Asked in a reply to Discovery outreach', left(r.person, 200), auth.uid())
    on conflict (tenant_id, channel, address) do update set
      status = case when marketing.consents.status = 'bounced' then 'bounced' else 'unsubscribed' end,
      source = excluded.source, changed_by = excluded.changed_by, updated_at = now();
    update crm.sequence_enrollments set status = 'unsubscribed', stop_reason = 'Asked not to be emailed', next_run_at = null, updated_at = now()
     where tenant_id = p_tenant and contact_id = r.contact_id and status in ('active', 'paused', 'replied');
  elsif p_action = 'carry_on' then
    if r.kind is distinct from 'out_of_office' then raise exception 'Only an out-of-office answer can go back into its sequence'; end if;
    -- Without the message itself a second answer couldn’t be told from the first, and the sequence would run on past it
    if r.message_id is null then raise exception 'This answer was seen in a mailbox, not the shared inbox. Add the person to a sequence again in CRM'; end if;
    if exists (select 1 from chat.email_messages q join crm.emails m on m.id = p_email
                where q.tenant_id = p_tenant and q.kind = 'inbound' and q.id <> r.message_id and lower(btrim(q.from_address)) = lower(btrim(r.address))
                  and q.created_at >= m.sent_at at time zone 'UTC' and discovery.sort_reply(q.subject, q.body) is distinct from 'out_of_office') then
      raise exception 'This person also wrote something else. Read it in the inbox before you carry on'; end if;
    if crm.sequence_suppressed(p_tenant, r.contact_id) then raise exception 'This contact has unsubscribed from email'; end if;
    with back as (update crm.sequence_enrollments set status = 'active', stop_reason = null, next_run_at = now() + interval '3 days', updated_at = now()
       where tenant_id = p_tenant and contact_id = r.contact_id and status = 'replied' and stop_reason = 'Replied by email' returning enrolled_at)
    select count(*), min(enrolled_at) into n, v_since from back;
    if n = 0 then raise exception 'There is no sequence to carry on with for this person'; end if;
    -- Each automatic answer marked one email as replied. Clear them all, or the sequence would stop on an older one;
    -- a real answer marks its email again and stops the sequence then.
    update crm.emails set replied_at = null, reply_source = null where tenant_id = p_tenant and contact_id = r.contact_id and (id = p_email or replied_at >= v_since);
    return jsonb_build_object('action', p_action, 'sequences', n);
  elsif p_action not in ('done', 'reopen') or p_action is null then
    raise exception 'Unknown action';
  end if;
  insert into discovery.reply_marks (email_id, tenant_id, message_id, kind, handled_at, marked_by)
  values (p_email, p_tenant, r.message_id,
    case p_action when 'sort' then p_kind when 'opt_out' then 'unsubscribe' else case when r.by_person then r.kind end end,
    case when p_action in ('done', 'opt_out') then now() when p_action = 'sort' then r.handled_at end, auth.uid())
  on conflict (email_id) do update set message_id = excluded.message_id, kind = excluded.kind, handled_at = excluded.handled_at,
    marked_by = excluded.marked_by, updated_at = now();
  return jsonb_build_object('action', p_action);
end $$;

revoke all on function discovery.require_reader(uuid), discovery.reply_text(text), discovery.sort_reply(text, text), discovery.reply_rows(uuid) from public, anon, authenticated;
revoke all on function discovery.find_start(uuid, text, text, uuid, uuid[]), discovery.find_finish(uuid, uuid, int, int, numeric, jsonb, jsonb, text),
  discovery.check_finish(uuid, uuid, int, numeric, jsonb, text), discovery.save_segment(uuid, uuid, jsonb), discovery.remove_segment(uuid, uuid),
  discovery.save_checks(uuid, text[]), discovery.save_booking_link(uuid, text), discovery.finder(uuid), discovery.replies(uuid),
  discovery.reply_action(uuid, uuid, text, text) from public, anon;
grant execute on function discovery.find_start(uuid, text, text, uuid, uuid[]), discovery.find_finish(uuid, uuid, int, int, numeric, jsonb, jsonb, text),
  discovery.check_finish(uuid, uuid, int, numeric, jsonb, text), discovery.save_segment(uuid, uuid, jsonb), discovery.remove_segment(uuid, uuid),
  discovery.save_checks(uuid, text[]), discovery.save_booking_link(uuid, text), discovery.finder(uuid), discovery.replies(uuid),
  discovery.reply_action(uuid, uuid, text, text) to authenticated;

-- The free plan's Discovery lock (9180) covers the new calls too
insert into sysadmin.module_calls (schema_name, name, kind, modules)
select 'discovery', n, 'f', array['discovery'] from unnest(array['find_start', 'find_finish', 'check_finish', 'save_segment', 'remove_segment',
  'save_checks', 'save_booking_link', 'finder', 'replies', 'reply_action']) n
on conflict (schema_name, name, kind) do update set modules = excluded.modules;
