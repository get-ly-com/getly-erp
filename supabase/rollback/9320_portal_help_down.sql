-- Undo 9320: back to 8280 and 8990. Questions, answers and feedback stay; who sent them, sharing and votes are lost.
-- Questions and Feedback come out of every saved menu, because the portal no longer has those tabs.
drop function if exists marketing.portal_visit(text, text), marketing.portal_help(text, text), marketing.portal_help_article(text, uuid),
  marketing.portal_help_vote(text, uuid, boolean), marketing.portal_questions(text), marketing.portal_question_ask(text, text),
  marketing.portal_feedback(text), marketing.portal_feedback_send(text, int, text, text), marketing.portal_customer(text, text, boolean),
  crm.cp_question_share(uuid, uuid, boolean), crm.cp_answers_of(uuid), crm.cp_areas(),
  crm.cp_count(uuid, uuid, text, text, text), crm.cp_alert_staff(uuid, text, text, text, text);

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

create or replace function crm.cp_feedback_update(p_tenant uuid, p_id uuid, p_status text, p_reply text)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform crm.cp_member(p_tenant);
  if p_status not in ('new', 'seen', 'acted') then raise exception 'Unknown status' using errcode = '22023'; end if;
  update crm.cp_feedback set status = p_status, reply = coalesce(nullif(btrim(p_reply), ''), reply)
   where id = p_id and tenant_id = p_tenant;
  if not found then raise exception 'Feedback not found' using errcode = 'P0002'; end if;
end $$;

drop function if exists marketing.portal_note(uuid, text, text, text), marketing.portal_reach(uuid, text);
create or replace function crm.cp_tabs()
returns text[] language sql immutable set search_path to '' as $$
  select array['Quotes', 'Orders', 'Bookings', 'Invoices', 'Statement', 'Payments', 'Help']
$$;
alter table crm.cp_settings alter column menu set default array['Quotes', 'Orders', 'Bookings', 'Invoices', 'Statement', 'Payments', 'Help'];
update crm.cp_settings set menu = array_remove(array_remove(menu, 'Questions'), 'Feedback') where menu && array['Questions', 'Feedback'];
-- Take the votes back out of the totals, so nobody counts twice if 9320 is ever applied again
update crm.cp_articles a set helpful = greatest(a.helpful - v.yes, 0), not_helpful = greatest(a.not_helpful - v.no, 0)
  from (select article_id, count(*) filter (where helpful) yes, count(*) filter (where not helpful) no from crm.cp_article_votes group by article_id) v
 where v.article_id = a.id;
drop table if exists crm.cp_article_votes;
alter table crm.cp_questions drop column if exists portal_user, drop column if exists shared;
alter table crm.cp_feedback drop column if exists portal_user;
alter table crm.cp_events drop column if exists portal_user;
grant select on crm.cp_events to authenticated;
