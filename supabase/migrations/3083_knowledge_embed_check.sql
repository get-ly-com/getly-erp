-- 3083: lets the knowledge-embed function confirm the cron secret for operator test queries.
create or replace function core.knowledge_embed_check(p_secret text)
returns boolean language sql stable security definer set search_path to '' as $$
  select core.knowledge_embed_secret_ok(p_secret);
$$;
revoke all on function core.knowledge_embed_check(text) from public, anon, authenticated;
grant execute on function core.knowledge_embed_check(text) to service_role;
