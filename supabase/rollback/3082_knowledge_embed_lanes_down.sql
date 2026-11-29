-- Undo 3082: back to the single-call queue and tick from 3080
begin;
drop function if exists core.knowledge_embed_queue(text, integer, integer, integer);
create or replace function core.knowledge_embed_queue(p_secret text, p_limit integer default 16)
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  if not core.knowledge_embed_secret_ok(p_secret) then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('source', k.source, 'source_id', k.source_id, 'chunk_no', k.chunk_no,
      'doc_hash', k.doc_hash, 'content', k.content))
    from (select * from core.knowledge_chunks where embedding is null order by created_at, source, source_id, chunk_no
          limit greatest(1, least(coalesce(p_limit, 16), 64))) k), '[]'::jsonb);
end;
$$;
revoke all on function core.knowledge_embed_queue(text, integer) from public, anon, authenticated;
grant execute on function core.knowledge_embed_queue(text, integer) to service_role;
create or replace function core.knowledge_index_tick()
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_sync jsonb; v_secret text;
begin
  v_sync := core.knowledge_index_sync(2000);
  if (v_sync->>'waiting')::integer > 0 then
    select s.decrypted_secret into v_secret from vault.decrypted_secrets s where s.name = 'knowledge_embed_secret';
    perform net.http_post(
      url := 'https://tgnlwebvbuppafytztym.supabase.co/functions/v1/knowledge-embed',
      body := jsonb_build_object('mode', 'index'),
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-embed-secret', v_secret),
      timeout_milliseconds := 60000);
  end if;
  return v_sync;
end;
$$;
revoke all on function core.knowledge_index_tick() from public, anon, authenticated;
delete from supabase_migrations.schema_migrations where version = '3082';
commit;
