-- Undo 3080: stop the index job, drop the chunk index and helpers, restore the 4-argument keyword-only search.
-- The pgvector extension is left installed (harmless); drop it by hand with `drop extension vector` if wanted.
-- Also delete the edge function knowledge-embed in the Supabase dashboard.
begin;
do $$ begin if exists (select 1 from cron.job where jobname = 'knowledge-index') then perform cron.unschedule('knowledge-index'); end if; end $$;
drop function if exists core.knowledge_index_tick();
drop function if exists core.knowledge_search(uuid, text, text[], integer, text);
drop function if exists core.knowledge_semantic_status(uuid);
drop function if exists core.knowledge_semantic(uuid, extensions.vector, text[], integer);
drop function if exists core.knowledge_embed_save(text, jsonb);
drop function if exists core.knowledge_embed_queue(text, integer);
drop function if exists core.knowledge_embed_secret_ok(text);
drop function if exists core.knowledge_index_sync(integer);
drop function if exists core.knowledge_texts();
drop table if exists core.knowledge_chunks;
delete from vault.secrets where name = 'knowledge_embed_secret';
-- Restore the keyword-only knowledge_search exactly as 3000 created it
create or replace function core.knowledge_search(p_tenant uuid, p_query text, p_sources text[] default null, p_limit integer default 30)
returns jsonb language plpgsql stable security invoker set search_path to '' as $$
declare
  v_role text := core.knowledge_member(p_tenant);
  v_q text := left(btrim(coalesce(p_query, '')), 200);
  v_ts tsquery;
  v_like text;
  v_all text[] := array['kb', 'file', 'contract', 'crm'];
  v_src text[];
  v_limit integer := greatest(1, least(coalesce(p_limit, 30), 50));
  v_out jsonb;
begin
  v_src := case when p_sources is null or cardinality(p_sources) = 0 then v_all else p_sources end;
  if not (v_src <@ v_all) then raise exception 'Unknown source'; end if;
  if length(v_q) < 2 then
    return jsonb_build_object('query', v_q, 'results', '[]'::jsonb, 'counts', '{}'::jsonb, 'semantic', false);
  end if;
  v_ts := websearch_to_tsquery('simple', v_q);
  v_like := '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%';

  with hits as (
    -- Knowledge base pages (existing search vector)
    select 'kb'::text as source, p.id, p.title, p.updated_at as changed_at, p.body_text as body,
      '/dashboard/docs/knowledge?page=' || p.id as link, p.search as tsv, null::text as detail
    from docs.kb_pages p
    where 'kb' = any (v_src) and p.tenant_id = p_tenant and p.deleted_at is null
    union all
    -- Files: name, tags and any text already read from the file
    select 'file', d.id, d.name, d.updated_at,
      concat_ws(' ', array_to_string(d.tags, ' '), d.content_text),
      '/dashboard/docs?doc=' || d.id,
      to_tsvector('simple', concat_ws(' ', d.name, array_to_string(d.tags, ' '), left(coalesce(d.content_text, ''), 200000))),
      nullif(array_to_string(d.tags, ', '), '')
    from docs.documents d
    where 'file' = any (v_src) and d.tenant_id = p_tenant and d.deleted_at is null
    union all
    -- Contracts: title, counterparty and the contract text
    select 'contract', c.id, coalesce(nullif(c.title, ''), 'Contract ' || c.number), c.updated_at,
      concat_ws(' ', c.counterparty, c.body, c.termination_note),
      '/dashboard/docs/contracts/' || c.id,
      to_tsvector('simple', concat_ws(' ', c.title, c.counterparty, c.number::text, left(coalesce(c.body, ''), 200000), c.termination_note)),
      concat_ws(' · ', nullif(c.counterparty, ''), c.status)
    from revenue.contracts c
    where 'contract' = any (v_src) and c.tenant_id = p_tenant
    union all
    -- CRM activities: calls, meetings, notes and tasks
    select 'crm', a.id, coalesce(nullif(a.subject, ''), initcap(a.kind)), coalesce(a.updated_at, a.created_at) at time zone 'UTC',
      a.body,
      case when a.deal_id is not null then '/dashboard/crm/deal/' || a.deal_id
           when a.contact_id is not null then '/dashboard/crm/contact/' || a.contact_id
           when a.company_id is not null then '/dashboard/crm/company/' || a.company_id
           when a.lead_id is not null then '/dashboard/crm/lead/' || a.lead_id
           else '/dashboard/crm/tasks' end,
      to_tsvector('simple', concat_ws(' ', a.subject, a.kind, left(coalesce(a.body, ''), 50000))),
      initcap(a.kind)
    from crm.activities a
    where 'crm' = any (v_src) and a.tenant_id = p_tenant
  ), scored as (
    select h.*,
      h.tsv @@ v_ts as text_hit,
      h.title ilike v_like as title_hit,
      extensions.word_similarity(v_q, h.title) as sim
    from hits h
  ), ranked as (
    select s.*,
      ts_rank(s.tsv, v_ts) + case when s.title_hit then 1 else 0 end + s.sim * 0.5 as rank
    from scored s
    where s.text_hit or s.title_hit or s.sim >= 0.5
  )
  select jsonb_build_object(
    'query', v_q,
    'semantic', false,
    'counts', coalesce((select jsonb_object_agg(source, n) from (select source, count(*) n from ranked group by source) c), '{}'::jsonb),
    'results', coalesce((select jsonb_agg(jsonb_build_object(
        'source', r.source, 'id', r.id, 'title', r.title, 'link', r.link, 'updated_at', r.changed_at, 'detail', r.detail,
        'rank', round(r.rank::numeric, 4),
        'matched', case when r.text_hit and r.title_hit then 'title and text' when r.title_hit then 'title'
                        when r.text_hit then 'text' else 'similar title' end,
        'snippet', case when r.text_hit and coalesce(r.body, '') <> ''
                        then ts_headline('simple', left(r.body, 20000), v_ts, 'MaxWords=30, MinWords=12, MaxFragments=1, StartSel=<<, StopSel=>>')
                        else left(coalesce(r.body, ''), 160) end) order by r.rank desc, r.changed_at desc nulls last)
      from (select * from ranked order by rank desc, changed_at desc nulls last limit v_limit) r), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

revoke all on function core.knowledge_member(uuid), core.knowledge_search(uuid, text, text[], integer) from public, anon;
grant execute on function core.knowledge_member(uuid), core.knowledge_search(uuid, text, text[], integer) to authenticated;
delete from supabase_migrations.schema_migrations where version = '3080';
commit;
