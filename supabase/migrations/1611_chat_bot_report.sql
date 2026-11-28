-- 1611: How the website chat bot did.
-- One read-only report for the Answers page: of the chats started in a period, how many the bot
-- handled on its own, how many went to a person, which answers it used most, which it never used,
-- and how visitors rated bot-only chats against chats a person joined. Rules only, no AI: it counts
-- rows already in chat.conversations, chat.messages (bot replies carry answer_id), chat.answers and
-- chat.unanswered.
-- Rebuilt from the Nov 26 "chatbot godmode" session, which built a cross-company "autonomous economy"
-- (aeos schema, random scores, no tenant checks) instead of anything for the chat bot.
-- Additive only: one new function. Undo: supabase/rollback/1611_chat_bot_report_down.sql

create or replace function chat.bot_report(p_tenant uuid, p_days integer)
returns json
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  v_days int := least(greatest(coalesce(p_days, 30), 1), 365);
  since timestamptz;
begin
  if not chat.is_member(p_tenant) then
    raise exception 'Not found';
  end if;
  since := date_trunc('day', now()) - make_interval(days => v_days - 1);
  return (
    with convs as (
      select c.id, c.wants_person, c.rating, c.rated_at,
        exists (select 1 from chat.messages m where m.conversation_id = c.id and m.sender = 'bot' and m.answer_id is not null) as bot_answered,
        exists (select 1 from chat.messages m where m.conversation_id = c.id and m.sender = 'staff') as staff_replied,
        exists (select 1 from chat.messages m where m.conversation_id = c.id and m.sender = 'visitor') as visitor_wrote
      from chat.conversations c
      where c.tenant_id = p_tenant and c.created_at >= since
    ), sorted as (
      select *,
        case
          when wants_person or staff_replied then 'person'
          when bot_answered then 'bot'
          else 'none'
        end as outcome
      from convs where visitor_wrote
    ), used as (
      select m.answer_id, count(*) as uses, max(m.created_at) as last_used
      from chat.messages m
      where m.tenant_id = p_tenant and m.sender = 'bot' and m.answer_id is not null and m.created_at >= since
      group by m.answer_id
    ), missed as (
      select * from chat.unanswered where tenant_id = p_tenant and last_asked_at >= since
    )
    select json_build_object(
      'days', v_days,
      'bot_enabled', coalesce((select bot_enabled from chat.settings where tenant_id = p_tenant), false),
      'conversations', (select count(*) from sorted),
      'bot_only', (select count(*) from sorted where outcome = 'bot'),
      'to_person', (select count(*) from sorted where outcome = 'person'),
      'bot_helped_then_person', (select count(*) from sorted where outcome = 'person' and bot_answered),
      'no_answer', (select count(*) from sorted where outcome = 'none'),
      'bot_only_percent', (select round(100.0 * count(*) filter (where outcome = 'bot') / nullif(count(*), 0)) from sorted),
      'bot_replies', (select coalesce(sum(uses), 0) from used),
      'missed_questions', (select count(*) from missed),
      'rating_bot_only', (select round(avg(rating), 2) from sorted where outcome = 'bot' and rated_at is not null),
      'rating_bot_only_count', (select count(*) from sorted where outcome = 'bot' and rated_at is not null),
      'rating_person', (select round(avg(rating), 2) from sorted where outcome = 'person' and rated_at is not null),
      'rating_person_count', (select count(*) from sorted where outcome = 'person' and rated_at is not null),
      'top_answers', coalesce((
        select json_agg(json_build_object('id', a.id, 'question', a.question, 'uses', u.uses, 'last_used', u.last_used,
          'is_active', a.is_active) order by u.uses desc, a.question)
        from (select * from used order by uses desc limit 10) u
        join chat.answers a on a.id = u.answer_id and a.tenant_id = p_tenant), '[]'::json),
      'active_answers', (select count(*) from chat.answers where tenant_id = p_tenant and is_active),
      'unused_answers', (select count(*) from chat.answers a where a.tenant_id = p_tenant and a.is_active
        and not exists (select 1 from used u where u.answer_id = a.id))
    )
  );
end;
$$;

revoke all on function chat.bot_report(uuid, integer) from public, anon;
grant execute on function chat.bot_report(uuid, integer) to authenticated;

notify pgrst, 'reload schema';
