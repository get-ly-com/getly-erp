-- 8280 Customer portal: help articles, community questions, look and feel, personal welcome, feedback, usage report,
-- and a phone-readiness check.
--
-- Staff-side management only. Everything is tenant scoped; RLS lets members read their own company's rows and all
-- writes go through the SECURITY DEFINER functions below (owners and admins edit settings; any member can answer,
-- moderate feedback or write articles). No anon access. Rules only, no AI:
--   article helpfulness   helpful votes / all votes; flagged "needs work" under 50% with 5+ votes
--   unanswered questions  open 2+ days with no answer
--   portal score (0-100)  25 published articles>=5, 20 answer rate>=80%, 20 average rating>=4, 15 search success>=70%,
--                         20 phone ready (all phone checks pass); each part shown with its Why?
--   phone ready           big tap targets, short menu (<=6), light logo, phone layout switched on, font >= 15px
--   personal welcome      first matching rule by priority: customer group / new customer (<30 days) / owes money

create table if not exists crm.cp_articles (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  title text not null check (length(title) between 3 and 200),
  body text not null default '' check (length(body) <= 20000),
  topic text not null default 'General' check (length(topic) <= 60),
  published boolean not null default false,
  views int not null default 0,
  helpful int not null default 0,
  not_helpful int not null default 0,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists cp_articles_tenant on crm.cp_articles (tenant_id, published);

create table if not exists crm.cp_questions (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  asked_by text not null default 'Customer' check (length(asked_by) <= 120),
  question text not null check (length(question) between 5 and 2000),
  status text not null default 'open' check (status in ('open', 'answered', 'hidden')),
  created_at timestamptz not null default now()
);
create index if not exists cp_questions_tenant on crm.cp_questions (tenant_id, status);

create table if not exists crm.cp_answers (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  question_id uuid not null references crm.cp_questions (id) on delete cascade,
  body text not null check (length(body) between 2 and 5000),
  by_staff boolean not null default true,
  best boolean not null default false,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists cp_answers_q on crm.cp_answers (question_id);

create table if not exists crm.cp_settings (
  tenant_id uuid primary key,
  brand_color text not null default '#2563eb' check (brand_color ~ '^#[0-9a-fA-F]{6}$'),
  logo_url text check (logo_url is null or (logo_url ~ '^https://' and length(logo_url) <= 500)),
  logo_kb int check (logo_kb is null or logo_kb between 0 and 100000),
  welcome text not null default 'Welcome to your account' check (length(welcome) <= 300),
  menu text[] not null default array['Orders', 'Invoices', 'Help', 'Questions', 'Feedback'],
  show_kb boolean not null default true,
  show_community boolean not null default true,
  show_feedback boolean not null default true,
  phone_layout boolean not null default true,
  big_buttons boolean not null default true,
  font_px int not null default 16 check (font_px between 12 and 24),
  updated_by uuid,
  updated_at timestamptz not null default now()
);

create table if not exists crm.cp_welcome_rules (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  name text not null check (length(name) between 2 and 120),
  match_kind text not null check (match_kind in ('group', 'new_customer', 'owes_money', 'everyone')),
  match_value text check (length(match_value) <= 120),
  message text not null check (length(message) between 2 and 500),
  article_id uuid references crm.cp_articles (id) on delete set null,
  priority int not null default 100 check (priority between 1 and 1000),
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create index if not exists cp_welcome_rules_tenant on crm.cp_welcome_rules (tenant_id, active, priority);

create table if not exists crm.cp_feedback (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null,
  customer_name text check (length(customer_name) <= 120),
  rating int not null check (rating between 1 and 5),
  comment text check (length(comment) <= 2000),
  area text not null default 'General' check (length(area) <= 60),
  status text not null default 'new' check (status in ('new', 'seen', 'acted')),
  reply text check (length(reply) <= 2000),
  created_at timestamptz not null default now()
);
create index if not exists cp_feedback_tenant on crm.cp_feedback (tenant_id, created_at desc);

create table if not exists crm.cp_events (
  id bigint generated always as identity primary key,
  tenant_id uuid not null,
  kind text not null check (kind in ('visit', 'search', 'search_miss', 'article_view', 'question', 'feedback')),
  device text not null default 'desktop' check (device in ('desktop', 'phone', 'tablet')),
  detail text check (length(detail) <= 200),
  at timestamptz not null default now()
);
create index if not exists cp_events_tenant on crm.cp_events (tenant_id, at desc);

do $$
declare t text;
begin
  foreach t in array array['cp_articles', 'cp_questions', 'cp_answers', 'cp_settings', 'cp_welcome_rules', 'cp_feedback', 'cp_events'] loop
    execute format('alter table crm.%I enable row level security', t);
    execute format('revoke all on crm.%I from public, anon, authenticated', t);
    execute format('grant select on crm.%I to authenticated', t);
    execute format('drop policy if exists %I on crm.%I', t || '_read', t);
    execute format('create policy %I on crm.%I for select to authenticated using (exists (select 1 from public.tenant_members m '
      || 'where m.tenant_id = %I.tenant_id and m.user_id = (select auth.uid())))', t || '_read', t, t);
  end loop;
end $$;

-- Access helpers
create or replace function crm.cp_member(p_tenant uuid, p_admin boolean default false)
returns void language plpgsql stable security definer set search_path to '' as $$
begin
  if not exists (select 1 from public.tenant_members m where m.tenant_id = p_tenant and m.user_id = (select auth.uid())
                  and (not p_admin or m.role in ('owner', 'admin'))) then
    raise exception '%', case when p_admin then 'Only owners and admins can change the portal' else 'Not allowed' end
      using errcode = '42501';
  end if;
end $$;

-- Help articles
create or replace function crm.cp_articles_list(p_tenant uuid, p_search text default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare q text := nullif(btrim(p_search), '');
begin
  perform crm.cp_member(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'body', a.body, 'topic', a.topic,
      'published', a.published, 'views', a.views, 'helpful', a.helpful, 'not_helpful', a.not_helpful,
      'helpful_pct', case when a.helpful + a.not_helpful > 0 then round(100.0 * a.helpful / (a.helpful + a.not_helpful)) end,
      'needs_work', a.helpful + a.not_helpful >= 5 and a.helpful * 2 < a.helpful + a.not_helpful,
      'updated_at', a.updated_at) order by a.topic, a.title)
    from crm.cp_articles a where a.tenant_id = p_tenant
     and (q is null or a.title ilike '%' || q || '%' or a.body ilike '%' || q || '%')), '[]'::jsonb);
end $$;

create or replace function crm.cp_article_save(p_tenant uuid, p_id uuid, p_title text, p_body text, p_topic text, p_published boolean)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v uuid;
begin
  perform crm.cp_member(p_tenant);
  if p_id is null then
    insert into crm.cp_articles (tenant_id, title, body, topic, published, created_by)
    values (p_tenant, btrim(p_title), coalesce(p_body, ''), coalesce(nullif(btrim(p_topic), ''), 'General'),
            coalesce(p_published, false), (select auth.uid()))
    returning id into v;
  else
    update crm.cp_articles set title = btrim(p_title), body = coalesce(p_body, ''),
           topic = coalesce(nullif(btrim(p_topic), ''), 'General'), published = coalesce(p_published, false), updated_at = now()
     where id = p_id and tenant_id = p_tenant returning id into v;
    if v is null then raise exception 'Article not found' using errcode = 'P0002'; end if;
  end if;
  return v;
end $$;

create or replace function crm.cp_article_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant, true);
  delete from crm.cp_articles where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Article not found' using errcode = 'P0002'; end if;
end $$;

-- Community questions
create or replace function crm.cp_questions_list(p_tenant uuid, p_status text default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'asked_by', q.asked_by, 'question', q.question,
      'status', q.status, 'created_at', q.created_at,
      'waiting', q.status = 'open' and q.created_at < now() - interval '2 days'
                 and not exists (select 1 from crm.cp_answers x where x.question_id = q.id),
      'answers', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'body', a.body, 'by_staff', a.by_staff,
                   'best', a.best, 'created_at', a.created_at) order by a.best desc, a.created_at)
                 from crm.cp_answers a where a.question_id = q.id), '[]'::jsonb))
      order by (q.status = 'open') desc, q.created_at desc)
    from crm.cp_questions q where q.tenant_id = p_tenant and (p_status is null or q.status = p_status)), '[]'::jsonb);
end $$;

create or replace function crm.cp_question_add(p_tenant uuid, p_asked_by text, p_question text)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v uuid;
begin
  perform crm.cp_member(p_tenant);
  insert into crm.cp_questions (tenant_id, asked_by, question)
  values (p_tenant, coalesce(nullif(btrim(p_asked_by), ''), 'Customer'), btrim(p_question)) returning id into v;
  insert into crm.cp_events (tenant_id, kind) values (p_tenant, 'question');
  return v;
end $$;

create or replace function crm.cp_answer(p_tenant uuid, p_question uuid, p_body text, p_best boolean default false)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant);
  if not exists (select 1 from crm.cp_questions q where q.id = p_question and q.tenant_id = p_tenant) then
    raise exception 'Question not found' using errcode = 'P0002';
  end if;
  if coalesce(p_best, false) then update crm.cp_answers set best = false where question_id = p_question; end if;
  insert into crm.cp_answers (tenant_id, question_id, body, best, created_by)
  values (p_tenant, p_question, btrim(p_body), coalesce(p_best, false), (select auth.uid()));
  update crm.cp_questions set status = 'answered' where id = p_question and status = 'open';
end $$;

create or replace function crm.cp_question_status(p_tenant uuid, p_question uuid, p_status text)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant);
  if p_status not in ('open', 'answered', 'hidden') then raise exception 'Unknown status' using errcode = '22023'; end if;
  update crm.cp_questions set status = p_status where id = p_question and tenant_id = p_tenant;
  if not found then raise exception 'Question not found' using errcode = 'P0002'; end if;
end $$;

-- Feedback
create or replace function crm.cp_feedback_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant);
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(to_jsonb(f) - 'tenant_id' order by f.created_at desc)
                         from (select * from crm.cp_feedback where tenant_id = p_tenant order by created_at desc limit 300) f), '[]'::jsonb),
    'by_area', coalesce((select jsonb_agg(jsonb_build_object('area', area, 'count', n, 'avg', av) order by av)
                           from (select area, count(*) n, round(avg(rating), 1) av from crm.cp_feedback
                                  where tenant_id = p_tenant and created_at > now() - interval '90 days' group by area) s), '[]'::jsonb));
end $$;

create or replace function crm.cp_feedback_add(p_tenant uuid, p_customer text, p_rating int, p_comment text, p_area text)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v uuid;
begin
  perform crm.cp_member(p_tenant);
  insert into crm.cp_feedback (tenant_id, customer_name, rating, comment, area)
  values (p_tenant, nullif(btrim(p_customer), ''), p_rating, nullif(btrim(p_comment), ''), coalesce(nullif(btrim(p_area), ''), 'General'))
  returning id into v;
  insert into crm.cp_events (tenant_id, kind) values (p_tenant, 'feedback');
  return v;
end $$;

create or replace function crm.cp_feedback_update(p_tenant uuid, p_id uuid, p_status text, p_reply text)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant);
  if p_status not in ('new', 'seen', 'acted') then raise exception 'Unknown status' using errcode = '22023'; end if;
  update crm.cp_feedback set status = p_status, reply = coalesce(nullif(btrim(p_reply), ''), reply)
   where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Feedback not found' using errcode = 'P0002'; end if;
end $$;

-- Look and feel
create or replace function crm.cp_settings_get(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s crm.cp_settings;
begin
  perform crm.cp_member(p_tenant);
  select * into s from crm.cp_settings where tenant_id = p_tenant;
  if not found then s.tenant_id := p_tenant; s.brand_color := '#2563eb'; s.welcome := 'Welcome to your account';
    s.menu := array['Orders', 'Invoices', 'Help', 'Questions', 'Feedback']; s.show_kb := true; s.show_community := true;
    s.show_feedback := true; s.phone_layout := true; s.big_buttons := true; s.font_px := 16; end if;
  return to_jsonb(s) - 'tenant_id' - 'updated_by';
end $$;

create or replace function crm.cp_settings_save(p_tenant uuid, p jsonb)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant, true);
  if jsonb_typeof(p->'menu') is distinct from 'array' or jsonb_array_length(p->'menu') > 12 then
    raise exception 'Menu must be a list of up to 12 items' using errcode = '22023';
  end if;
  insert into crm.cp_settings as s (tenant_id, brand_color, logo_url, logo_kb, welcome, menu, show_kb, show_community,
                                    show_feedback, phone_layout, big_buttons, font_px, updated_by, updated_at)
  values (p_tenant, coalesce(p->>'brand_color', '#2563eb'), nullif(btrim(p->>'logo_url'), ''), (p->>'logo_kb')::int,
          coalesce(p->>'welcome', ''), array(select left(btrim(x), 40) from jsonb_array_elements_text(p->'menu') x where btrim(x) <> ''),
          coalesce((p->>'show_kb')::boolean, true), coalesce((p->>'show_community')::boolean, true),
          coalesce((p->>'show_feedback')::boolean, true), coalesce((p->>'phone_layout')::boolean, true),
          coalesce((p->>'big_buttons')::boolean, true), coalesce((p->>'font_px')::int, 16), (select auth.uid()), now())
  on conflict (tenant_id) do update set brand_color = excluded.brand_color, logo_url = excluded.logo_url,
    logo_kb = excluded.logo_kb, welcome = excluded.welcome, menu = excluded.menu, show_kb = excluded.show_kb,
    show_community = excluded.show_community, show_feedback = excluded.show_feedback, phone_layout = excluded.phone_layout,
    big_buttons = excluded.big_buttons, font_px = excluded.font_px, updated_by = excluded.updated_by, updated_at = now();
end $$;

-- Phone readiness: each check with a plain reason
create or replace function crm.cp_phone_checks(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare s jsonb := crm.cp_settings_get(p_tenant);
begin
  return jsonb_build_array(
    jsonb_build_object('check', 'Phone layout switched on', 'ok', (s->>'phone_layout')::boolean,
      'why', 'Without it, customers on phones see the desktop page and have to pinch and zoom.'),
    jsonb_build_object('check', 'Big tap targets', 'ok', (s->>'big_buttons')::boolean,
      'why', 'Buttons at least 44px tall are easy to hit with a thumb.'),
    jsonb_build_object('check', 'Short menu (6 items or fewer)', 'ok', jsonb_array_length(s->'menu') <= 6,
      'why', 'Menu has ' || jsonb_array_length(s->'menu') || ' items; more than 6 does not fit on a phone screen.'),
    jsonb_build_object('check', 'Readable text (15px or more)', 'ok', (s->>'font_px')::int >= 15,
      'why', 'Text is ' || (s->>'font_px') || 'px; below 15px is hard to read on a phone.'),
    jsonb_build_object('check', 'Light logo (under 200 KB)', 'ok', coalesce((s->>'logo_kb')::int, 0) < 200,
      'why', 'A heavy logo slows the page on mobile data. Size given: ' || coalesce(s->>'logo_kb', 'none') || ' KB.'));
end $$;

-- Personal welcome rules
create or replace function crm.cp_rules_list(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'match_kind', r.match_kind,
      'match_value', r.match_value, 'message', r.message, 'article_id', r.article_id, 'article', a.title,
      'priority', r.priority, 'active', r.active) order by r.priority, r.name)
    from crm.cp_welcome_rules r left join crm.cp_articles a on a.id = r.article_id
   where r.tenant_id = p_tenant), '[]'::jsonb);
end $$;

create or replace function crm.cp_rule_save(p_tenant uuid, p_id uuid, p_name text, p_kind text, p_value text,
                                            p_message text, p_article uuid, p_priority int, p_active boolean)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant, true);
  if p_article is not null and not exists (select 1 from crm.cp_articles a where a.id = p_article and a.tenant_id = p_tenant) then
    raise exception 'Article not found' using errcode = 'P0002';
  end if;
  if p_kind = 'group' and nullif(btrim(p_value), '') is null then
    raise exception 'Type the customer group name' using errcode = '22023';
  end if;
  if p_id is null then
    insert into crm.cp_welcome_rules (tenant_id, name, match_kind, match_value, message, article_id, priority, active)
    values (p_tenant, btrim(p_name), p_kind, nullif(btrim(p_value), ''), btrim(p_message), p_article,
            coalesce(p_priority, 100), coalesce(p_active, true));
  else
    update crm.cp_welcome_rules set name = btrim(p_name), match_kind = p_kind, match_value = nullif(btrim(p_value), ''),
           message = btrim(p_message), article_id = p_article, priority = coalesce(p_priority, 100), active = coalesce(p_active, true)
     where id = p_id and tenant_id = p_tenant;
    if not found then raise exception 'Rule not found' using errcode = 'P0002'; end if;
  end if;
end $$;

create or replace function crm.cp_rule_delete(p_tenant uuid, p_id uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant, true);
  delete from crm.cp_welcome_rules where id = p_id and tenant_id = p_tenant;
end $$;

-- Preview: which welcome a customer would see, and why
create or replace function crm.cp_welcome_preview(p_tenant uuid, p_group text, p_days_customer int, p_owes boolean)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare r record;
begin
  perform crm.cp_member(p_tenant);
  select w.*, a.title art into r from crm.cp_welcome_rules w left join crm.cp_articles a on a.id = w.article_id
   where w.tenant_id = p_tenant and w.active
     and case w.match_kind
           when 'everyone' then true
           when 'group' then lower(w.match_value) = lower(btrim(coalesce(p_group, '')))
           when 'new_customer' then coalesce(p_days_customer, 9999) < 30
           when 'owes_money' then coalesce(p_owes, false) end
   order by w.priority, w.name limit 1;
  if not found then
    return jsonb_build_object('message', (crm.cp_settings_get(p_tenant))->>'welcome', 'why', 'No rule matched, so the standard welcome shows.');
  end if;
  return jsonb_build_object('message', r.message, 'article', r.art, 'rule', r.name,
    'why', 'Rule "' || r.name || '" (priority ' || r.priority || ') matched first: '
      || case r.match_kind when 'everyone' then 'it applies to everyone'
                           when 'group' then 'customer is in group ' || r.match_value
                           when 'new_customer' then 'customer joined under 30 days ago'
                           else 'customer owes money' end || '.');
end $$;

-- Usage report with a score and plain reasons
create or replace function crm.cp_report(p_tenant uuid, p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare d int := least(greatest(coalesce(p_days, 30), 1), 365);
  v_pub int; v_q int; v_ans int; v_rate numeric; v_srch int; v_miss int; v_phone int; v_visits int; v_checks jsonb; v_ok int;
  parts jsonb;
begin
  perform crm.cp_member(p_tenant);
  select count(*) filter (where published) into v_pub from crm.cp_articles where tenant_id = p_tenant;
  select count(*), count(*) filter (where status = 'answered') into v_q, v_ans
    from crm.cp_questions where tenant_id = p_tenant and status <> 'hidden' and created_at > now() - make_interval(days => d);
  select round(avg(rating), 1) into v_rate from crm.cp_feedback where tenant_id = p_tenant and created_at > now() - make_interval(days => d);
  select count(*) filter (where kind in ('search', 'search_miss')), count(*) filter (where kind = 'search_miss'),
         count(*) filter (where kind = 'visit' and device = 'phone'), count(*) filter (where kind = 'visit')
    into v_srch, v_miss, v_phone, v_visits
    from crm.cp_events where tenant_id = p_tenant and at > now() - make_interval(days => d);
  v_checks := crm.cp_phone_checks(p_tenant);
  select count(*) into v_ok from jsonb_array_elements(v_checks) c where (c->>'ok')::boolean;
  parts := jsonb_build_array(
    jsonb_build_object('part', 'Help articles', 'max', 25, 'got', least(v_pub, 5) * 5,
      'why', v_pub || ' published (5 or more gets full marks).'),
    jsonb_build_object('part', 'Questions answered', 'max', 20,
      'got', case when v_q = 0 then 20 else round(20 * least(1, (v_ans::numeric / v_q) / 0.8)) end,
      'why', case when v_q = 0 then 'No questions in this period.' else v_ans || ' of ' || v_q || ' answered (80% gets full marks).' end),
    jsonb_build_object('part', 'Customer rating', 'max', 20,
      'got', case when v_rate is null then 10 else round(20 * least(1, v_rate / 4)) end,
      'why', case when v_rate is null then 'No feedback yet, half marks.' else 'Average ' || v_rate || ' of 5 (4 gets full marks).' end),
    jsonb_build_object('part', 'Searches that found something', 'max', 15,
      'got', case when v_srch = 0 then 15 else round(15 * least(1, ((v_srch - v_miss)::numeric / v_srch) / 0.7)) end,
      'why', case when v_srch = 0 then 'No searches in this period.' else (v_srch - v_miss) || ' of ' || v_srch || ' searches found an article (70% gets full marks).' end),
    jsonb_build_object('part', 'Ready for phones', 'max', 20, 'got', v_ok * 4,
      'why', v_ok || ' of 5 phone checks pass.'));
  return jsonb_build_object('days', d, 'visits', v_visits, 'phone_visits', v_phone,
    'phone_pct', case when v_visits > 0 then round(100.0 * v_phone / v_visits) end,
    'questions', v_q, 'answered', v_ans, 'avg_rating', v_rate, 'searches', v_srch, 'missed', v_miss,
    'score', (select sum((p->>'got')::int) from jsonb_array_elements(parts) p), 'parts', parts, 'phone_checks', v_checks,
    'missed_terms', coalesce((select jsonb_agg(jsonb_build_object('term', detail, 'count', n) order by n desc)
       from (select detail, count(*) n from crm.cp_events where tenant_id = p_tenant and kind = 'search_miss'
               and detail is not null and at > now() - make_interval(days => d) group by detail order by count(*) desc limit 10) m), '[]'::jsonb),
    'top_articles', coalesce((select jsonb_agg(jsonb_build_object('title', title, 'views', views) order by views desc)
       from (select title, views from crm.cp_articles where tenant_id = p_tenant and published order by views desc limit 5) t), '[]'::jsonb));
end $$;

revoke all on function crm.cp_member(uuid, boolean), crm.cp_articles_list(uuid, text),
  crm.cp_article_save(uuid, uuid, text, text, text, boolean), crm.cp_article_delete(uuid, uuid),
  crm.cp_questions_list(uuid, text), crm.cp_question_add(uuid, text, text), crm.cp_answer(uuid, uuid, text, boolean),
  crm.cp_question_status(uuid, uuid, text), crm.cp_feedback_list(uuid), crm.cp_feedback_add(uuid, text, int, text, text),
  crm.cp_feedback_update(uuid, uuid, text, text), crm.cp_settings_get(uuid), crm.cp_settings_save(uuid, jsonb),
  crm.cp_phone_checks(uuid), crm.cp_rules_list(uuid),
  crm.cp_rule_save(uuid, uuid, text, text, text, text, uuid, int, boolean), crm.cp_rule_delete(uuid, uuid),
  crm.cp_welcome_preview(uuid, text, int, boolean), crm.cp_report(uuid, int) from public, anon;

grant execute on function crm.cp_articles_list(uuid, text),
  crm.cp_article_save(uuid, uuid, text, text, text, boolean), crm.cp_article_delete(uuid, uuid),
  crm.cp_questions_list(uuid, text), crm.cp_question_add(uuid, text, text), crm.cp_answer(uuid, uuid, text, boolean),
  crm.cp_question_status(uuid, uuid, text), crm.cp_feedback_list(uuid), crm.cp_feedback_add(uuid, text, int, text, text),
  crm.cp_feedback_update(uuid, uuid, text, text), crm.cp_settings_get(uuid), crm.cp_settings_save(uuid, jsonb),
  crm.cp_rules_list(uuid), crm.cp_rule_save(uuid, uuid, text, text, text, text, uuid, int, boolean),
  crm.cp_rule_delete(uuid, uuid), crm.cp_welcome_preview(uuid, text, int, boolean), crm.cp_report(uuid, int) to authenticated;
revoke all on function crm.cp_member(uuid, boolean), crm.cp_phone_checks(uuid) from authenticated;
