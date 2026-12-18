-- 8483: Inline comments on knowledge base pages (kb-coedit2).
-- A top-level comment can be pinned to a piece of text on the page: which block it is in (the editor's block id),
-- the quoted words, a few words before and after, and the character offsets inside the block.
-- The page re-finds the text by searching for the quote (with the words around it) when the page has changed, so
-- anchors survive edits. When the quoted text is gone the screen lists the comment as "text was changed".
-- Additive only: five nullable columns and two new functions. Existing functions are not changed.
-- Undo: supabase/rollback/8483_kb_inline_comments_down.sql

alter table docs.kb_comments
  add column if not exists anchor_block text check (anchor_block is null or length(anchor_block) <= 64),
  add column if not exists anchor_quote text check (anchor_quote is null or length(anchor_quote) <= 500),
  add column if not exists anchor_prefix text check (anchor_prefix is null or length(anchor_prefix) <= 64),
  add column if not exists anchor_suffix text check (anchor_suffix is null or length(anchor_suffix) <= 64),
  add column if not exists anchor_start integer check (anchor_start is null or anchor_start >= 0),
  add column if not exists anchor_end integer check (anchor_end is null or anchor_end >= 0);

-- Pin a comment to text. Only the comment's author, only on a top-level comment.
create or replace function docs.kb_comment_anchor(p_tenant uuid, p_comment uuid, p_anchor jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare
  v_c docs.kb_comments;
  v_quote text := left(btrim(coalesce(p_anchor->>'quote', '')), 500);
  v_start integer;
  v_end integer;
begin
  select * into v_c from docs.kb_comments where id = p_comment and tenant_id = p_tenant and deleted_at is null;
  if not found then raise exception 'That comment was not found'; end if;
  perform docs.kb_readable(p_tenant, v_c.page_id);
  if v_c.created_by is distinct from auth.uid() then raise exception 'Only the person who wrote the comment can pin it'; end if;
  if v_c.parent_id is not null then raise exception 'Replies follow their first comment'; end if;
  if v_quote = '' then raise exception 'Select some text to comment on'; end if;
  begin
    v_start := greatest(0, (p_anchor->>'start')::integer);
    v_end := greatest(v_start, (p_anchor->>'end')::integer);
  exception when others then
    v_start := null; v_end := null;
  end;
  update docs.kb_comments set
    anchor_block = nullif(left(coalesce(p_anchor->>'block', ''), 64), ''),
    anchor_quote = v_quote,
    anchor_prefix = nullif(left(coalesce(p_anchor->>'prefix', ''), 64), ''),
    anchor_suffix = nullif(left(coalesce(p_anchor->>'suffix', ''), 64), ''),
    anchor_start = v_start, anchor_end = v_end,
    quote = coalesce(quote, v_quote)
  where id = p_comment;
  return json_build_object('id', p_comment);
end;
$$;

-- The anchors of a page's comments (open and resolved), for highlighting.
create or replace function docs.kb_comment_anchors(p_tenant uuid, p_page uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.kb_readable(p_tenant, p_page);
  return (select coalesce(json_agg(json_build_object(
      'id', c.id, 'block', c.anchor_block, 'quote', c.anchor_quote, 'prefix', c.anchor_prefix, 'suffix', c.anchor_suffix,
      'start', c.anchor_start, 'end', c.anchor_end, 'resolved', c.resolved_at is not null,
      'author', docs.sop_person(c.created_by), 'body', left(c.body, 200),
      'replies', (select count(*) from docs.kb_comments r where r.parent_id = c.id and r.deleted_at is null))
    order by c.created_at), '[]'::json)
    from docs.kb_comments c
    where c.page_id = p_page and c.tenant_id = p_tenant and c.parent_id is null and c.deleted_at is null and c.anchor_quote is not null);
end;
$$;

revoke all on function docs.kb_comment_anchor(uuid, uuid, jsonb), docs.kb_comment_anchors(uuid, uuid) from public, anon;
grant execute on function docs.kb_comment_anchor(uuid, uuid, jsonb), docs.kb_comment_anchors(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
