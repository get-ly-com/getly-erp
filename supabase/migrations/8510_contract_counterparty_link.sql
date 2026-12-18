-- 8510 Counterparty link (Ironclad gap plan, phase 2; docs/CONTRACTS-IRONCLAD-GAPS-PLAN.md).
--
-- "I send one link. They read, comment, suggest changes and say they're ready to sign; I see every move."
-- From a contract's page a member shares it with one person on the other side. They get a link /c/<token>:
-- no ErpJoy login. Opening it shows only that contract's text as it was when shared, plus the comments on that
-- share. Before they can write anything they confirm their email with a 6-digit code we email them, which gives
-- the browser a session secret for 12 hours. They can comment, suggest new wording for a passage, and say
-- "Ready to sign". Every move lands in the contract's activity, alerts the owner in the app and by email.
-- Signing itself stays in the existing E-sign flow: "Ready to sign" tells the owner to send it.
--
-- Security
--   * The link token is 32 random bytes; only its SHA-256 is stored. Same for codes and session secrets.
--   * Links expire (1 to 90 days) and can be revoked at any time. A wrong, expired or revoked token gets the
--     same "can't be opened" answer.
--   * Public functions live in schema public (anon has no use of schema docs) as public.contract_share_*; they are SECURITY DEFINER, take the raw token, and only ever read the one share it matches.
--   * Throttles in the database: 5 codes an hour per link, 5 tries per code, 60 comments an hour per link.
--     The /api/docs/share route adds a per-address limit in front.
--   * Owner functions call accounting.require_member. Tables have RLS read for members, no direct writes.
-- Rules only, no AI. Additive only.
-- Undo: drop the functions below (docs.share_*, docs.contract_share_*, docs.contract_comment_*, public.contract_share_*),
--       drop table docs.contract_comments, docs.contract_shares.

create table if not exists docs.contract_shares (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  contract_id uuid not null references revenue.contracts(id) on delete cascade,
  version int not null default 1,
  title text not null,
  body text not null default '' check (length(body) <= 400000),
  email text not null check (email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' and length(email) <= 200),
  name text check (length(name) <= 120),
  message text check (length(message) <= 2000),
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  can_comment boolean not null default true,
  can_suggest boolean not null default true,
  can_sign boolean not null default true,
  expires_at timestamptz not null,
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id) on delete set null,
  code_hash text,
  code_expires_at timestamptz,
  code_tries int not null default 0,
  codes_sent_at timestamptz[] not null default '{}',
  session_hash text,
  session_expires_at timestamptz,
  verified_at timestamptz,
  first_opened_at timestamptz,
  last_opened_at timestamptz,
  ready_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists ix_contract_shares_contract on docs.contract_shares (contract_id, created_at desc);

create table if not exists docs.contract_comments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  contract_id uuid not null references revenue.contracts(id) on delete cascade,
  share_id uuid not null references docs.contract_shares(id) on delete cascade,
  kind text not null default 'comment' check (kind in ('comment', 'suggestion')),
  anchor text check (length(anchor) <= 1000),
  suggestion text check (length(suggestion) <= 4000),
  body text not null default '' check (length(body) <= 4000),
  author_kind text not null check (author_kind in ('internal', 'external')),
  author_name text not null check (length(author_name) <= 200),
  author_user uuid references auth.users(id) on delete set null,
  resolved_at timestamptz,
  resolved_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (kind = 'comment' or (anchor is not null and suggestion is not null)),
  check (length(btrim(body)) > 0 or kind = 'suggestion')
);
create index if not exists ix_contract_comments_share on docs.contract_comments (share_id, created_at);
create index if not exists ix_contract_comments_contract on docs.contract_comments (contract_id, created_at);

alter table docs.contract_shares enable row level security;
alter table docs.contract_comments enable row level security;
drop policy if exists contract_shares_read on docs.contract_shares;
create policy contract_shares_read on docs.contract_shares for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = contract_shares.tenant_id and m.user_id = auth.uid()));
drop policy if exists contract_comments_read on docs.contract_comments;
create policy contract_comments_read on docs.contract_comments for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = contract_comments.tenant_id and m.user_id = auth.uid()));
revoke all on docs.contract_shares, docs.contract_comments from anon, public;
revoke insert, update, delete on docs.contract_shares, docs.contract_comments from authenticated;
-- Hashes stay out of reach even for members: read the share list through docs.contract_share_list.
revoke select on docs.contract_shares from authenticated;
grant select (id, tenant_id, contract_id, version, title, email, name, can_comment, can_suggest, can_sign, expires_at, revoked_at,
  verified_at, first_opened_at, last_opened_at, ready_at, created_by, created_at) on docs.contract_shares to authenticated;
grant select on docs.contract_comments to authenticated;

-- ---------- helpers (not callable from outside) ----------

create or replace function docs.share_hash(p_value text)
returns text language sql immutable set search_path = '' as $$
  select encode(extensions.digest(convert_to(coalesce(p_value, ''), 'UTF8'), 'sha256'), 'hex');
$$;

-- The live share a raw token points at, or nothing. Locks the row so code and session checks can't race.
create or replace function docs.share_by_token(p_token text)
returns docs.contract_shares language plpgsql security definer set search_path = '' as $$
declare s docs.contract_shares;
begin
  if coalesce(p_token, '') !~ '^[A-Za-z0-9_-]{40,64}$' then return null; end if;
  select * into s from docs.contract_shares where token_hash = docs.share_hash(p_token) for update;
  if not found or s.revoked_at is not null or s.expires_at < now() then return null; end if;
  if (select status from revenue.contracts where id = s.contract_id) in ('terminated') then return null; end if;
  return s;
end;
$$;

-- Sends one plain-text email straight away through Resend (the same key and sender the reminder emails use).
-- Returns false when email is not connected or the company is a demo; callers say so instead of failing.
create or replace function docs.share_mail(p_tenant uuid, p_to text, p_subject text, p_text text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare api_key text; sender text; org text;
begin
  if coalesce(demo.is_demo_tenant(p_tenant), false) then return false; end if;
  select decrypted_secret into api_key from vault.decrypted_secrets where name = 'resend_api_key' limit 1;
  select decrypted_secret into sender from vault.decrypted_secrets where name = 'reminder_email_from' limit 1;
  if api_key is null or sender is null or p_to is null then return false; end if;
  select name into org from public.tenants where id = p_tenant;
  perform net.http_post(url := 'https://api.resend.com/emails',
    body := jsonb_build_object('from', '"' || replace(left(coalesce(org, 'ErpJoy'), 80), '"', '') || '" <' || core.email_sender_address(p_tenant, sender) || '>',
      'to', jsonb_build_array(p_to), 'subject', left(p_subject, 200), 'text', p_text),
    headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'), timeout_milliseconds := 8000);
  return true;
end;
$$;

-- Tells the contract's owner (or whoever made the link) in the app and by email.
create or replace function docs.share_alert(s docs.contract_shares, p_title text, p_body text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_owner uuid; v_mail text; v_number int;
begin
  select coalesce(owner_id, created_by), number into v_owner, v_number from revenue.contracts where id = s.contract_id;
  v_owner := coalesce(v_owner, s.created_by);
  if v_owner is null then return; end if;
  perform revenue.notify(s.tenant_id, array[v_owner], p_title, p_body, '/dashboard/docs/contracts/' || s.contract_id, null);
  select email into v_mail from auth.users where id = v_owner;
  if v_mail is not null then
    perform docs.share_mail(s.tenant_id, v_mail, p_title || ' — ' || s.title,
      p_body || E'\n\nContract #' || coalesce(v_number::text, '') || ': ' || s.title
      || E'\nOpen it in ErpJoy: https://app.erpjoy.com/dashboard/docs/contracts/' || s.contract_id);
  end if;
end;
$$;

create or replace function docs.share_log(s docs.contract_shares, p_kind text, p_detail text)
returns void language sql security definer set search_path = '' as $$
  insert into revenue.contract_events (tenant_id, contract_id, kind, detail, actor)
  values (s.tenant_id, s.contract_id, p_kind, left(p_detail, 1000), auth.uid());
$$;

create or replace function docs.share_who(s docs.contract_shares)
returns text language sql immutable set search_path = '' as $$
  select coalesce(nullif(btrim(s.name), ''), s.email);
$$;

-- ---------- owner side ----------

create or replace function docs.contract_share_create(p_tenant uuid, p_contract uuid, p_email text, p_name text,
  p_days int, p_can_comment boolean, p_can_suggest boolean, p_can_sign boolean, p_message text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  c revenue.contracts;
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_token text := translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/=', '-_');
  v_id uuid;
  v_mailed boolean;
  v_days int := coalesce(p_days, 14);
begin
  perform accounting.require_member(p_tenant);
  select * into c from revenue.contracts where id = p_contract and tenant_id = p_tenant;
  if not found then raise exception 'Contract not found'; end if;
  if c.status in ('terminated', 'expired') then raise exception 'This contract has ended, so it can''t be shared for review'; end if;
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(v_email) > 200 then raise exception 'Enter the other side''s email address'; end if;
  if v_days not between 1 and 90 then raise exception 'The link can last 1 to 90 days'; end if;
  if length(coalesce(p_message, '')) > 2000 then raise exception 'Keep the message under 2,000 characters'; end if;
  if length(coalesce(c.body, '')) = 0 then raise exception 'Write the contract text before sharing it'; end if;
  if (select count(*) from docs.contract_shares where contract_id = p_contract and revoked_at is null and expires_at > now()) >= 20 then
    raise exception 'This contract already has 20 open links. Stop some first.';
  end if;
  insert into docs.contract_shares (tenant_id, contract_id, version, title, body, email, name, message, token_hash,
    can_comment, can_suggest, can_sign, expires_at, created_by)
  values (p_tenant, p_contract, coalesce(c.version, 1), c.title, c.body, v_email, nullif(left(btrim(coalesce(p_name, '')), 120), ''),
    nullif(btrim(coalesce(p_message, '')), ''), docs.share_hash(v_token),
    coalesce(p_can_comment, true), coalesce(p_can_suggest, true), coalesce(p_can_sign, true), now() + make_interval(days => v_days), auth.uid())
  returning id into v_id;
  v_mailed := docs.share_mail(p_tenant, v_email, 'Please review: ' || c.title,
    coalesce((select name from public.tenants where id = p_tenant), 'We') || ' shared a contract with you to review.'
    || coalesce(E'\n\n' || nullif(btrim(coalesce(p_message, '')), ''), '')
    || E'\n\nOpen it here (no account needed):\nhttps://app.erpjoy.com/c/' || v_token
    || E'\n\nThe link works until ' || to_char(now() + make_interval(days => v_days), 'DD Mon YYYY') || '. Don''t forward it: anyone with it can read the contract.');
  perform revenue.contract_event(p_contract, 'shared', 'Shared with ' || v_email || case when v_mailed then '' else ' (email not sent, copy the link)' end);
  return jsonb_build_object('id', v_id, 'token', v_token, 'path', '/c/' || v_token, 'emailed', v_mailed);
end;
$$;

create or replace function docs.contract_share_revoke(p_tenant uuid, p_share uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare s docs.contract_shares;
begin
  perform accounting.require_member(p_tenant);
  update docs.contract_shares set revoked_at = now(), revoked_by = auth.uid(), session_hash = null, code_hash = null
  where id = p_share and tenant_id = p_tenant and revoked_at is null returning * into s;
  if not found then raise exception 'Link not found or already stopped'; end if;
  perform revenue.contract_event(s.contract_id, 'share_stopped', 'Stopped the link for ' || s.email);
end;
$$;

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
        'suggestion', x.suggestion, 'body', x.body, 'author_kind', x.author_kind, 'author_name', x.author_name,
        'resolved_at', x.resolved_at, 'created_at', x.created_at) order by x.created_at)
      from docs.contract_comments x where x.contract_id = p_contract and x.tenant_id = p_tenant), '[]'::jsonb));
end;
$$;

-- A reply from our side, shown to that one share
create or replace function docs.contract_comment_add(p_tenant uuid, p_share uuid, p_body text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare s docs.contract_shares; v_id uuid; v_name text;
begin
  perform accounting.require_member(p_tenant);
  select * into s from docs.contract_shares where id = p_share and tenant_id = p_tenant;
  if not found then raise exception 'Link not found'; end if;
  if length(btrim(coalesce(p_body, ''))) = 0 or length(p_body) > 4000 then raise exception 'Write a reply (up to 4,000 characters)'; end if;
  select coalesce(nullif(btrim(raw_user_meta_data->>'full_name'), ''), email) into v_name from auth.users where id = auth.uid();
  v_name := coalesce(v_name, 'Us') || ' (' || coalesce((select name from public.tenants where id = p_tenant), 'us') || ')';
  insert into docs.contract_comments (tenant_id, contract_id, share_id, kind, body, author_kind, author_name, author_user)
  values (p_tenant, s.contract_id, s.id, 'comment', btrim(p_body), 'internal', left(v_name, 200), auth.uid()) returning id into v_id;
  if s.revoked_at is null and s.expires_at > now() then
    perform docs.share_mail(p_tenant, s.email, 'New reply on ' || s.title,
      v_name || E' replied:\n\n' || left(btrim(p_body), 1500) || E'\n\nOpen the link you were sent to answer.');
  end if;
  return v_id;
end;
$$;

create or replace function docs.contract_comment_resolve(p_tenant uuid, p_comment uuid, p_resolved boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform accounting.require_member(p_tenant);
  update docs.contract_comments
  set resolved_at = case when coalesce(p_resolved, true) then now() end, resolved_by = case when coalesce(p_resolved, true) then auth.uid() end
  where id = p_comment and tenant_id = p_tenant;
  if not found then raise exception 'Comment not found'; end if;
end;
$$;

-- ---------- public side (no login; the token is the key) ----------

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
    'comments', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'kind', x.kind, 'anchor', x.anchor, 'suggestion', x.suggestion,
        'body', x.body, 'author_kind', x.author_kind, 'author_name', x.author_name, 'resolved', x.resolved_at is not null, 'created_at', x.created_at)
        order by x.created_at) from docs.contract_comments x where x.share_id = s.id), '[]'::jsonb));
end;
$$;

create or replace function public.contract_share_send_code(p_token text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s docs.contract_shares; v_code text; v_recent timestamptz[]; v_mailed boolean;
begin
  s := docs.share_by_token(p_token);
  if s.id is null then raise exception 'This link can''t be opened. It may have run out or been stopped.'; end if;
  v_recent := array(select t from unnest(s.codes_sent_at) t where t > now() - interval '1 hour');
  if coalesce(array_length(v_recent, 1), 0) >= 5 then raise exception 'We''ve sent 5 codes this hour. Use the latest one or try again later.'; end if;
  v_code := lpad(((('x' || encode(extensions.gen_random_bytes(4), 'hex'))::bit(32)::bigint) % 1000000)::text, 6, '0');
  update docs.contract_shares set code_hash = docs.share_hash(s.id::text || ':' || v_code), code_expires_at = now() + interval '10 minutes',
    code_tries = 0, codes_sent_at = v_recent || now() where id = s.id;
  v_mailed := docs.share_mail(s.tenant_id, s.email, v_code || ' is your code for ' || s.title,
    'Your code is ' || v_code || E'.\n\nType it on the contract page to comment or reply. It works for 10 minutes.'
    || E'\nIf you didn''t ask for it, ignore this email.');
  if not v_mailed then raise exception 'We couldn''t email a code right now. Ask the sender to check their email settings.'; end if;
  return jsonb_build_object('sent', true, 'email_hint', regexp_replace(s.email, '^(.)[^@]*', '\1•••'));
end;
$$;

create or replace function public.contract_share_verify(p_token text, p_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s docs.contract_shares; v_session text := translate(encode(extensions.gen_random_bytes(32), 'base64'), '+/=', '-_');
begin
  s := docs.share_by_token(p_token);
  if s.id is null then raise exception 'This link can''t be opened. It may have run out or been stopped.'; end if;
  if s.code_hash is null or s.code_expires_at < now() then raise exception 'That code has run out. Ask for a new one.'; end if;
  if s.code_tries >= 5 then raise exception 'Too many wrong tries. Ask for a new code.'; end if;
  if coalesce(btrim(p_code), '') !~ '^[0-9]{6}$' or docs.share_hash(s.id::text || ':' || btrim(p_code)) <> s.code_hash then
    update docs.contract_shares set code_tries = code_tries + 1 where id = s.id;
    return jsonb_build_object('ok', false, 'error', 'That code isn''t right.', 'tries_left', greatest(0, 4 - s.code_tries));
  end if;
  update docs.contract_shares set code_hash = null, code_expires_at = null, code_tries = 0,
    session_hash = docs.share_hash(v_session), session_expires_at = now() + interval '12 hours', verified_at = coalesce(verified_at, now())
  where id = s.id;
  perform docs.share_log(s, 'share_verified', docs.share_who(s) || ' confirmed their email');
  return jsonb_build_object('ok', true, 'session', v_session, 'expires_at', now() + interval '12 hours');
end;
$$;

-- Comment, or suggest new wording for a quoted passage (p_anchor = the exact text they selected)
create or replace function public.contract_share_comment(p_token text, p_session text, p_body text, p_anchor text, p_suggestion text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  s docs.contract_shares;
  v_kind text := case when nullif(btrim(coalesce(p_suggestion, '')), '') is not null then 'suggestion' else 'comment' end;
  v_anchor text := nullif(btrim(coalesce(p_anchor, '')), '');
  v_id uuid;
begin
  s := docs.share_by_token(p_token);
  if s.id is null then raise exception 'This link can''t be opened. It may have run out or been stopped.'; end if;
  if p_session is null or s.session_hash is distinct from docs.share_hash(p_session) or s.session_expires_at < now() then
    raise exception 'Confirm your email first';
  end if;
  if v_kind = 'comment' and not s.can_comment then raise exception 'This link is for reading only'; end if;
  if v_kind = 'suggestion' and not s.can_suggest then raise exception 'This link doesn''t allow suggested changes'; end if;
  if v_kind = 'suggestion' and v_anchor is null then raise exception 'Select the words you want to change'; end if;
  if v_anchor is not null and (length(v_anchor) > 1000 or position(v_anchor in s.body) = 0) then raise exception 'Select words from the contract'; end if;
  if v_kind = 'comment' and length(btrim(coalesce(p_body, ''))) = 0 then raise exception 'Write a comment'; end if;
  if length(coalesce(p_body, '')) > 4000 or length(coalesce(p_suggestion, '')) > 4000 then raise exception 'Keep it under 4,000 characters'; end if;
  if (select count(*) from docs.contract_comments where share_id = s.id and author_kind = 'external' and created_at > now() - interval '1 hour') >= 60 then
    raise exception 'That''s a lot of comments in an hour. Try again later.';
  end if;
  insert into docs.contract_comments (tenant_id, contract_id, share_id, kind, anchor, suggestion, body, author_kind, author_name)
  values (s.tenant_id, s.contract_id, s.id, v_kind, v_anchor, nullif(btrim(coalesce(p_suggestion, '')), ''), btrim(coalesce(p_body, '')),
    'external', left(docs.share_who(s), 200))
  returning id into v_id;
  perform docs.share_log(s, case v_kind when 'suggestion' then 'share_suggested' else 'share_commented' end,
    docs.share_who(s) || case v_kind when 'suggestion' then ' suggested a change' else ' commented' end);
  perform docs.share_alert(s, docs.share_who(s) || case v_kind when 'suggestion' then ' suggested a change' else ' commented' end,
    case when v_anchor is not null then 'On: "' || left(v_anchor, 200) || E'"\n' else '' end
    || case when v_kind = 'suggestion' then 'Change to: "' || left(btrim(p_suggestion), 500) || E'"\n' else '' end
    || left(btrim(coalesce(p_body, '')), 1000));
  return v_id;
end;
$$;

create or replace function public.contract_share_ready(p_token text, p_session text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s docs.contract_shares;
begin
  s := docs.share_by_token(p_token);
  if s.id is null then raise exception 'This link can''t be opened. It may have run out or been stopped.'; end if;
  if p_session is null or s.session_hash is distinct from docs.share_hash(p_session) or s.session_expires_at < now() then
    raise exception 'Confirm your email first';
  end if;
  if not s.can_sign then raise exception 'This link is for review only'; end if;
  if s.ready_at is not null then return jsonb_build_object('ready_at', s.ready_at); end if;
  update docs.contract_shares set ready_at = now() where id = s.id;
  perform docs.share_log(s, 'share_ready', docs.share_who(s) || ' is ready to sign');
  perform docs.share_alert(s, docs.share_who(s) || ' is ready to sign',
    docs.share_who(s) || ' read the contract and is ready to sign. Send it for e-signature from the contract page.');
  return jsonb_build_object('ready_at', now());
end;
$$;

-- ---------- grants ----------

revoke all on function docs.share_hash(text), docs.share_by_token(text), docs.share_mail(uuid, text, text, text),
  docs.share_alert(docs.contract_shares, text, text), docs.share_log(docs.contract_shares, text, text), docs.share_who(docs.contract_shares)
  from public, anon, authenticated;
revoke all on function docs.contract_share_create(uuid, uuid, text, text, int, boolean, boolean, boolean, text),
  docs.contract_share_revoke(uuid, uuid), docs.contract_share_list(uuid, uuid),
  docs.contract_comment_add(uuid, uuid, text), docs.contract_comment_resolve(uuid, uuid, boolean) from public, anon;
grant execute on function docs.contract_share_create(uuid, uuid, text, text, int, boolean, boolean, boolean, text),
  docs.contract_share_revoke(uuid, uuid), docs.contract_share_list(uuid, uuid),
  docs.contract_comment_add(uuid, uuid, text), docs.contract_comment_resolve(uuid, uuid, boolean) to authenticated;
revoke all on function public.contract_share_open(text, text), public.contract_share_send_code(text), public.contract_share_verify(text, text),
  public.contract_share_comment(text, text, text, text, text), public.contract_share_ready(text, text) from public;
grant execute on function public.contract_share_open(text, text), public.contract_share_send_code(text), public.contract_share_verify(text, text),
  public.contract_share_comment(text, text, text, text, text), public.contract_share_ready(text, text) to anon, authenticated;
