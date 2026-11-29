-- 3082: edge functions only get ~2s of CPU per call, so the embedder works one piece per call in several
-- parallel "lanes". Each lane takes its own share of the queue so two calls never embed the same piece.
drop function if exists core.knowledge_embed_queue(text, integer);
create or replace function core.knowledge_embed_queue(p_secret text, p_limit integer default 1, p_lane integer default 0, p_lanes integer default 1)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_lanes integer := greatest(1, least(coalesce(p_lanes, 1), 32));
begin
  if not core.knowledge_embed_secret_ok(p_secret) then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('source', k.source, 'source_id', k.source_id, 'chunk_no', k.chunk_no,
      'doc_hash', k.doc_hash, 'content', k.content))
    from (select * from core.knowledge_chunks c
          where c.embedding is null
            and abs(hashtext(c.source || c.source_id::text || c.chunk_no::text)) % v_lanes = greatest(0, coalesce(p_lane, 0)) % v_lanes
          order by c.created_at, c.source, c.source_id, c.chunk_no
          limit greatest(1, least(coalesce(p_limit, 1), 64))) k), '[]'::jsonb);
end;
$$;
revoke all on function core.knowledge_embed_queue(text, integer, integer, integer) from public, anon, authenticated;
grant execute on function core.knowledge_embed_queue(text, integer, integer, integer) to service_role;

-- Tick: re-cut changed records, then start one call per lane (up to 6) while pieces are waiting
create or replace function core.knowledge_index_tick()
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_sync jsonb; v_secret text; v_waiting integer; v_lanes integer;
begin
  v_sync := core.knowledge_index_sync(2000);
  v_waiting := (v_sync->>'waiting')::integer;
  if v_waiting > 0 then
    select s.decrypted_secret into v_secret from vault.decrypted_secrets s where s.name = 'knowledge_embed_secret';
    v_lanes := least(6, v_waiting);
    for i in 0 .. v_lanes - 1 loop
      perform net.http_post(
        url := 'https://tgnlwebvbuppafytztym.supabase.co/functions/v1/knowledge-embed',
        body := jsonb_build_object('mode', 'index', 'lane', i, 'lanes', v_lanes),
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-embed-secret', v_secret),
        timeout_milliseconds := 30000);
    end loop;
  end if;
  return v_sync;
end;
$$;
revoke all on function core.knowledge_index_tick() from public, anon, authenticated;
