-- Tests 9190 as real people in one local test company. Everything is rolled back by run.sh.
create schema st;
create table st.r (n serial, name text, ok boolean, note text);
create function st.ok(p_name text, p_ok boolean, p_note text default null) returns void language sql security definer as $$ insert into st.r (name, ok, note) values (p_name, coalesce(p_ok, false), p_note) $$;
create function st.fails(p_name text, p_sql text, p_like text) returns void language plpgsql as $$
begin
  execute p_sql;
  perform st.ok(p_name, false, 'no error');
exception when others then perform st.ok(p_name, sqlerrm ilike p_like, sqlerrm);
end $$;
create table st.v (k text primary key, v text);
create function st.g(p text) returns uuid language sql stable security definer as $$ select v::uuid from st.v where k = p $$;
create function st.put(p text, x text) returns void language sql security definer as $$ insert into st.v values (p, x) on conflict (k) do update set v = excluded.v $$;
create function st.be(p text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', st.g(p), 'role', 'authenticated', 'aal', 'aal2')::text, true), set_config('request.jwt.claim.sub', st.g(p)::text, true) $$;
grant usage on schema st to public; grant execute on all functions in schema st to public;

-- One company with an owner, an editor and a viewer, and another company
select st.put('t', gen_random_uuid()::text), st.put('t2', gen_random_uuid()::text), st.put('owner', gen_random_uuid()::text), st.put('ed', gen_random_uuid()::text), st.put('view', gen_random_uuid()::text), st.put('owner2', gen_random_uuid()::text);
set local session_replication_role = replica;
insert into auth.users (id, email) select v::uuid, k || '@social-test.invalid' from st.v where k in ('owner', 'ed', 'view', 'owner2');
insert into public.tenants (id, name) values (st.g('t'), 'Social test'), (st.g('t2'), 'Other');
insert into public.tenant_members (tenant_id, user_id, role) values (st.g('t'), st.g('owner'), 'owner'), (st.g('t'), st.g('ed'), 'accountant'), (st.g('t'), st.g('view'), 'viewer'), (st.g('t2'), st.g('owner2'), 'owner');
set local session_replication_role = origin;
create function st.key() returns text language sql stable security definer as $$ select einvoice.get_secret('einvoice_server_key') $$;
grant execute on function st.key() to public;

set local role authenticated;
-- ------------------------------------------------------------------ connecting with a key
select st.be('ed');
select st.fails('editor can''t connect', format($q$select social.key_connect(%L, 'bluesky', '{}', st.key())$q$, st.g('t')), '%owners and admins%');
select st.be('owner2');
select st.fails('another company can''t connect here', format($q$select social.key_connect(%L, 'bluesky', '{}', st.key())$q$, st.g('t')), 'Not found');
select st.be('owner');
select st.fails('only key networks', format($q$select social.key_connect(%L, 'x', '{}', st.key())$q$, st.g('t')), 'Choose Bluesky%');
select st.fails('needs a key', format($q$select social.key_connect(%L, 'bluesky', '{"external_id":"did:1","tokens":{}}', st.key())$q$, st.g('t')), '%shape%');
select st.put('bsky', social.key_connect(st.g('t'), 'bluesky', '{"external_id":"did:plc:abc","handle":"@shop.test","profile_url":"https://bsky.app/profile/shop.test","tokens":{"access_token":"SECRET1"}}', st.key())->>'account_id');
select st.put('slack', social.key_connect(st.g('t'), 'slack', '{"external_id":"T1/B1","handle":"#news","tokens":{"access_token":"https://hooks.slack.com/services/T0000001/B0000001/abcdefghijklmnopqrstuvwx"}}', st.key())->>'account_id');
select st.ok('connecting again keeps one account', social.key_connect(st.g('t'), 'bluesky', '{"external_id":"did:plc:abc","handle":"@new.test","tokens":{"access_token":"SECRET2"}}', st.key())->>'account_id' = st.g('bsky')::text);
select st.fails('nobody can connect without our server''s key', format($q$select social.key_connect(%L, 'slack', '{"external_id":"T9/B9","tokens":{"access_token":"http://169.254.169.254/"}}', 'guess')$q$, st.g('t')), '%not allowed%');
select st.fails('a webhook must be Slack''s own address', format($q$select social.key_connect(%L, 'slack', '{"external_id":"T9/B9","tokens":{"access_token":"http://169.254.169.254/"}}', st.key())$q$, st.g('t')), '%webhook link%');
select st.ok('a new Slack webhook keeps the same account', social.key_connect(st.g('t'), 'slack', '{"external_id":"T1/B2","handle":"#news","tokens":{"access_token":"https://hooks.slack.com/services/T0000001/B0000001/abcdefghijklmnopqrstuvwx"}}', st.key(), st.g('slack'))->>'account_id' = st.g('slack')::text);
select st.fails('a reconnect can''t swap in another Bluesky account', format($q$select social.key_connect(%L, 'bluesky', '{"external_id":"did:plc:other","tokens":{"access_token":"S"}}', st.key(), %L)$q$, st.g('t'), st.g('bsky')), '%different account%');
select st.ok('the key is never shown', social.connect_status(st.g('t'))::text not like '%SECRET%' and social.connect_status(st.g('t'))::text like '%bluesky%');
select st.fails('connections table is closed', 'select * from social.connections', '%permission denied%');
select st.fails('follow-up table is closed', 'select * from social.followup_sends', '%permission denied%');
select st.fails('tokens function is closed', format('select social.tokens_of(%L)', st.g('bsky')), '%permission denied%');

-- ---------------------------------------------------------------------------- follow-ups
select st.be('ed');
select st.put('p', social.save_post(st.g('t'), null, jsonb_build_object('title', 'Launch', 'scheduled_at', now() + interval '1 hour', 'targets',
  jsonb_build_array(jsonb_build_object('account_id', st.g('bsky'), 'body', 'Hello'), jsonb_build_object('account_id', st.g('slack'), 'body', 'Hello team'))))->'post'->>'id');
select st.ok('follow-ups saved', social.save_followups(st.g('t'), st.g('p'), '[{"body":"Second","delay_minutes":0},{"body":"Third","delay_minutes":30}]')->>'saved' = '2');
select st.fails('too long for Bluesky', format($q$select social.save_followups(%L, %L, jsonb_build_array(jsonb_build_object('body', repeat('a', 301))))$q$, st.g('t'), st.g('p')), '%Bluesky allows 300%');
select st.fails('no empty follow-up', format($q$select social.save_followups(%L, %L, '[{"body":" "}]')$q$, st.g('t'), st.g('p')), '%empty%');
select st.ok('a failed save keeps the old ones', jsonb_array_length(social.followups_of(st.g('t'), st.g('p'))->'items') = 2);
select st.be('view');
select st.fails('viewer can''t save follow-ups', format($q$select social.save_followups(%L, %L, '[]')$q$, st.g('t'), st.g('p')), '%only view%');
select st.fails('viewer can''t move', format($q$select social.move_post(%L, %L, now() + interval '1 day')$q$, st.g('t'), st.g('p')), '%only view%');
select st.be('owner2');
select st.fails('other company can''t read follow-ups', format($q$select social.followups_of(%L, %L)$q$, st.g('t'), st.g('p')), 'Not found');
select st.fails('other company can''t reach the post through its own', format($q$select social.save_followups(%L, %L, '[]')$q$, st.g('t2'), st.g('p')), 'Post not found');
select st.be('ed');
select st.put('copy', social.copy_post(st.g('t'), st.g('p'), null, 1)->>'first_id');
select st.ok('copies keep follow-ups', jsonb_array_length(social.followups_of(st.g('t'), st.g('copy'))->'items') = 2);

-- ------------------------------------------------------------------- approval and moving
select st.be('owner');
select social.save_settings(st.g('t'), true, 'UTC');
select social.submit_post(st.g('t'), st.g('p'));
select st.be('ed');
select st.ok('same follow-ups keep approval', social.save_followups(st.g('t'), st.g('p'), '[{"body":"Second","delay_minutes":0},{"body":"Third","delay_minutes":30}]')->>'approval_reset' = 'false');
select st.ok('changed follow-ups need approval again', social.save_followups(st.g('t'), st.g('p'), '[{"body":"Changed"},{"body":"Third","delay_minutes":30}]')->>'approval_reset' = 'true');
select st.be('owner');
select social.submit_post(st.g('t'), st.g('p'));
select st.be('ed');
select st.ok('an editor''s move needs approval again', social.move_post(st.g('t'), st.g('p'), now() + interval '2 days')->>'status' = 'draft');
select st.be('owner');
select social.submit_post(st.g('t'), st.g('p'));
select st.ok('an owner''s move stays scheduled', social.move_post(st.g('t'), st.g('p'), now() + interval '1 day')->>'status' = 'scheduled');
select st.fails('no moving into the past', format($q$select social.move_post(%L, %L, now() - interval '1 day')$q$, st.g('t'), st.g('p')), '%already passed%');

-- -------------------------------------------------------------------- rules, groups, feeds
select st.put('rule', social.save_rule(st.g('t'), null, '{"name":"Popular","metric":"likes","at_least":"10","body":"Visit our shop"}')::text);
select st.put('group', social.save_group(st.g('t'), null, jsonb_build_object('name', 'All', 'account_ids', jsonb_build_array(st.g('bsky'), st.g('slack'))))::text);
select st.put('feed', social.save_feed(st.g('t'), null, jsonb_build_object('name', 'Blog', 'url', 'https://blog.example.com/rss', 'mode', 'schedule', 'template', 'New: {title}', 'account_ids', jsonb_build_array(st.g('bsky'), st.g('slack'))))::text);
select st.fails('feeds need https', format($q$select social.save_feed(%L, null, jsonb_build_object('name','B','url','http://a.example.com','account_ids',jsonb_build_array(%L)))$q$, st.g('t'), st.g('bsky')), '%https%');
select st.fails('no accounts from elsewhere', format($q$select social.save_group(%L, null, jsonb_build_object('name','B','account_ids',jsonb_build_array(%L)))$q$, st.g('t'), gen_random_uuid()), 'Account not found');
select st.be('ed');
select st.fails('editor can''t add a rule', format($q$select social.save_rule(%L, null, '{}')$q$, st.g('t')), '%owners and admins%');
select st.fails('editor can''t add a feed', format($q$select social.save_feed(%L, null, '{}')$q$, st.g('t')), '%owners and admins%');
select st.be('owner2');
select st.fails('other company can''t delete the feed', format($q$select social.delete_automation(%L, 'feed', %L)$q$, st.g('t2'), st.g('feed')), 'Not found');
select st.fails('other company can''t see automations', format($q$select social.automation(%L)$q$, st.g('t')), 'Not found');

-- --------------------------------------------------------- our server: publish, follow-ups, results
reset role;
update social.posts set scheduled_at = now() - interval '1 minute' where id = st.g('p');
set local role anon;
select st.fails('wrong server key', $q$select planning.social_srv_followups_due('nope')$q$, '%not allowed%');
select st.fails('wrong server key for feeds', $q$select planning.social_srv_feeds_due('nope')$q$, '%not allowed%');
select st.ok('the app version live today is never given the new networks', not exists (select 1 from jsonb_array_elements(planning.social_srv_due(st.key(), 50)) x where x->>'tenant' = st.g('t')::text));
select st.ok('nor in its sync', not exists (select 1 from jsonb_array_elements(planning.social_srv_sync_list(st.key(), 100)) x where x->>'tenant' = st.g('t')::text));
create temp table due as select x from jsonb_array_elements(planning.social_srv_due(st.key(), 50, array['bluesky','slack'])) x where x->>'tenant' = st.g('t')::text;
select st.ok('the new version claims both with their keys', (select count(*) = 2 and bool_or(x->'tokens'->>'access_token' = 'SECRET2') from due));
select st.ok('claimed once only', not exists (select 1 from jsonb_array_elements(planning.social_srv_due(st.key(), 50, array['bluesky','slack'])) x where x->>'tenant' = st.g('t')::text));
select planning.social_srv_published(st.key(), (x->>'target')::uuid, 'ext-' || (x->>'platform'), null) from due;
create temp table f1 as select x from jsonb_array_elements(planning.social_srv_followups_due(st.key(), 50)) x where x->>'tenant' = st.g('t')::text;
select st.ok('only the first follow-up is due, under the post', (select count(*) = 2 and bool_and(x->>'body' = 'Changed' and x->>'parent_id' = x->>'root_id') from f1));
select planning.social_srv_followup_done(st.key(), (x->>'send')::uuid, x->>'platform' = 'bluesky', 'reply-1', 'busy', true) from f1;
select st.ok('the next one waits its 30 minutes', not exists (select 1 from jsonb_array_elements(planning.social_srv_followups_due(st.key(), 50)) x where x->>'tenant' = st.g('t')::text));
reset role;
select st.ok('a busy network is tried again later', (select status = 'waiting' and attempts = 1 and due_at > now() from social.followup_sends s join social.post_targets t on t.id = s.target_id where t.platform = 'slack' and t.post_id = st.g('p') and s.position = 1));
update social.followup_sends set due_at = now() where position = 2 and due_at is not null and tenant_id = st.g('t');
set local role anon;
select st.ok('the second goes under the first', (select count(*) = 1 and bool_and(x->>'parent_id' = 'reply-1' and x->>'root_id' = 'ext-bluesky') from jsonb_array_elements(planning.social_srv_followups_due(st.key(), 50)) x where x->>'tenant' = st.g('t')::text));
select planning.social_srv_stats(st.key(), st.g('bsky'), '[{"external_post_id":"ext-bluesky","likes":9}]');
reset role;
select st.ok('9 likes is not enough', not exists (select 1 from social.followup_sends where rule_id = st.g('rule')));
set local role anon;
select planning.social_srv_stats(st.key(), st.g('bsky'), '[{"external_post_id":"ext-bluesky","likes":12,"comments":3},{"external_post_id":"ext-bluesky","likes":"-5"}]');
select planning.social_srv_stats(st.key(), st.g('bsky'), '[{"external_post_id":"ext-bluesky","likes":40}]');
reset role;
select st.ok('12 likes adds the comment once', (select count(*) = 1 from social.followup_sends where rule_id = st.g('rule')));
select st.ok('results kept, missing ones left alone', (select likes = 40 and comments = 3 from social.post_targets where post_id = st.g('p') and platform = 'bluesky'));

-- ------------------------------------------------- stopping, marking as sent, a refused key, undoing
update social.followup_sends set status = 'failed', attempts = 3 where tenant_id = st.g('t') and position = 1 and target_id = (select id from social.post_targets where post_id = st.g('p') and platform = 'slack');
select st.put('fs', (select s.id::text from social.followup_sends s join social.post_targets t on t.id = s.target_id where t.post_id = st.g('p') and t.platform = 'slack' and s.position = 1));
set local role authenticated;
select st.be('view');
select st.fails('viewer can''t stop a follow-up', format('select social.stop_followup(%L, %L)', st.g('t'), st.g('fs')), '%only view%');
select st.be('owner2');
select st.fails('another company can''t mark it as sent', format('select social.followup_went_out(%L, %L)', st.g('t2'), st.g('fs')), 'Not found');
select st.fails('another company can''t see how posting went', format('select social.publish_state(%L, %L)', st.g('t'), st.g('p')), 'Not found');
select st.be('ed');
select social.followup_went_out(st.g('t'), st.g('fs'));
reset role;
select st.ok('marking as sent lets the next one go', (select s.due_at is not null and s.status = 'waiting' from social.followup_sends s where s.position = 2 and s.target_id = (select target_id from social.followup_sends where id = st.g('fs'))));
update social.followup_sends set due_at = now() where position = 2 and status = 'waiting' and tenant_id = st.g('t');
update social.post_targets set posted_at = null where post_id = st.g('p') and platform = 'slack';
set local role anon;
select st.ok('nothing goes under a post marked as not posted', not exists (select 1 from jsonb_array_elements(planning.social_srv_followups_due(st.key(), 50)) x where x->>'tenant' = st.g('t')::text and x->>'platform' = 'slack'));
reset role;
update social.post_targets set posted_at = now() where post_id = st.g('p') and platform = 'slack';
set local role anon;
create temp table f2 as select x from jsonb_array_elements(planning.social_srv_followups_due(st.key(), 50)) x where x->>'tenant' = st.g('t')::text and x->>'platform' = 'slack';
select st.ok('one marked as sent by hand is not used as the parent', (select x->>'parent_id' = 'ext-slack' from f2));
select planning.social_srv_followup_done(st.key(), (x->>'send')::uuid, false, null, 'key refused', false, true) from f2;
reset role;
grant select on f2 to authenticated;
select st.ok('a refused key asks to reconnect and the follow-up waits', (select status = 'waiting' and attempts = 0 from social.followup_sends where id = (select (x->>'send')::uuid from f2))
  and (select status = 'reconnect' from social.connections where account_id = st.g('slack')));
set local role authenticated;
select st.be('ed');
select social.stop_followup(st.g('t'), (select (x->>'send')::uuid from f2));
select st.ok('a stopped follow-up shows as stopped', exists (select 1 from jsonb_array_elements(social.followups_of(st.g('t'), st.g('p'))->'sends') s where s->>'status' = 'stopped'));
select st.ok('the post shows how posting went', jsonb_array_length(social.publish_state(st.g('t'), st.g('p'))) = 2);
reset role;

-- ---------------------------------------------------------------------------------- feeds
set local role anon;
select st.ok('items from an address that has changed are ignored', planning.social_srv_feed_items(st.key(), st.g('feed'), '[{"guid":"0","title":"Older","link":"https://blog.example.com/0"}]', null, 'https://other.example/feed') = 0);
reset role;
select st.ok('and don''t count as the first look', (select not started from social.feeds where id = st.g('feed')));
set local role anon;
select st.ok('the first look makes no posts', planning.social_srv_feed_items(st.key(), st.g('feed'), '[{"guid":"1","title":"Old","link":"https://blog.example.com/1"}]') = 0);
select st.ok('new items make at most 3 posts', planning.social_srv_feed_items(st.key(), st.g('feed'), (select jsonb_agg(jsonb_build_object('guid', g::text, 'title', 'Item ' || g || repeat(' long', 80), 'link', 'https://blog.example.com/' || g) order by g desc) from generate_series(1, 6) g)) = 3);
select st.ok('the rest come next time, none twice', planning.social_srv_feed_items(st.key(), st.g('feed'), (select jsonb_agg(jsonb_build_object('guid', g::text, 'title', 'Item ' || g, 'link', 'https://blog.example.com/' || g) order by g desc) from generate_series(1, 6) g)) = 2);
select st.ok('an item without a proper link is skipped', planning.social_srv_feed_items(st.key(), st.g('feed'), '[{"guid":"x","title":"Bad","link":"javascript:alert(1)"}]') = 0);
reset role;
select st.ok('feed posts are scheduled at different times with room for the link', (select count(*) = 5 and count(distinct scheduled_at) >= 3 and bool_and(p.status = 'scheduled') from social.posts p join social.feed_items i on i.post_id = p.id)
  and (select bool_and(char_length(t.body) + char_length(p.link_url) + 2 <= 300) from social.post_targets t join social.posts p on p.id = t.post_id join social.feed_items i on i.post_id = p.id where t.platform = 'bluesky'));
set local role authenticated;
select st.be('owner');
reset role;
update social.post_targets set posted_at = null, publish_status = 'failed', publish_attempts = 3 where post_id = st.g('copy');
set local role authenticated;
select st.fails('a post that failed is not quietly moved', format($q$select social.move_post(%L, %L, now() + interval '1 day')$q$, st.g('t'), st.g('copy')), '%Try again or Mark%');
reset role;
update social.followup_sends set status = 'waiting' where rule_id = st.g('rule'); -- claimed by the steps above
set local role authenticated;
select social.save_rule(st.g('t'), st.g('rule'), '{"name":"Off","metric":"likes","at_least":10,"body":"Buy","is_active":false}');
select st.ok('switching a rule off stops its waiting comment', not exists (select 1 from jsonb_array_elements(social.followups_of(st.g('t'), st.g('p'))->'sends') s where (s->>'boost')::boolean));
select social.delete_automation(st.g('t'), 'rule', st.g('rule'));
select st.ok('deleting a rule stops its waiting comment', jsonb_array_length(social.automation(st.g('t'))->'rules') = 0
  and not exists (select 1 from jsonb_array_elements(social.followups_of(st.g('t'), st.g('p'))->'sends') s where (s->>'boost')::boolean));
reset role;
