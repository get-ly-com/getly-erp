-- 8520 Redlining with tracked changes (Ironclad gap plan, phase 3; docs/CONTRACTS-IRONCLAD-GAPS-PLAN.md).
--
-- "We both edit the same draft; I see their changes in red and accept or reject each one."
-- Suggestions are rows of docs.contract_comments (8510) with kind 'suggestion': replace the exact passage `anchor`
-- with `suggestion` ('' deletes it). They now come from three places (source): the other side's link, our own team,
-- and Word files sent back with tracked changes (read in the browser by frontend/lib/redline.ts).
-- `anchor_at` remembers where the passage started (0-based, in characters). A suggestion lands at that place if the
-- text there still matches, otherwise at the one and only place the passage appears; otherwise it can't be applied
-- and stays open for someone to dismiss. frontend/lib/redline.ts uses the same rule to draw it.
-- Accepting applies the chosen suggestions in one go, from the end of the text backwards, and saves ONE new version
-- (contract_versions + activity), so history and restore keep working. The existing rule stays: wording only changes
-- in draft, and moving a contract back to draft restarts its approvals. That is the approval reset.
-- Rejecting just closes them. The other side gets one email per decision telling them what happened.
-- Rules only, no AI. Additive only (the one relaxed constraint: share_id may now be empty for our own suggestions).
-- Undo: drop function docs.redline_locate(text, text, int), docs.contract_suggest(uuid, uuid, jsonb, text),
--       docs.contract_suggestion_decide(uuid, uuid, uuid[], boolean), public.contract_share_suggest(text, text, text, int, text, text);
--       alter table docs.contract_comments drop column anchor_at, status, source, decided_by, decided_at;
--       restore 8510's public.contract_share_open and docs.contract_share_list.

alter table docs.contract_comments alter column share_id drop not null;
alter table docs.contract_comments add column if not exists anchor_at int check (anchor_at >= 0);
alter table docs.contract_comments add column if not exists status text not null default 'open' check (status in ('open', 'accepted', 'rejected'));
alter table docs.contract_comments add column if not exists source text not null default 'link' check (source in ('link', 'team', 'word'));
alter table docs.contract_comments add column if not exists decided_by uuid references auth.users(id) on delete set null;
alter table docs.contract_comments add column if not exists decided_at timestamptz;
create index if not exists ix_contract_comments_open on docs.contract_comments (contract_id) where kind = 'suggestion' and status = 'open';

-- Where the passage is now (0-based), or null when it can't be placed for sure. Same rule as lib/redline.ts locate().
create or replace function docs.redline_locate(p_body text, p_anchor text, p_at int)
returns int language plpgsql immutable set search_path = '' as $$
declare v_count int;
begin
  if coalesce(p_anchor, '') = '' or p_body is null then return null; end if;
  if p_at is not null and p_at >= 0 and substr(p_body, p_at + 1, length(p_anchor)) = p_anchor then return p_at; end if;
  v_count := (length(p_body) - length(replace(p_body, p_anchor, ''))) / length(p_anchor);
  if v_count = 1 then return strpos(p_body, p_anchor) - 1; end if;
  return null;
end;
$$;

-- Our own team's suggestions, or tracked changes read from a returned Word file.
-- p_items: [{anchor, at, suggestion, note, author}] (author only used for Word: whose change it was)
create or replace function docs.contract_suggest(p_tenant uuid, p_contract uuid, p_items jsonb, p_source text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  c revenue.contracts;
  it jsonb;
  v_name text;
  v_author text;
  v_at int;
  v_added int := 0;
  v_skipped int := 0;
begin
  perform accounting.require_member(p_tenant);
  if p_source not in ('team', 'word') then raise exception 'Unknown source'; end if;
  select * into c from revenue.contracts where id = p_contract and tenant_id = p_tenant;
  if not found then raise exception 'Contract not found'; end if;
  if c.status in ('terminated', 'expired') then raise exception 'This contract has ended'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Nothing to suggest'; end if;
  if jsonb_array_length(p_items) > 200 then raise exception 'Up to 200 changes at a time'; end if;
  if (select count(*) from docs.contract_comments where contract_id = p_contract and kind = 'suggestion' and status = 'open') + jsonb_array_length(p_items) > 500 then
    raise exception 'This contract already has a lot of open changes. Accept or reject some first.';
  end if;
  select coalesce(nullif(btrim(raw_user_meta_data->>'full_name'), ''), email) into v_name from auth.users where id = auth.uid();
  v_name := coalesce(v_name, 'Us') || ' (' || coalesce((select name from public.tenants where id = p_tenant), 'us') || ')';
  for it in select * from jsonb_array_elements(p_items) loop
    if length(coalesce(it->>'anchor', '')) not between 1 and 1000 or length(coalesce(it->>'suggestion', '')) > 4000
       or coalesce(it->>'suggestion', '') = coalesce(it->>'anchor', '') or length(coalesce(it->>'note', '')) > 4000 then
      v_skipped := v_skipped + 1; continue;
    end if;
    v_at := docs.redline_locate(c.body, it->>'anchor', case when (it->>'at') ~ '^\d{1,7}$' then (it->>'at')::int end);
    if v_at is null then v_skipped := v_skipped + 1; continue; end if;
    v_author := case when p_source = 'word' and nullif(btrim(coalesce(it->>'author', '')), '') is not null
      then left(btrim(it->>'author'), 150) || ' (from Word)' else v_name end;
    insert into docs.contract_comments (tenant_id, contract_id, share_id, kind, anchor, anchor_at, suggestion, body, author_kind, author_name, author_user, source)
    values (p_tenant, p_contract, null, 'suggestion', it->>'anchor', v_at, coalesce(it->>'suggestion', ''), btrim(coalesce(it->>'note', '')),
      'internal', left(v_author, 200), auth.uid(), p_source);
    v_added := v_added + 1;
  end loop;
  if v_added > 0 then
    perform revenue.contract_event(p_contract, 'suggested',
      v_added || case when v_added = 1 then ' change suggested' else ' changes suggested' end || case when p_source = 'word' then ' from a Word file' else '' end);
  end if;
  return jsonb_build_object('added', v_added, 'skipped', v_skipped);
end;
$$;

-- Accept (apply, one new version) or reject a set of suggestions on one contract.
create or replace function docs.contract_suggestion_decide(p_tenant uuid, p_contract uuid, p_ids uuid[], p_accept boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  c revenue.contracts;
  r record;
  v_body text;
  v_limit int;
  v_applied uuid[] := '{}';
  v_skipped uuid[] := '{}';
  v_share record;
begin
  perform accounting.require_member(p_tenant);
  if coalesce(array_length(p_ids, 1), 0) = 0 then raise exception 'Choose at least one change'; end if;
  if array_length(p_ids, 1) > 500 then raise exception 'Up to 500 changes at a time'; end if;
  select * into c from revenue.contracts where id = p_contract and tenant_id = p_tenant for update;
  if not found then raise exception 'Contract not found'; end if;

  if not coalesce(p_accept, false) then
    with u as (
      update docs.contract_comments set status = 'rejected', decided_by = auth.uid(), decided_at = now()
      where contract_id = p_contract and tenant_id = p_tenant and kind = 'suggestion' and status = 'open' and id = any(p_ids)
      returning id
    ) select coalesce(array_agg(id), '{}') into v_applied from u;
    v_limit := coalesce(array_length(v_applied, 1), 0);
    if v_limit = 0 then raise exception 'Those changes are already decided'; end if;
    perform revenue.contract_event(p_contract, 'suggestions_rejected', v_limit || case when v_limit = 1 then ' change rejected' else ' changes rejected' end);
  else
    if c.status <> 'draft' then raise exception 'The wording can only change in draft. Move it back to draft first.'; end if;
    if not exists (select 1 from docs.contract_comments where contract_id = p_contract and tenant_id = p_tenant and kind = 'suggestion'
                   and status = 'open' and id = any(p_ids)) then
      raise exception 'Those changes are already decided';
    end if;
    v_body := c.body;
    v_limit := length(v_body);
    -- From the end backwards, so earlier positions stay right. A change that overlaps one already applied is skipped.
    for r in
      select x.id, x.anchor, x.suggestion, docs.redline_locate(c.body, x.anchor, x.anchor_at) as pos
      from docs.contract_comments x
      where x.contract_id = p_contract and x.tenant_id = p_tenant and x.kind = 'suggestion' and x.status = 'open' and x.id = any(p_ids)
      order by docs.redline_locate(c.body, x.anchor, x.anchor_at) desc nulls last, x.created_at
    loop
      if r.pos is null or r.pos + length(r.anchor) > v_limit then v_skipped := v_skipped || r.id; continue; end if;
      v_body := substr(v_body, 1, r.pos) || coalesce(r.suggestion, '') || substr(v_body, r.pos + length(r.anchor) + 1);
      v_limit := r.pos;
      v_applied := v_applied || r.id;
    end loop;
    if coalesce(array_length(v_applied, 1), 0) = 0 then
      raise exception 'None of those changes fit the current text any more. Reject them, or suggest them again.';
    end if;
    update docs.contract_comments set status = 'accepted', decided_by = auth.uid(), decided_at = now() where id = any(v_applied);
    update revenue.contracts set body = v_body, version = version + 1, updated_at = now() where id = p_contract returning * into c;
    insert into revenue.contract_versions (tenant_id, contract_id, version, title, body, variables, note, created_by)
    values (p_tenant, p_contract, c.version, c.title, c.body, c.variables,
      'Accepted ' || array_length(v_applied, 1) || case when array_length(v_applied, 1) = 1 then ' tracked change' else ' tracked changes' end, auth.uid());
    perform revenue.contract_event(p_contract, 'edited', 'Version ' || c.version || ': accepted ' || array_length(v_applied, 1)
      || case when array_length(v_applied, 1) = 1 then ' tracked change' else ' tracked changes' end);
  end if;

  -- Tell each person on the other side what happened to theirs (one email per link)
  for v_share in
    select s.email, s.title, s.revoked_at, s.expires_at, s.tenant_id,
      count(*) filter (where x.status = 'accepted') as accepted, count(*) filter (where x.status = 'rejected') as rejected
    from docs.contract_comments x join docs.contract_shares s on s.id = x.share_id
    where x.id = any(v_applied) group by s.id, s.email, s.title, s.revoked_at, s.expires_at, s.tenant_id
  loop
    if v_share.revoked_at is null and v_share.expires_at > now() then
      perform docs.share_mail(v_share.tenant_id, v_share.email, 'Your changes to ' || v_share.title,
        case when v_share.accepted > 0 then v_share.accepted || ' of your suggested changes ' || case when v_share.accepted = 1 then 'was' else 'were' end || ' accepted. ' else '' end
        || case when v_share.rejected > 0 then v_share.rejected || ' ' || case when v_share.rejected = 1 then 'was' else 'were' end || ' not taken. ' else '' end
        || E'\n\nOpen the link you were sent to see the details.');
    end if;
  end loop;

  return jsonb_build_object('done', coalesce(array_length(v_applied, 1), 0), 'skipped', coalesce(array_length(v_skipped, 1), 0),
    'skipped_ids', to_jsonb(v_skipped), 'version', c.version);
end;
$$;

-- The other side suggests a change: replace `anchor` (found in the text they were shown) with new text ('' deletes)
create or replace function public.contract_share_suggest(p_token text, p_session text, p_anchor text, p_at int, p_new text, p_note text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare s docs.contract_shares; v_at int; v_id uuid;
begin
  s := docs.share_by_token(p_token);
  if s.id is null then raise exception 'This link can''t be opened. It may have run out or been stopped.'; end if;
  if p_session is null or s.session_hash is distinct from docs.share_hash(p_session) or s.session_expires_at < now() then
    raise exception 'Confirm your email first';
  end if;
  if not s.can_suggest then raise exception 'This link doesn''t allow suggested changes'; end if;
  if length(coalesce(p_anchor, '')) not between 1 and 1000 then raise exception 'Select the words you want to change'; end if;
  if length(coalesce(p_new, '')) > 4000 or length(coalesce(p_note, '')) > 4000 then raise exception 'Keep it under 4,000 characters'; end if;
  if coalesce(p_new, '') = p_anchor then raise exception 'That''s the same as the text now'; end if;
  v_at := docs.redline_locate(s.body, p_anchor, p_at);
  if v_at is null then raise exception 'Select words from the contract'; end if;
  if (select count(*) from docs.contract_comments where share_id = s.id and author_kind = 'external' and created_at > now() - interval '1 hour') >= 60 then
    raise exception 'That''s a lot of changes in an hour. Try again later.';
  end if;
  insert into docs.contract_comments (tenant_id, contract_id, share_id, kind, anchor, anchor_at, suggestion, body, author_kind, author_name, source)
  values (s.tenant_id, s.contract_id, s.id, 'suggestion', p_anchor, v_at, coalesce(p_new, ''), btrim(coalesce(p_note, '')),
    'external', left(docs.share_who(s), 200), 'link')
  returning id into v_id;
  perform docs.share_log(s, 'share_suggested', docs.share_who(s) || ' suggested a change');
  perform docs.share_alert(s, docs.share_who(s) || ' suggested a change',
    'Change: "' || left(p_anchor, 200) || E'"\nTo: "' || left(coalesce(p_new, ''), 500) || '"'
    || case when btrim(coalesce(p_note, '')) <> '' then E'\nWhy: ' || left(btrim(p_note), 800) else '' end);
  return v_id;
end;
$$;

-- 8510's open, now with each comment's status and place
create or replace function public.contract_share_open(p_token text, p_session text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s docs.contract_shares; v_signed_in boolean;
begin
  s := docs.share_by_token(p_token);
  if s.id is null then raise exception 'This link can''t be opened. It may have run out or been stopped.'; end if;
  if s.last_opened_at is null or s.last_opened_at < now() - interval '1 hour' then
    perform docs.share_log(s, 'share_opened', docs.share_who(s) || ' opened the shared contract');
    if s.first_opened_at is null then
      perform docs.share_alert(s, docs.share_who(s) || ' opened your contract', docs.share_who(s) || ' opened the link you sent.');
    end if;
  end if;
  update docs.contract_shares set last_opened_at = now(), first_opened_at = coalesce(first_opened_at, now()) where id = s.id;
  v_signed_in := p_session is not null and s.session_hash = docs.share_hash(p_session) and s.session_expires_at > now();
  return jsonb_build_object(
    'title', s.title, 'body', s.body, 'version', s.version, 'company', (select name from public.tenants where id = s.tenant_id),
    'number', (select number from revenue.contracts where id = s.contract_id),
    'message', s.message, 'name', s.name, 'email_hint', regexp_replace(s.email, '^(.)[^@]*', '\1•••'),
    'expires_at', s.expires_at, 'can_comment', s.can_comment, 'can_suggest', s.can_suggest, 'can_sign', s.can_sign,
    'signed_in', v_signed_in, 'ready_at', s.ready_at,
    'comments', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'kind', x.kind, 'anchor', x.anchor, 'anchor_at', x.anchor_at,
        'suggestion', x.suggestion, 'body', x.body, 'author_kind', x.author_kind, 'author_name', x.author_name,
        'resolved', x.resolved_at is not null, 'status', x.status, 'created_at', x.created_at)
        order by x.created_at) from docs.contract_comments x where x.share_id = s.id), '[]'::jsonb));
end;
$$;

-- 8510's list, now with every suggestion on the contract (ours and Word ones too), status and place
create or replace function docs.contract_share_list(p_tenant uuid, p_contract uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform accounting.require_member(p_tenant);
  return jsonb_build_object(
    'shares', coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'email', s.email, 'name', s.name, 'version', s.version,
        'can_comment', s.can_comment, 'can_suggest', s.can_suggest, 'can_sign', s.can_sign,
        'expires_at', s.expires_at, 'revoked_at', s.revoked_at, 'verified_at', s.verified_at,
        'first_opened_at', s.first_opened_at, 'last_opened_at', s.last_opened_at, 'ready_at', s.ready_at, 'created_at', s.created_at,
        'live', s.revoked_at is null and s.expires_at > now(),
        'stale', s.version <> coalesce(c.version, 1) or s.body <> coalesce(c.body, ''))
        order by s.created_at desc)
      from docs.contract_shares s join revenue.contracts c on c.id = s.contract_id
      where s.contract_id = p_contract and s.tenant_id = p_tenant), '[]'::jsonb),
    'comments', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'share_id', x.share_id, 'kind', x.kind, 'anchor', x.anchor,
        'anchor_at', x.anchor_at, 'suggestion', x.suggestion, 'body', x.body, 'author_kind', x.author_kind, 'author_name', x.author_name,
        'source', x.source, 'status', x.status, 'decided_at', x.decided_at,
        'resolved_at', x.resolved_at, 'created_at', x.created_at) order by x.created_at)
      from docs.contract_comments x where x.contract_id = p_contract and x.tenant_id = p_tenant), '[]'::jsonb));
end;
$$;

revoke all on function docs.redline_locate(text, text, int) from public, anon;
grant execute on function docs.redline_locate(text, text, int) to authenticated;
revoke all on function docs.contract_suggest(uuid, uuid, jsonb, text), docs.contract_suggestion_decide(uuid, uuid, uuid[], boolean) from public, anon;
grant execute on function docs.contract_suggest(uuid, uuid, jsonb, text), docs.contract_suggestion_decide(uuid, uuid, uuid[], boolean) to authenticated;
revoke all on function public.contract_share_suggest(text, text, text, int, text, text) from public;
grant execute on function public.contract_share_suggest(text, text, text, int, text, text) to anon, authenticated;
revoke all on function docs.contract_share_list(uuid, uuid) from public, anon;
grant execute on function docs.contract_share_list(uuid, uuid) to authenticated;
revoke all on function public.contract_share_open(text, text) from public;
grant execute on function public.contract_share_open(text, text) to anon, authenticated;
