-- 9320 The customer's side of help articles, questions and feedback. Needs 8280 and 8990.
--
-- 8280 gave staff the screens; this lets customers use them in the portal:
--   help       published articles, search, and one "did this help?" vote per person per article
--   questions  a question is private to the person who asked until staff show it to all customers, and even then the
--              asker's name is never shown to other customers
--   feedback   stars, an area and a comment; the person sees their own feedback and the company's replies
-- Staff get an in-app alert for each new question or feedback; the customer gets an email when it is answered.
-- Questions and Feedback are portal tabs: a company that leaves one out of its menu also stops taking them.
-- A staff preview of the portal can look at everything but never saves, sends or counts anything.

alter table crm.cp_questions add column if not exists portal_user uuid references marketing.portal_users (id) on delete set null;
alter table crm.cp_questions add column if not exists shared boolean not null default false;
alter table crm.cp_feedback add column if not exists portal_user uuid references marketing.portal_users (id) on delete set null;
alter table crm.cp_events add column if not exists portal_user uuid; -- only for the daily limits below, so staff can't read it:
revoke select on crm.cp_events from authenticated;
grant select (id, tenant_id, kind, detail, device, at) on crm.cp_events to authenticated;
create index if not exists cp_questions_portal_user on crm.cp_questions (portal_user, created_at desc) where portal_user is not null;
create index if not exists cp_feedback_portal_user on crm.cp_feedback (portal_user, created_at desc) where portal_user is not null;
create index if not exists cp_events_portal_user on crm.cp_events (portal_user, at desc) where portal_user is not null;

create table if not exists crm.cp_article_votes (
  article_id uuid not null references crm.cp_articles (id) on delete cascade,
  portal_user uuid not null references marketing.portal_users (id) on delete cascade,
  helpful boolean not null,
  voted_at timestamptz not null default now(),
  primary key (article_id, portal_user)
);
create index if not exists cp_article_votes_user on crm.cp_article_votes (portal_user);
alter table crm.cp_article_votes enable row level security; -- no policies: only the functions below use it
revoke all on crm.cp_article_votes from public, anon, authenticated;

-- Two more tabs. A company that has saved a menu without them keeps it as it is and adds them itself; a company that has
-- never saved one shows every tab, so it gets these two as well.
create or replace function crm.cp_tabs()
returns text[] language sql immutable set search_path to '' as $$
  select array['Quotes', 'Orders', 'Bookings', 'Invoices', 'Statement', 'Payments', 'Help', 'Questions', 'Feedback']
$$;
alter table crm.cp_settings alter column menu set default array['Quotes', 'Orders', 'Bookings', 'Invoices', 'Statement', 'Payments', 'Help', 'Questions', 'Feedback'];

-- Helpers -----------------------------------------------------------------------------------------------------------------

-- The signed-in customer, or an error; p_tab must be in the company's menu; p_write is refused in a staff preview
create or replace function marketing.portal_customer(p_session text, p_tab text, p_write boolean default false)
returns table (c_user uuid, c_tenant uuid, c_name text, c_preview boolean) language plpgsql volatile security definer set search_path to '' as $$
declare me record;
begin
  select * into me from marketing.portal_who(p_session);
  if me.w_kind <> 'customer' or not coalesce((select p_tab = any (s.menu) from crm.cp_settings s where s.tenant_id = me.w_tenant), true) then
    raise exception 'Not found';
  end if;
  if p_write and me.w_preview then raise exception 'This is a preview, so nothing is sent or saved'; end if;
  return query select me.w_user, me.w_tenant,
    left(coalesce(nullif(btrim(me.w_name), ''), me.w_email) || coalesce(' (' || (select cu.name from accounting.customers cu where cu.id = me.w_customer and cu.tenant_id = me.w_tenant) || ')', ''), 120),
    me.w_preview;
end $$;

-- Counts something for the portal report. One person can add at most 200 a day, so nobody can swamp the numbers.
create or replace function crm.cp_count(p_tenant uuid, p_user uuid, p_kind text, p_detail text default null, p_device text default 'desktop')
returns boolean language plpgsql volatile security definer set search_path to '' as $$
begin
  if (select count(*) from (select 1 from crm.cp_events where portal_user = p_user and at > now() - interval '1 day' limit 200) e) >= 200 then return false; end if;
  insert into crm.cp_events (tenant_id, portal_user, kind, detail, device) values (p_tenant, p_user, p_kind, left(p_detail, 200), p_device);
  return true;
end $$;

create or replace function crm.cp_alert_staff(p_tenant uuid, p_title text, p_body text, p_link text, p_key text)
returns void language sql volatile security definer set search_path to '' as $$
  select revenue.notify(p_tenant, array(select m.user_id from public.tenant_members m where m.tenant_id = p_tenant and m.role in ('owner', 'admin')),
    p_title, left(p_body, 200), p_link, p_key)
$$;

-- Can this person sign in and open this tab? Only then is it worth emailing them about it.
create or replace function marketing.portal_reach(p_user uuid, p_tab text)
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (select 1 from marketing.portal_users u join marketing.portal_settings s on s.tenant_id = u.tenant_id and s.enabled
    where u.id = p_user and u.status = 'active'
      and coalesce((select p_tab = any (c.menu) from crm.cp_settings c where c.tenant_id = u.tenant_id), true))
$$;

-- An email to one portal customer. Says there is an answer, not what it is: that stays behind the sign-in.
create or replace function marketing.portal_note(p_user uuid, p_tab text, p_subject text, p_line text)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare u marketing.portal_users; v_company text; v_hello text; v_link text;
begin
  if not marketing.portal_reach(p_user, p_tab) then return; end if;
  select * into u from marketing.portal_users where id = p_user;
  select marketing.portal_url(s.key) into v_link from marketing.portal_settings s where s.tenant_id = u.tenant_id;
  if v_link is null then return; end if;
  v_company := marketing.company_name(u.tenant_id);
  v_hello := 'Hello ' || coalesce(marketing.first_name(u.name), 'there') || ',';
  insert into marketing.sends (tenant_id, kind, channel, address, name, subject, text_body, html, created_by)
  values (u.tenant_id, 'transactional', 'email', u.email, u.name, left(v_company || ' ' || p_subject, 200),
    v_hello || E'\n\n' || p_line || E'\n\nOpen the portal: ' || v_link || E'\n\n' || v_company,
    '<!doctype html><html lang="en"><body style="margin:0;padding:24px 12px;background:#f4f4f7;font-family:-apple-system,BlinkMacSystemFont,''Segoe UI'',Roboto,Helvetica,Arial,sans-serif;color:#17171c;">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;margin:0 auto;background:#ffffff;border-radius:12px;"><tr><td style="padding:28px 32px;font-size:16px;line-height:1.6;">'
    || '<p style="margin:0 0 16px;">' || marketing.esc(v_hello) || '</p><p style="margin:0 0 20px;">' || marketing.esc(p_line) || '</p>'
    || '<p style="margin:0 0 24px;"><a href="' || marketing.esc(v_link) || '" style="display:inline-block;padding:12px 22px;background:#16140f;color:#ffffff;text-decoration:none;font-weight:600;border-radius:8px;">Open the portal</a></p>'
    || '<p style="margin:0;color:#6b6b7a;font-size:13px;">' || marketing.esc(v_company) || '</p></td></tr></table></body></html>', null);
end $$;

-- Customer: visits and help articles ----------------------------------------------------------------------------------------

-- One visit per person per hour, however often they reload
create or replace function marketing.portal_visit(p_session text, p_device text)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare me record;
begin
  select * into me from marketing.portal_who(p_session);
  if me.w_preview or me.w_kind <> 'customer' then return; end if;
  perform pg_advisory_xact_lock(hashtextextended('portal_visit:' || me.w_user::text, 0));
  if exists (select 1 from crm.cp_events where portal_user = me.w_user and kind = 'visit' and at > now() - interval '1 hour') then return; end if;
  perform crm.cp_count(me.w_tenant, me.w_user, 'visit', null, case when p_device in ('phone', 'tablet') then p_device else 'desktop' end);
end $$;

-- An article matches when it has every word searched for (the first 10), in its title, topic or answer
create or replace function marketing.portal_help(p_session text, p_search text default null)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare me record; q text := lower(left(btrim(coalesce(p_search, '')), 100)); v jsonb;
begin
  select * into me from marketing.portal_customer(p_session, 'Help');
  v := coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'topic', a.topic) order by a.topic, a.title)
    from (select x.id, x.title, x.topic from crm.cp_articles x
           cross join lateral (select lower(x.title || ' ' || x.topic || ' ' || x.body) as words offset 0) l
           where x.tenant_id = me.c_tenant and x.published
             and not exists (select 1 from unnest((regexp_split_to_array(q, '\s+'))[1:10]) w where w <> '' and position(w in l.words) = 0)
           order by x.topic, x.title limit 200) a), '[]'::jsonb);
  if q <> '' and not me.c_preview then
    perform crm.cp_count(me.c_tenant, me.c_user, case when v = '[]'::jsonb then 'search_miss' else 'search' end, q);
  end if;
  return v;
end $$;

create or replace function marketing.portal_help_article(p_session text, p_id uuid)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare me record; a crm.cp_articles;
begin
  select * into me from marketing.portal_customer(p_session, 'Help');
  select * into a from crm.cp_articles where id = p_id and tenant_id = me.c_tenant and published;
  if not found then raise exception 'This article is no longer here'; end if;
  if not me.c_preview and crm.cp_count(me.c_tenant, me.c_user, 'article_view', a.title) then
    update crm.cp_articles set views = views + 1 where id = a.id;
  end if;
  return jsonb_build_object('id', a.id, 'title', a.title, 'topic', a.topic, 'body', a.body, 'updated_at', a.updated_at,
    'my_vote', (select v.helpful from crm.cp_article_votes v where v.article_id = a.id and v.portal_user = me.c_user));
end $$;

create or replace function marketing.portal_help_vote(p_session text, p_id uuid, p_helpful boolean)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare me record; v_old boolean;
begin
  select * into me from marketing.portal_customer(p_session, 'Help', true);
  if p_helpful is null then raise exception 'Choose yes or no'; end if;
  -- the lock keeps two quick clicks from counting twice
  perform 1 from crm.cp_articles where id = p_id and tenant_id = me.c_tenant and published for update;
  if not found then raise exception 'This article is no longer here'; end if;
  select helpful into v_old from crm.cp_article_votes where article_id = p_id and portal_user = me.c_user;
  if v_old is not distinct from p_helpful then return; end if;
  insert into crm.cp_article_votes (article_id, portal_user, helpful) values (p_id, me.c_user, p_helpful)
  on conflict (article_id, portal_user) do update set helpful = excluded.helpful, voted_at = now();
  update crm.cp_articles set
    helpful = greatest(helpful + case when p_helpful then 1 when v_old then -1 else 0 end, 0),
    not_helpful = greatest(not_helpful + case when not p_helpful then 1 when v_old = false then -1 else 0 end, 0)
   where id = p_id;
end $$;

-- Customer: questions -------------------------------------------------------------------------------------------------------

create or replace function crm.cp_answers_of(p_question uuid)
returns jsonb language sql stable security definer set search_path to '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'body', a.body, 'best', a.best, 'created_at', a.created_at) order by a.best desc, a.created_at), '[]'::jsonb)
    from crm.cp_answers a where a.question_id = p_question
$$;

create or replace function marketing.portal_questions(p_session text)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare me record;
begin
  select * into me from marketing.portal_customer(p_session, 'Questions');
  return jsonb_build_object(
    'mine', coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'question', q.question, 'created_at', q.created_at, 'status', q.status,
        'shared', q.shared and q.status = 'answered', 'answers', case when q.status = 'hidden' then '[]'::jsonb else crm.cp_answers_of(q.id) end) order by q.created_at desc)
      from (select * from crm.cp_questions where portal_user = me.c_user and tenant_id = me.c_tenant order by created_at desc limit 50) q), '[]'::jsonb),
    'shared', coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'question', q.question, 'answers', crm.cp_answers_of(q.id)) order by q.created_at desc)
      from (select * from crm.cp_questions where tenant_id = me.c_tenant and shared and status = 'answered' and portal_user is distinct from me.c_user
             order by created_at desc limit 100) q), '[]'::jsonb));
end $$;

create or replace function marketing.portal_question_ask(p_session text, p_question text)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare me record; v uuid; v_text text := btrim(coalesce(p_question, ''), E' \t\r\n');
begin
  select * into me from marketing.portal_customer(p_session, 'Questions', true);
  if length(v_text) not between 5 and 2000 then raise exception 'Write your question in 5 to 2,000 characters'; end if;
  perform pg_advisory_xact_lock(hashtextextended('portal_ask:' || me.c_user::text, 0));
  if (select count(*) from crm.cp_questions where portal_user = me.c_user and created_at > now() - interval '1 day') >= 10 then
    raise exception 'You have asked 10 questions today. We''ll answer those first.';
  end if;
  insert into crm.cp_questions (tenant_id, portal_user, asked_by, question) values (me.c_tenant, me.c_user, me.c_name, v_text) returning id into v;
  perform crm.cp_count(me.c_tenant, me.c_user, 'question');
  perform crm.cp_alert_staff(me.c_tenant, 'New question from ' || me.c_name, v_text, '/dashboard/portal/questions', 'cp-question:' || v);
end $$;

-- Customer: feedback --------------------------------------------------------------------------------------------------------

create or replace function crm.cp_areas()
returns text[] language sql immutable set search_path to '' as $$
  select array['General', 'Products or services', 'Delivery or visits', 'Staff', 'Billing', 'This portal']
$$;

create or replace function marketing.portal_feedback(p_session text)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare me record;
begin
  select * into me from marketing.portal_customer(p_session, 'Feedback');
  return jsonb_build_object('areas', crm.cp_areas(),
    'mine', coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'rating', f.rating, 'area', f.area, 'comment', f.comment, 'reply', f.reply,
        'status', f.status, 'created_at', f.created_at) order by f.created_at desc)
      from (select * from crm.cp_feedback where portal_user = me.c_user and tenant_id = me.c_tenant order by created_at desc limit 50) f), '[]'::jsonb));
end $$;

create or replace function marketing.portal_feedback_send(p_session text, p_rating int, p_area text, p_comment text)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare me record; v uuid; v_text text := nullif(btrim(coalesce(p_comment, ''), E' \t\r\n'), '');
begin
  select * into me from marketing.portal_customer(p_session, 'Feedback', true);
  if p_rating is null or p_rating not between 1 and 5 then raise exception 'Choose from 1 to 5 stars'; end if;
  if p_area is null or p_area <> all (crm.cp_areas()) then raise exception 'Choose what your feedback is about'; end if;
  if length(v_text) > 2000 then raise exception 'Keep the comment under 2,000 characters'; end if;
  perform pg_advisory_xact_lock(hashtextextended('portal_feedback:' || me.c_user::text, 0));
  if (select count(*) from crm.cp_feedback where portal_user = me.c_user and created_at > now() - interval '1 day') >= 5 then
    raise exception 'You have sent feedback 5 times today. Thank you, we have it.';
  end if;
  insert into crm.cp_feedback (tenant_id, portal_user, customer_name, rating, comment, area)
  values (me.c_tenant, me.c_user, me.c_name, p_rating, v_text, p_area) returning id into v;
  perform crm.cp_count(me.c_tenant, me.c_user, 'feedback');
  perform crm.cp_alert_staff(me.c_tenant, p_rating || case when p_rating = 1 then ' star' else ' stars' end || ' from ' || me.c_name,
    coalesce(v_text, p_area), '/dashboard/portal/feedback', 'cp-feedback:' || v);
end $$;

-- Staff: the same calls as 8280, now telling the customer ---------------------------------------------------------------------

create or replace function crm.cp_questions_list(p_tenant uuid, p_status text default null)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', q.id, 'asked_by', q.asked_by, 'question', q.question,
      'status', q.status, 'created_at', q.created_at, 'shared', q.shared,
      'emails', q.portal_user is not null and q.status <> 'hidden' and marketing.portal_reach(q.portal_user, 'Questions'),
      'waiting', q.status = 'open' and q.created_at < now() - interval '2 days'
                 and not exists (select 1 from crm.cp_answers x where x.question_id = q.id),
      'answers', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'body', a.body, 'by_staff', a.by_staff,
                   'best', a.best, 'created_at', a.created_at) order by a.best desc, a.created_at)
                 from crm.cp_answers a where a.question_id = q.id), '[]'::jsonb))
      order by (q.status = 'open') desc, q.created_at desc)
    from crm.cp_questions q where q.tenant_id = p_tenant and (p_status is null or q.status = p_status)), '[]'::jsonb);
end $$;

create or replace function crm.cp_answer(p_tenant uuid, p_question uuid, p_body text, p_best boolean default false)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare q crm.cp_questions;
begin
  perform crm.cp_member(p_tenant);
  select * into q from crm.cp_questions where id = p_question and tenant_id = p_tenant for update;
  if not found then raise exception 'Question not found' using errcode = 'P0002'; end if;
  if coalesce(p_best, false) then update crm.cp_answers set best = false where question_id = p_question; end if;
  insert into crm.cp_answers (tenant_id, question_id, body, best, created_by)
  values (p_tenant, p_question, btrim(p_body), coalesce(p_best, false), (select auth.uid()));
  update crm.cp_questions set status = 'answered' where id = p_question and status = 'open';
  if q.portal_user is not null and q.status <> 'hidden' then
    perform marketing.portal_note(q.portal_user, 'Questions', 'has answered your question', 'We have answered the question you asked in our portal. Sign in and open Questions to read it.');
  end if;
end $$;

-- Hiding a question also stops sharing it, so showing it again never puts it back in front of every customer
create or replace function crm.cp_question_status(p_tenant uuid, p_question uuid, p_status text)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant);
  if p_status not in ('open', 'answered', 'hidden') then raise exception 'Unknown status' using errcode = '22023'; end if;
  update crm.cp_questions q set shared = q.shared and p_status <> 'hidden',
    status = case when p_status = 'open' and exists (select 1 from crm.cp_answers a where a.question_id = q.id) then 'answered' else p_status end
   where q.id = p_question and q.tenant_id = p_tenant;
  if not found then raise exception 'Question not found' using errcode = 'P0002'; end if;
end $$;

create or replace function crm.cp_question_share(p_tenant uuid, p_question uuid, p_shared boolean)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant);
  update crm.cp_questions set shared = coalesce(p_shared, false)
   where id = p_question and tenant_id = p_tenant and (status = 'answered' or not coalesce(p_shared, false));
  if not found then raise exception 'Answer the question before you show it to other customers'; end if;
end $$;

create or replace function crm.cp_feedback_update(p_tenant uuid, p_id uuid, p_status text, p_reply text)
returns void language plpgsql volatile security definer set search_path to '' as $$
declare f crm.cp_feedback; v_reply text := nullif(btrim(p_reply), '');
begin
  perform crm.cp_member(p_tenant);
  if p_status not in ('new', 'seen', 'acted') then raise exception 'Unknown status' using errcode = '22023'; end if;
  select * into f from crm.cp_feedback where id = p_id and tenant_id = p_tenant for update;
  if not found then raise exception 'Feedback not found' using errcode = 'P0002'; end if;
  update crm.cp_feedback set status = p_status, reply = coalesce(v_reply, reply) where id = p_id;
  if f.portal_user is not null and v_reply is distinct from f.reply and v_reply is not null then
    perform marketing.portal_note(f.portal_user, 'Feedback', 'has replied to your feedback', 'Thank you for your feedback. We have replied to it in our portal. Sign in and open Feedback to read it.');
  end if;
end $$;

-- Who may call what ---------------------------------------------------------------------------------------------------------

revoke all on function crm.cp_tabs(), crm.cp_areas(), crm.cp_answers_of(uuid), crm.cp_count(uuid, uuid, text, text, text),
  crm.cp_alert_staff(uuid, text, text, text, text), crm.cp_question_share(uuid, uuid, boolean),
  marketing.portal_customer(text, text, boolean), marketing.portal_reach(uuid, text), marketing.portal_note(uuid, text, text, text), marketing.portal_visit(text, text),
  marketing.portal_help(text, text), marketing.portal_help_article(text, uuid), marketing.portal_help_vote(text, uuid, boolean),
  marketing.portal_questions(text), marketing.portal_question_ask(text, text),
  marketing.portal_feedback(text), marketing.portal_feedback_send(text, int, text, text) from public, anon, authenticated;
grant execute on function crm.cp_question_share(uuid, uuid, boolean) to authenticated;
-- Asked by our own server with the portal session, which each one checks itself, like the other portal_ functions
grant execute on function marketing.portal_visit(text, text),
  marketing.portal_help(text, text), marketing.portal_help_article(text, uuid), marketing.portal_help_vote(text, uuid, boolean),
  marketing.portal_questions(text), marketing.portal_question_ask(text, text),
  marketing.portal_feedback(text), marketing.portal_feedback_send(text, int, text, text) to anon, authenticated;
