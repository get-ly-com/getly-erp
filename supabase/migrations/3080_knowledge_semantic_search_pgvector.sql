-- 3080: meaning-based (semantic) search for core.knowledge_search, on pgvector.
-- Turns on the pgvector extension, keeps an index of text pieces ("chunks") from knowledge base pages, files,
-- contracts and CRM notes, and fills their embeddings with the gte-small model that runs inside Supabase
-- (edge function knowledge-embed). No outside AI provider sees the text and nothing is charged.
-- Search still runs as the signed-in person: a meaning match only shows if they can already open the record.
-- Keyword search is unchanged and still works on its own; meaning matches are added on top when the query's
-- embedding is passed in.

create extension if not exists vector with schema extensions;

create table if not exists core.knowledge_chunks (
  source text not null check (source in ('kb', 'file', 'contract', 'crm')),
  source_id uuid not null,
  chunk_no integer not null,
  tenant_id uuid not null,
  content text not null,
  doc_hash text not null,
  embedding extensions.vector(384),
  embedded_at timestamptz,
  created_at timestamptz not null default now(),
  primary key (source, source_id, chunk_no)
);
create index if not exists knowledge_chunks_tenant on core.knowledge_chunks (tenant_id, source);
create index if not exists knowledge_chunks_pending on core.knowledge_chunks (created_at) where embedding is null;
create index if not exists knowledge_chunks_embedding on core.knowledge_chunks using hnsw (embedding extensions.vector_cosine_ops);
alter table core.knowledge_chunks enable row level security;
revoke all on core.knowledge_chunks from public, anon, authenticated;

-- Shared secret the cron job sends to the edge function, so only it can pull the queue
do $$ begin
  if not exists (select 1 from vault.secrets where name = 'knowledge_embed_secret') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'knowledge_embed_secret', 'Cron to knowledge-embed edge function (3080)');
  end if;
end $$;

-- The searchable text of every record, one row per record (same fields keyword search uses)
create or replace function core.knowledge_texts()
returns table (tenant_id uuid, source text, source_id uuid, title text, body text)
language sql stable security definer set search_path to '' as $$
  select p.tenant_id, 'kb', p.id, p.title, left(coalesce(p.body_text, ''), 20000)
  from docs.kb_pages p where p.deleted_at is null
  union all
  select d.tenant_id, 'file', d.id, d.name, left(concat_ws(' ', array_to_string(d.tags, ' '), d.content_text), 20000)
  from docs.documents d where d.deleted_at is null
  union all
  select c.tenant_id, 'contract', c.id, coalesce(nullif(c.title, ''), 'Contract ' || c.number),
    left(concat_ws(' ', c.counterparty, c.body, c.termination_note), 20000)
  from revenue.contracts c
  union all
  select a.tenant_id, 'crm', a.id, coalesce(nullif(a.subject, ''), initcap(a.kind)), left(coalesce(a.body, ''), 20000)
  from crm.activities a;
$$;
revoke all on function core.knowledge_texts() from public, anon, authenticated;

-- Bring the chunk index in line with the records: new or changed records are re-cut (embeddings cleared),
-- deleted records lose their chunks. Pieces are ~800 characters with 100 characters of overlap.
create or replace function core.knowledge_index_sync(p_limit integer default 2000)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_removed integer := 0; v_docs integer := 0; v_chunks integer := 0;
begin
  delete from core.knowledge_chunks k
  where not exists (select 1 from core.knowledge_texts() t where t.source = k.source and t.source_id = k.source_id);
  get diagnostics v_removed = row_count;

  create temp table _kn_changed on commit drop as
    select t.*, md5(coalesce(t.title, '') || E'\n' || coalesce(t.body, '')) as h
    from core.knowledge_texts() t
    where length(btrim(coalesce(t.title, '') || coalesce(t.body, ''))) >= 3
      and not exists (select 1 from core.knowledge_chunks k
                      where k.source = t.source and k.source_id = t.source_id and k.chunk_no = 0
                        and k.doc_hash = md5(coalesce(t.title, '') || E'\n' || coalesce(t.body, '')))
    limit greatest(1, least(coalesce(p_limit, 2000), 20000));
  get diagnostics v_docs = row_count;

  delete from core.knowledge_chunks k using _kn_changed c where k.source = c.source and k.source_id = c.source_id;

  insert into core.knowledge_chunks (source, source_id, chunk_no, tenant_id, content, doc_hash)
  select c.source, c.source_id, (g.i / 700)::integer, c.tenant_id,
    left(coalesce(c.title, '') || case when coalesce(c.body, '') <> '' then E'\n' || substr(c.body, g.i + 1, 800) else '' end, 1000),
    c.h
  from _kn_changed c
  cross join lateral generate_series(0, greatest(length(coalesce(c.body, '')) - 1, 0), 700) as g(i);
  get diagnostics v_chunks = row_count;

  drop table if exists _kn_changed;
  return jsonb_build_object('removed', v_removed, 'records', v_docs, 'chunks', v_chunks,
    'waiting', (select count(*) from core.knowledge_chunks where embedding is null));
end;
$$;
revoke all on function core.knowledge_index_sync(integer) from public, anon, authenticated;

create or replace function core.knowledge_embed_secret_ok(p_secret text)
returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce(p_secret, '') <> '' and exists (
    select 1 from vault.decrypted_secrets s where s.name = 'knowledge_embed_secret' and s.decrypted_secret = p_secret);
$$;
revoke all on function core.knowledge_embed_secret_ok(text) from public, anon, authenticated;

-- Edge function pulls pieces that still need an embedding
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

-- ...and writes them back (skipped if the record changed in the meantime)
create or replace function core.knowledge_embed_save(p_secret text, p_items jsonb)
returns integer language plpgsql security definer set search_path to '' as $$
declare v_n integer;
begin
  if not core.knowledge_embed_secret_ok(p_secret) then raise exception 'Not allowed'; end if;
  update core.knowledge_chunks k set embedding = (i->>'embedding')::extensions.vector(384), embedded_at = now()
  from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) i
  where k.source = i->>'source' and k.source_id = (i->>'source_id')::uuid and k.chunk_no = (i->>'chunk_no')::integer
    and k.doc_hash = i->>'doc_hash';
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;
revoke all on function core.knowledge_embed_save(text, jsonb) from public, anon, authenticated;
grant execute on function core.knowledge_embed_save(text, jsonb) to service_role;

-- Closest records by meaning for one company (best piece per record). Members only.
create or replace function core.knowledge_semantic(p_tenant uuid, p_embedding extensions.vector, p_sources text[], p_k integer default 60)
returns table (source text, source_id uuid, similarity double precision, content text)
language plpgsql stable security definer set search_path to '' as $$
begin
  if core.knowledge_member(p_tenant) is null then raise exception 'Not a member of this company'; end if;
  if p_embedding is null then return; end if;
  if extensions.vector_dims(p_embedding) <> 384 then raise exception 'Embedding must have 384 numbers'; end if;
  return query
    select distinct on (n.source, n.source_id) n.source, n.source_id, n.sim, n.content
    from (select k.source, k.source_id, k.content, 1 - (k.embedding operator(extensions.<=>) p_embedding::extensions.vector(384)) as sim
          from core.knowledge_chunks k
          where k.tenant_id = p_tenant and k.embedding is not null and k.source = any (p_sources)
          order by k.embedding operator(extensions.<=>) p_embedding::extensions.vector(384)
          limit greatest(1, least(coalesce(p_k, 60), 200)) * 4) n
    order by n.source, n.source_id, n.sim desc;
end;
$$;
revoke all on function core.knowledge_semantic(uuid, extensions.vector, text[], integer) from public, anon;
grant execute on function core.knowledge_semantic(uuid, extensions.vector, text[], integer) to authenticated;

-- How much of the company's knowledge is indexed by meaning (for the search page)
create or replace function core.knowledge_semantic_status(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if core.knowledge_member(p_tenant) is null then raise exception 'Not a member of this company'; end if;
  return (select jsonb_build_object('pieces', count(*), 'ready', count(*) filter (where embedding is not null),
            'waiting', count(*) filter (where embedding is null), 'last_indexed', max(embedded_at))
          from core.knowledge_chunks where tenant_id = p_tenant);
end;
$$;
revoke all on function core.knowledge_semantic_status(uuid) from public, anon;
grant execute on function core.knowledge_semantic_status(uuid) to authenticated;

-- knowledge_search gains p_embedding (the query's embedding as '[n,n,...]'). The 4-argument version is
-- replaced rather than overloaded so the API never sees two matching functions.
drop function if exists core.knowledge_search(uuid, text, text[], integer);
create or replace function core.knowledge_search(p_tenant uuid, p_query text, p_sources text[] default null::text[],
  p_limit integer default 30, p_embedding text default null)
returns jsonb language plpgsql stable set search_path to '' as $function$
declare
  v_role text := core.knowledge_member(p_tenant);
  v_q text := left(btrim(coalesce(p_query, '')), 200);
  v_ts tsquery;
  v_like text;
  v_all text[] := array['kb', 'file', 'contract', 'crm'];
  v_src text[];
  v_limit integer := greatest(1, least(coalesce(p_limit, 30), 50));
  v_emb extensions.vector;
  v_sem boolean := false;
  v_min double precision := 0.80;  -- gte-small: below this the meaning match is usually noise
  v_out jsonb;
begin
  v_src := case when p_sources is null or cardinality(p_sources) = 0 then v_all else p_sources end;
  if not (v_src <@ v_all) then raise exception 'Unknown source'; end if;
  if length(v_q) < 2 then
    return jsonb_build_object('query', v_q, 'results', '[]'::jsonb, 'counts', '{}'::jsonb, 'semantic', false);
  end if;
  if nullif(btrim(coalesce(p_embedding, '')), '') is not null then
    v_emb := p_embedding::extensions.vector;
    v_sem := true;
  end if;
  v_ts := websearch_to_tsquery('simple', v_q);
  v_like := '%' || replace(replace(replace(v_q, '\', '\\'), '%', '\%'), '_', '\_') || '%';

  with sem as (
    select s.source, s.source_id, s.similarity, s.content
    from core.knowledge_semantic(p_tenant, v_emb, v_src, 60) s
    where v_sem and s.similarity >= v_min
  ), hits as (
    select 'kb'::text as source, p.id, p.title, p.updated_at as changed_at, p.body_text as body,
      '/dashboard/docs/knowledge?page=' || p.id as link, p.search as tsv, null::text as detail
    from docs.kb_pages p
    where 'kb' = any (v_src) and p.tenant_id = p_tenant and p.deleted_at is null
    union all
    select 'file', d.id, d.name, d.updated_at,
      concat_ws(' ', array_to_string(d.tags, ' '), d.content_text),
      '/dashboard/docs?doc=' || d.id,
      to_tsvector('simple', concat_ws(' ', d.name, array_to_string(d.tags, ' '), left(coalesce(d.content_text, ''), 200000))),
      nullif(array_to_string(d.tags, ', '), '')
    from docs.documents d
    where 'file' = any (v_src) and d.tenant_id = p_tenant and d.deleted_at is null
    union all
    select 'contract', c.id, coalesce(nullif(c.title, ''), 'Contract ' || c.number), c.updated_at,
      concat_ws(' ', c.counterparty, c.body, c.termination_note),
      '/dashboard/docs/contracts/' || c.id,
      to_tsvector('simple', concat_ws(' ', c.title, c.counterparty, c.number::text, left(coalesce(c.body, ''), 200000), c.termination_note)),
      concat_ws(' · ', nullif(c.counterparty, ''), c.status)
    from revenue.contracts c
    where 'contract' = any (v_src) and c.tenant_id = p_tenant
    union all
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
    -- hits only holds rows this person can read, so a meaning match on anything else never shows
    select h.*,
      h.tsv @@ v_ts as text_hit,
      h.title ilike v_like as title_hit,
      extensions.word_similarity(v_q, h.title) as sim,
      s.similarity as meaning, s.content as meaning_text
    from hits h
    left join sem s on s.source = h.source and s.source_id = h.id
  ), ranked as (
    select s.*,
      ts_rank(s.tsv, v_ts) + case when s.title_hit then 1 else 0 end + s.sim * 0.5
        + coalesce((s.meaning - v_min) * 5, 0) as rank
    from scored s
    where s.text_hit or s.title_hit or s.sim >= 0.5 or s.meaning is not null
  )
  select jsonb_build_object(
    'query', v_q,
    'semantic', v_sem,
    'counts', coalesce((select jsonb_object_agg(source, n) from (select source, count(*) n from ranked group by source) c), '{}'::jsonb),
    'results', coalesce((select jsonb_agg(jsonb_build_object(
        'source', r.source, 'id', r.id, 'title', r.title, 'link', r.link, 'updated_at', r.changed_at, 'detail', r.detail,
        'rank', round(r.rank::numeric, 4),
        'meaning', case when r.meaning is null then null else round(r.meaning::numeric, 3) end,
        'matched', case when r.text_hit and r.title_hit then 'title and text' when r.title_hit then 'title'
                        when r.text_hit then 'text' when r.sim >= 0.5 then 'similar title' else 'meaning' end,
        'snippet', case when r.text_hit and coalesce(r.body, '') <> ''
                        then ts_headline('simple', left(r.body, 20000), v_ts, 'MaxWords=30, MinWords=12, MaxFragments=1, StartSel=<<, StopSel=>>')
                        when r.meaning_text is not null then left(r.meaning_text, 200)
                        else left(coalesce(r.body, ''), 160) end) order by r.rank desc, r.changed_at desc nulls last)
      from (select * from ranked order by rank desc, changed_at desc nulls last limit v_limit) r), '[]'::jsonb))
  into v_out;
  return v_out;
end $function$;
revoke all on function core.knowledge_search(uuid, text, text[], integer, text) from public, anon;
grant execute on function core.knowledge_search(uuid, text, text[], integer, text) to authenticated;

-- Every minute: re-cut changed records, then wake the edge function if pieces are waiting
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

do $$ begin
  if exists (select 1 from cron.job where jobname = 'knowledge-index') then perform cron.unschedule('knowledge-index'); end if;
  perform cron.schedule('knowledge-index', '* * * * *', 'select core.knowledge_index_tick()');
end $$;
