-- Undo 3000 (AI model routing + knowledge search). Removes the routing tables, every company's routing choices,
-- the search function and the two price rows 3000 added. Settings → AI (928) and its data are not touched.
-- Price rows are kept if any AI call was already metered on them (so past usage still has its price).
begin;
drop function if exists core.knowledge_search(uuid, text, text[], integer);
drop function if exists core.knowledge_member(uuid);
drop function if exists core.ai_routing_set_feature(uuid, text, text, text);
drop function if exists core.ai_routing_save(uuid, jsonb);
drop function if exists core.ai_routing_status(uuid);
drop function if exists core.ai_route(uuid, text);
drop function if exists core.ai_pick(uuid, text);
drop table if exists core.ai_feature_routes;
drop table if exists core.ai_route_policy;
drop table if exists core.ai_features;
drop table if exists core.ai_models;
delete from core.ai_prices p
 where p.model in ('claude-sonnet-5-5', 'claude-opus-5-5')
   and not exists (select 1 from core.ai_usage u where u.model = p.model);
delete from supabase_migrations.schema_migrations where name = '3000_ai_model_routing_knowledge_search';
commit;
notify pgrst, 'reload schema';
