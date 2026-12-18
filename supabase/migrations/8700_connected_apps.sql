-- 8700: Connected apps check. One list of every outside app, key, webhook and connection a company has, with
-- who added it, when it was last used, what it can reach, where it sends data, and a plain-English risk flag.
-- Shown on Security > Connected apps (frontend/pages/dashboard/security/connected-apps.tsx).
--
-- Nothing new is stored about the connections themselves: every row is read live from the table that already
-- holds it. Covered (each only when its table exists in this database):
--   integrations.api_keys          API keys (Developer API / Access > Agents)
--   integrations.webhooks          outgoing webhooks (event bus subscriptions deliver through these, 8500-8504)
--   core.scim_tokens               user sync (SCIM) tokens
--   integrations.sso_configs       single sign-on
--   planning.connections           company app connections (Shopify, Stripe, Xero, ...)
--   planning.account_links         a person's own linked accounts (mailbox, calendar)
--   commerce.card_connectors       bring-your-own card payment gateway
--   accounting.bank_feeds          bank feeds
--   accounting.mobile_money_connections
--   marketing.wa_connections, marketing.sms_connections, marketing.ad_connections, social.connections
--   procure.carrier_connections, revenue.travel_connectors, spend.issuing_connectors
--   discovery.source_connectors, discovery.enrich_connectors
--
-- Risk rules (only for connections that are switched on):
--   unused          medium  not used for 90+ days (only where the table records use)
--   old_no_expiry   medium  older than a year and never expires (API keys, SCIM tokens)
--   broad_access    high    can write everything, or adds people as owners/admins, or full mailbox/admin scopes
--   maker_left      high    added by someone no longer in the company (medium for API keys: already blocked)
--   maker_not_admin medium  added by someone who is no longer an owner or admin
--   insecure_url    high    sends to http:// (no encryption)
--   ip_url          high    sends to a bare IP address or localhost
--   new_domain      medium  webhook added in the last 14 days to a domain no older webhook uses
--   plain_secret    high    a password/key/token sits as plain text in the settings JSON instead of the vault
--   failing         medium  deliveries or syncs are failing
--
-- Secrets never leave the database: no key hash, token, settings JSON or full URL is returned (a webhook URL can
-- carry a secret in its path), only the destination host and the NAME of a plain-text field.
--
-- Actions: switch off (reuses public.access_api_key_update, integrations.set_webhook_enabled,
-- core.scim_token_revoke, planning.disconnect) and mark as reviewed (security.connected_app_reviews; a review
-- holds while the same risks stay and for at most 180 days).
-- High-risk items that are not reviewed raise one security.threat_alerts row each (rule 'connected_app', 8600),
-- once per item and risk set. The security score's 'api_keys' check (8670) now counts risky connected apps.
--
-- Reuses: security.require_role (3100), security.threat_alerts (8600, optional), security.score_* (8670, optional).
-- NOT APPLIED. Additive, except the threat_alerts rule list gains 'connected_app' and the score check is
-- redefined. Undo: supabase/rollback/8700_connected_apps_down.sql

create schema if not exists security;

create table if not exists security.connected_app_reviews (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  kind text not null check (length(kind) between 2 and 40),
  ref text not null check (length(ref) between 1 and 200),
  risk_codes text not null default '',
  note text check (note is null or length(note) <= 500),
  reviewed_by uuid,
  reviewed_at timestamptz not null default now(),
  primary key (tenant_id, kind, ref)
);
alter table security.connected_app_reviews enable row level security;
revoke all on security.connected_app_reviews from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------- helpers

-- One raw connection. Internal; url and config are used by the rules and stripped before anything is returned.
create or replace function security.capps_row(p_kind text, p_ref text, p_name text, p_what text, p_added_by uuid,
  p_added_at timestamptz, p_last_used timestamptz, p_tracks_use boolean, p_expires timestamptz, p_can_expire boolean,
  p_active boolean, p_access text, p_broad text, p_url text, p_failing text, p_config jsonb, p_link text,
  p_can_switch_off boolean)
returns jsonb
language sql
immutable
set search_path to ''
as $$
  select jsonb_build_object('kind', p_kind, 'ref', p_ref, 'name', coalesce(nullif(btrim(p_name), ''), p_what),
    'what', p_what, 'added_by', p_added_by, 'added_at', p_added_at, 'last_used_at', p_last_used,
    'tracks_use', coalesce(p_tracks_use, false), 'expires_at', p_expires, 'can_expire', coalesce(p_can_expire, false),
    'active', coalesce(p_active, false), 'access', p_access, 'broad', p_broad, 'url', p_url, 'failing', p_failing,
    'config', p_config, 'link', p_link, 'can_switch_off', coalesce(p_can_switch_off, false));
$$;

-- The host a URL points at (no scheme, user, port or path), lower case. Null when there is no URL.
create or replace function security.capps_host(p_url text)
returns text
language sql
immutable
set search_path to ''
as $$
  select nullif(lower(substring(p_url from '^[a-zA-Z][a-zA-Z0-9+.-]*://(?:[^/@?#]*@)?(\[[^\]]*\]|[^/:?#]+)')), '');
$$;

-- Names of settings fields that hold a secret as plain text (top level and one level down). Values never returned.
create or replace function security.capps_plain_secret_keys(p_config jsonb)
returns text[]
language sql
immutable
set search_path to ''
as $$
  with f as (
    select e.key, e.value from jsonb_each(case when jsonb_typeof(p_config) = 'object' then p_config else '{}'::jsonb end) e
    union all
    select e.key || '.' || n.key, n.value
      from jsonb_each(case when jsonb_typeof(p_config) = 'object' then p_config else '{}'::jsonb end) e
      cross join lateral jsonb_each(case when jsonb_typeof(e.value) = 'object' then e.value else '{}'::jsonb end) n
  )
  select coalesce(array_agg(f.key order by f.key), '{}')
    from f
   where jsonb_typeof(f.value) = 'string'
     and length(f.value #>> '{}') >= 8
     and f.key ~* '(secret|password|passwd|token|api_?key|private_?key|access_?key|signing_?key)'
     and f.key !~* '(_hint|_id|_last4|_masked|_ref|publishable|public_?key|_url|_set|_at)$';
$$;

-- Every connection of one company as raw rows: { items: [...], not_checked: [kinds whose table could not be read] }.
-- Each source is read with guarded dynamic SQL, so a missing table or a column that differs is skipped, not fatal.
create or replace function security.capps_collect(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  s record;
  v jsonb;
  v_items jsonb := '[]'::jsonb;
  v_skipped jsonb := '[]'::jsonb;
begin
  for s in select * from (values
    ('api_key', 'integrations.api_keys', $q$security.capps_row('api_key', t.id::text, t.name, 'API key', t.created_by,
       t.created_at::timestamptz, t.last_used_at::timestamptz, true, t.expires_at, true,
       t.revoked_at is null and (t.expires_at is null or t.expires_at > now()),
       case when t.scope = 'write' then 'Read and add records: ' else 'Read only: ' end
         || coalesce(nullif(array_to_string(t.resources, ', '), ''), 'all data'),
       case when t.scope = 'write' and coalesce(cardinality(t.resources), 0) = 0
            then 'Can read all company data and add records, with no limit to some data' end,
       null, null, null, '/dashboard/access', true)$q$),
    ('webhook', 'integrations.webhooks', $q$security.capps_row('webhook', t.id::text, t.name, 'Webhook', t.created_by,
       t.created_at::timestamptz, greatest(t.last_success_at, t.last_failure_at)::timestamptz, true, null, false, t.enabled,
       'Sends: ' || coalesce(nullif(array_to_string(t.events, ', '), ''), 'no events'), null, t.url,
       case when coalesce(t.failures_in_row, 0) >= 3 then t.failures_in_row || ' deliveries in a row failed'
            when (select count(*) filter (where d.status = 'failed') from integrations.deliveries d
                   where d.webhook_id = t.id and d.created_at > now() - interval '7 days') >= 5
             and (select count(*) filter (where d.status = 'failed') * 2 > count(*) from integrations.deliveries d
                   where d.webhook_id = t.id and d.created_at > now() - interval '7 days')
            then 'Most deliveries in the last 7 days failed' end,
       null, '/dashboard/integrations', true)$q$),
    ('scim_token', 'core.scim_tokens', $q$security.capps_row('scim_token', t.id::text, t.name, 'User sync token (SCIM)', t.created_by,
       t.created_at, t.last_used_at, true, null, true, t.revoked_at is null,
       'Can add, change and remove people. New people get the role ' || coalesce(t.default_role, 'viewer'),
       case when t.default_role in ('owner', 'admin') then 'Everyone it adds becomes an ' || t.default_role end,
       null, null, null, '/dashboard/setup/provisioning', true)$q$),
    ('sso', 'integrations.sso_configs', $q$security.capps_row('sso', t.tenant_id::text, 'Single sign-on (' || upper(coalesce(t.protocol, '')) || ')',
       'Single sign-on', t.updated_by, t.created_at::timestamptz, null, false, null, false, true,
       'Signs in people from ' || coalesce(nullif(array_to_string(t.domains, ', '), ''), 'no domain yet')
         || '. New people get the role ' || coalesce(t.default_role, 'viewer'),
       case when t.default_role in ('owner', 'admin') then 'Everyone who signs in the first time becomes an ' || t.default_role end,
       coalesce(t.metadata_url, t.oidc_issuer),
       case when t.status <> 'registered' then 'Setup is not finished' when t.last_error is not null then 'The last check failed' end,
       null, '/dashboard/integrations/sso', false)$q$),
    ('app_connection', 'planning.connections', $q$security.capps_row('app_connection', t.id::text,
       initcap(t.provider) || coalesce(' - ' || nullif(t.account_name, ''), ''), 'Connected app', t.created_by,
       coalesce(t.connected_at, t.created_at), t.last_sync_at, true, null, false, t.status in ('connected', 'error'),
       'Syncs records with ' || initcap(t.provider), null, null,
       case when t.status = 'error' or t.last_error is not null then 'The last sync failed' end,
       null, '/dashboard/integrations/connectors', true)$q$),
    ('account_link', 'planning.account_links', $q$security.capps_row('account_link', t.id::text,
       initcap(t.provider) || coalesce(' - ' || nullif(t.account_email, ''), ''), 'Personal linked account', t.user_id,
       t.connected_at, t.last_used_at, true, null, false, t.status in ('connected', 'error'),
       'Allowed: ' || left(coalesce(nullif(t.scopes::text, ''), 'not recorded'), 300),
       case when t.scopes::text ~* '(mail\.google\.com/|full_access|readwrite\.all|directory|\madmin\M)'
            then 'Has full access to the mailbox or account' end,
       null, case when t.status = 'error' or t.last_error is not null then 'The last use failed' end,
       null, '/dashboard/integrations/connectors', false)$q$),
    ('card_gateway', 'commerce.card_connectors', $q$security.capps_row('card_gateway', t.provider, 'Card payments: ' || initcap(t.provider),
       'Payment gateway', t.updated_by, t.updated_at, null, false, null, false, t.is_active,
       'Takes card payments (' || coalesce(t.mode, 'unknown') || ' mode)', null, null, null, t.config,
       '/dashboard/shop/register', false)$q$),
    ('bank_feed', 'accounting.bank_feeds', $q$security.capps_row('bank_feed', t.id::text,
       coalesce(t.bank_name, initcap(t.provider)) || coalesce(' ' || t.account_hint, ''), 'Bank feed', t.created_by,
       t.created_at, t.last_sync_at, true, null, false, t.status not in ('removed', 'disconnected'),
       'Reads the transactions of ' || coalesce(t.account_name, 'one bank account'), null, null,
       case when t.status = 'reconnect' then 'Needs to be connected again' when t.last_error is not null then 'The last sync failed' end,
       null, '/dashboard/accounting/bank-feeds', false)$q$),
    ('mobile_money', 'accounting.mobile_money_connections', $q$security.capps_row('mobile_money', t.id::text,
       initcap(t.provider) || coalesce(' - ' || nullif(t.label, ''), ''), 'Mobile money', t.created_by, t.created_at,
       t.last_payment_at, false, null, false, true, 'Receives payments into your books', null, null,
       case when t.last_error is not null then 'The last payment check failed' end, t.config,
       '/dashboard/accounting/bank-feeds', false)$q$),
    ('whatsapp', 'marketing.wa_connections', $q$security.capps_row('whatsapp', 'whatsapp', 'WhatsApp (' || initcap(coalesce(t.provider, 'meta')) || ')',
       'Messaging', t.updated_by, t.updated_at, null, false, null, false, true,
       'Sends and receives WhatsApp messages as ' || coalesce(t.display_phone, 'your number'), null, null, null, null,
       '/dashboard/marketing/whatsapp', false)$q$),
    ('sms', 'marketing.sms_connections', $q$security.capps_row('sms', 'sms', 'Text messages', 'Messaging', t.updated_by, t.updated_at,
       null, false, null, false, true, 'Sends text messages from ' || coalesce(t.from_number, 'your number'), null, null, null,
       null, '/dashboard/marketing/sms', false)$q$),
    ('ad_account', 'marketing.ad_connections', $q$security.capps_row('ad_account', t.platform, initcap(t.platform) || coalesce(' - ' || nullif(t.account_name, ''), ''),
       'Ad account', t.updated_by, t.updated_at, t.checked_at, false, null, false, true,
       'Reads and sends audiences and results', null, null,
       case when t.status = 'error' then 'The last check failed' end, t.config, '/dashboard/marketing/personalize', false)$q$),
    ('social', 'social.connections', $q$security.capps_row('social', t.account_id::text, initcap(coalesce(t.network, t.platform, 'social')),
       'Social account', t.connected_by, t.connected_at, t.last_sync_ok_at, true, null, false, t.status <> 'disconnected',
       'Posts and reads messages on ' || initcap(coalesce(t.network, t.platform, 'the account')), null, null,
       case when t.status = 'reconnect' then 'Needs to be connected again' when t.last_error is not null then 'The last sync failed' end,
       null, '/dashboard/social/accounts', false)$q$),
    ('carrier', 'procure.carrier_connections', $q$security.capps_row('carrier', t.provider, 'Courier: ' || initcap(t.provider), 'Courier',
       t.updated_by, t.updated_at, null, false, null, false, t.is_active, 'Books shipments with your addresses', null, null,
       null, null, '/dashboard/inventory/shipping', false)$q$),
    ('travel', 'revenue.travel_connectors', $q$security.capps_row('travel', t.provider, 'Travel: ' || initcap(t.provider), 'Travel booking',
       t.updated_by, t.updated_at, null, false, null, false, t.is_active, 'Books travel for staff', null, null, null, null,
       '/dashboard/travel/booking', false)$q$),
    ('card_issuing', 'spend.issuing_connectors', $q$security.capps_row('card_issuing', t.provider, 'Company cards: ' || initcap(t.provider),
       'Card issuing', t.updated_by, t.updated_at, null, false, null, false, t.is_active,
       'Issues company cards and reads card spending', null, null, null, null, '/dashboard/spend/issuing', false)$q$),
    ('lead_source', 'discovery.source_connectors', $q$security.capps_row('lead_source', t.id::text, 'Lead source: ' || t.code, 'Lead source',
       t.updated_by, t.updated_at, t.last_run_at, false, null, false, t.is_active, 'Finds new leads', null, null,
       case when t.last_error is not null then 'The last run failed' end, t.config, '/dashboard/discovery/sources', false)$q$),
    ('enrichment', 'discovery.enrich_connectors', $q$security.capps_row('enrichment', t.provider, 'Contact data: ' || initcap(t.provider),
       'Contact enrichment', t.updated_by, t.updated_at, t.last_used_at, false, null, false, t.is_active,
       'Receives contact names and emails to look them up', null, null,
       case when t.last_error is not null then 'The last lookup failed' end, null, '/dashboard/discovery/contacts', false)$q$)
  ) v(kind, tbl, expr) loop
    if to_regclass(s.tbl) is null then continue; end if;
    begin
      execute format('select coalesce(jsonb_agg(%s), ''[]''::jsonb) from %s t where t.tenant_id = $1', s.expr, s.tbl)
        into v using p_tenant;
      v_items := v_items || v;
    exception when undefined_column or undefined_table or undefined_function or datatype_mismatch
                   or invalid_text_representation then
      v_skipped := v_skipped || to_jsonb(s.kind);
    end;
  end loop;
  return jsonb_build_object('items', v_items, 'not_checked', v_skipped);
end;
$function$;

-- One risk line.
create or replace function security.capps_risk(p_code text, p_level text, p_reason text)
returns jsonb
language sql
immutable
set search_path to ''
as $$ select jsonb_build_object('code', p_code, 'level', p_level, 'reason', p_reason); $$;

-- Every switched-on connection with its risks, safe to show: { items: [...], not_checked: [...] }.
create or replace function security.capps_assess(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  c_unused constant interval := interval '90 days';
  c_old constant interval := interval '365 days';
  c_new constant interval := interval '14 days';
  c_review_life constant interval := interval '180 days';
  v_raw jsonb := security.capps_collect(p_tenant);
  v_old_hosts text[];
  it jsonb;
  v_out jsonb := '[]'::jsonb;
  v_risks jsonb;
  v_host text; v_by uuid; v_role text; v_member boolean; v_email text;
  v_added timestamptz; v_used timestamptz; v_secret_keys text[];
  v_codes text; v_level text; v_review record; v_reviewed boolean;
begin
  select coalesce(array_agg(distinct security.capps_host(e ->> 'url')), '{}') into v_old_hosts
    from jsonb_array_elements(v_raw -> 'items') e
   where e ->> 'kind' = 'webhook' and (e ->> 'added_at')::timestamptz <= now() - c_new and e ->> 'url' is not null;

  for it in select e from jsonb_array_elements(v_raw -> 'items') e where (e ->> 'active')::boolean loop
    v_risks := '[]'::jsonb;
    v_host := security.capps_host(it ->> 'url');
    v_by := nullif(it ->> 'added_by', '')::uuid;
    v_added := (it ->> 'added_at')::timestamptz;
    v_used := (it ->> 'last_used_at')::timestamptz;
    v_email := null; v_role := null; v_member := false;
    if v_by is not null then
      select u.email into v_email from auth.users u where u.id = v_by;
      select tm.role, true into v_role, v_member from public.tenant_members tm where tm.tenant_id = p_tenant and tm.user_id = v_by;
    end if;

    if (it ->> 'tracks_use')::boolean and coalesce(v_used, v_added) < now() - c_unused then
      v_risks := v_risks || security.capps_risk('unused', 'medium', case when v_used is null
        then 'Never used since it was added on ' || to_char(v_added, 'DD Mon YYYY') || '.'
        else 'Not used for ' || extract(day from now() - v_used)::int || ' days.' end);
    end if;
    if (it ->> 'can_expire')::boolean and it ->> 'expires_at' is null and v_added < now() - c_old then
      v_risks := v_risks || security.capps_risk('old_no_expiry', 'medium', 'Over a year old and never expires.');
    end if;
    if it ->> 'broad' is not null then
      v_risks := v_risks || security.capps_risk('broad_access', 'high', (it ->> 'broad') || '.');
    end if;
    if v_by is not null and not coalesce(v_member, false) then
      v_risks := v_risks || security.capps_risk('maker_left',
        case when it ->> 'kind' = 'api_key' then 'medium' else 'high' end,
        'Added by ' || coalesce(v_email, 'someone') || ', who is no longer in the company'
        || case when it ->> 'kind' = 'api_key' then '. The key is already blocked; switch it off to tidy up.' else '.' end);
    elsif v_member and v_role not in ('owner', 'admin')
          and it ->> 'kind' in ('api_key', 'webhook', 'scim_token', 'sso', 'app_connection') then
      v_risks := v_risks || security.capps_risk('maker_not_admin', 'medium',
        'Added by ' || coalesce(v_email, 'someone') || ', who is no longer an owner or admin.');
    end if;
    if it ->> 'url' is not null then
      if (it ->> 'url') !~* '^https://' then
        v_risks := v_risks || security.capps_risk('insecure_url', 'high', 'Sends data without encryption (the address does not start with https).');
      end if;
      if v_host ~ '^[0-9.]+$' or v_host like '[%' or v_host = 'localhost' or v_host like '%.localhost'
         or v_host like '%.internal' or v_host like '%.local' then
        v_risks := v_risks || security.capps_risk('ip_url', 'high', 'Sends data to ' || v_host || ', a bare IP address or private name instead of a named website.');
      elsif it ->> 'kind' = 'webhook' and v_added > now() - c_new and v_host is not null and not (v_host = any (v_old_hosts)) then
        v_risks := v_risks || security.capps_risk('new_domain', 'medium', 'Sends to ' || v_host || ', a new destination added in the last 14 days. Check you know it.');
      end if;
    end if;
    v_secret_keys := security.capps_plain_secret_keys(it -> 'config');
    if cardinality(v_secret_keys) > 0 then
      v_risks := v_risks || security.capps_risk('plain_secret', 'high',
        'A password or key is saved as plain text (' || array_to_string(v_secret_keys, ', ') || '). Save the settings again so it goes into the locked vault.');
    end if;
    if it ->> 'failing' is not null then
      v_risks := v_risks || security.capps_risk('failing', 'medium', (it ->> 'failing') || '.');
    end if;

    select coalesce(string_agg(r ->> 'code', ',' order by r ->> 'code'), '') into v_codes from jsonb_array_elements(v_risks) r;
    v_level := case when v_risks @> '[{"level":"high"}]' then 'high' when jsonb_array_length(v_risks) > 0 then 'medium' else 'ok' end;
    select r.reviewed_at, r.note, r.risk_codes into v_review from security.connected_app_reviews r
     where r.tenant_id = p_tenant and r.kind = it ->> 'kind' and r.ref = it ->> 'ref';
    v_reviewed := found and v_review.risk_codes = v_codes and v_review.reviewed_at > now() - c_review_life;

    v_out := v_out || jsonb_build_object(
      'kind', it ->> 'kind', 'ref', it ->> 'ref', 'name', it ->> 'name', 'what', it ->> 'what',
      'access', it ->> 'access', 'sends_to', v_host, 'added_by', v_email, 'added_at', v_added,
      'last_used_at', v_used, 'tracks_use', (it ->> 'tracks_use')::boolean, 'expires_at', it -> 'expires_at',
      'link', it ->> 'link', 'can_switch_off', (it ->> 'can_switch_off')::boolean,
      'risks', v_risks, 'risk', v_level, 'risk_codes', v_codes,
      'reviewed', v_reviewed, 'reviewed_at', case when found then v_review.reviewed_at end,
      'open', v_level <> 'ok' and not v_reviewed);
  end loop;
  return jsonb_build_object('items', v_out, 'not_checked', v_raw -> 'not_checked');
end;
$function$;

-- Number of risky connections nobody has reviewed. Used by the security score (8670).
create or replace function security.capps_open_count(p_tenant uuid)
returns int
language sql
stable
security definer
set search_path to ''
as $$
  select count(*)::int from jsonb_array_elements(security.capps_assess(p_tenant) -> 'items') e where (e ->> 'open')::boolean;
$$;

-- Threat watch: one alert per unreviewed high-risk connection and risk set. Skipped when 8600 is not installed.
create or replace function security.capps_raise_alerts(p_tenant uuid, p_items jsonb)
returns int
language plpgsql
security definer
set search_path to ''
as $function$
declare
  it jsonb;
  v_n int := 0; v_rows int;
begin
  if to_regclass('security.threat_alerts') is null then return 0; end if;
  for it in select e from jsonb_array_elements(p_items) e where e ->> 'risk' = 'high' and (e ->> 'open')::boolean loop
    begin
      execute $q$insert into security.threat_alerts (tenant_id, rule, severity, email, title, what, why, evidence, fingerprint, happened_at)
        values ($1, 'connected_app', 'high', $2, $3, $4, $5, $6, $7, now())
        on conflict (tenant_id, fingerprint) do nothing$q$
      using p_tenant, it ->> 'added_by', 'Risky connected app: ' || left(it ->> 'name', 150),
        left((it ->> 'what') || ' "' || (it ->> 'name') || '": ' || (select string_agg(r ->> 'reason', ' ')
          from jsonb_array_elements(it -> 'risks') r where r ->> 'level' = 'high'), 1000),
        'An outside app with this much reach is a way into your data if its key leaks or nobody is looking after it.',
        jsonb_build_array(jsonb_build_object('kind', it ->> 'kind', 'ref', it ->> 'ref', 'risks', it ->> 'risk_codes')),
        left('connected_app:' || (it ->> 'kind') || ':' || left(it ->> 'ref', 100) || ':' || (it ->> 'risk_codes'), 300);
      get diagnostics v_rows = row_count;
      v_n := v_n + v_rows;
    exception when check_violation then
      return v_n;  -- the rule list does not allow 'connected_app' (this file's constraint change was undone)
    end;
  end loop;
  return v_n;
end;
$function$;

-- ---------------------------------------------------------------------------------------------------- page

-- The page. Owners, admins and compliance officers see it; only owners and admins may act.
create or replace function public.connected_apps(p_tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_role text := security.require_role(p_tenant, array['owner', 'admin', 'compliance_officer']);
  v jsonb := security.capps_assess(p_tenant);
  v_items jsonb := v -> 'items';
begin
  perform security.capps_raise_alerts(p_tenant, v_items);
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(e order by case e ->> 'risk' when 'high' then 0 when 'medium' then 1 else 2 end,
                                                 (e ->> 'open')::boolean desc, e ->> 'what', e ->> 'name')
                         from jsonb_array_elements(v_items) e), '[]'::jsonb),
    'summary', jsonb_build_object(
      'total', jsonb_array_length(v_items),
      'high', (select count(*) from jsonb_array_elements(v_items) e where e ->> 'risk' = 'high' and (e ->> 'open')::boolean),
      'medium', (select count(*) from jsonb_array_elements(v_items) e where e ->> 'risk' = 'medium' and (e ->> 'open')::boolean),
      'reviewed', (select count(*) from jsonb_array_elements(v_items) e where (e ->> 'reviewed')::boolean)),
    'not_checked', v -> 'not_checked',
    'can_manage', v_role in ('owner', 'admin'),
    'checked_at', now());
end;
$function$;

-- Switch one connection off, through the function that already does it for that kind of connection.
create or replace function public.connected_app_switch_off(p_tenant uuid, p_kind text, p_ref text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_id uuid;
  v_provider text;
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  if p_ref is null or p_ref !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'Switch this off on its own settings page' using errcode = '22023';
  end if;
  v_id := p_ref::uuid;
  if p_kind = 'api_key' and to_regprocedure('public.access_api_key_update(uuid,uuid,text[],timestamp with time zone,boolean)') is not null then
    execute 'select public.access_api_key_update($1, $2, null, null, true)' using p_tenant, v_id;
  elsif p_kind = 'webhook' and to_regprocedure('integrations.set_webhook_enabled(uuid,uuid,boolean)') is not null then
    execute 'select integrations.set_webhook_enabled($1, $2, false)' using p_tenant, v_id;
  elsif p_kind = 'scim_token' and to_regprocedure('core.scim_token_revoke(uuid,uuid)') is not null then
    execute 'select core.scim_token_revoke($1, $2)' using p_tenant, v_id;
  elsif p_kind = 'app_connection' and to_regprocedure('planning.disconnect(uuid,text)') is not null then
    execute 'select c.provider from planning.connections c where c.id = $1 and c.tenant_id = $2' into v_provider using v_id, p_tenant;
    if v_provider is null then raise exception 'Connection not found' using errcode = 'P0002'; end if;
    execute 'select planning.disconnect($1, $2)' using p_tenant, v_provider;
  else
    raise exception 'Switch this off on its own settings page' using errcode = '22023';
  end if;
  delete from security.connected_app_reviews r where r.tenant_id = p_tenant and r.kind = p_kind and r.ref = p_ref;
  return jsonb_build_object('kind', p_kind, 'ref', p_ref, 'switched_off', true);
end;
$function$;

-- Mark one connection as reviewed: its current risks stop counting until they change or 180 days pass.
create or replace function public.connected_app_mark_reviewed(p_tenant uuid, p_kind text, p_ref text, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_item jsonb;
begin
  perform security.require_role(p_tenant, array['owner', 'admin']);
  if p_note is not null and length(p_note) > 500 then raise exception 'Keep the note under 500 characters' using errcode = '22023'; end if;
  select e into v_item from jsonb_array_elements(security.capps_assess(p_tenant) -> 'items') e
   where e ->> 'kind' = p_kind and e ->> 'ref' = p_ref;
  if v_item is null then raise exception 'Connection not found' using errcode = 'P0002'; end if;
  insert into security.connected_app_reviews (tenant_id, kind, ref, risk_codes, note, reviewed_by, reviewed_at)
  values (p_tenant, p_kind, p_ref, v_item ->> 'risk_codes', nullif(btrim(p_note), ''), auth.uid(), now())
  on conflict (tenant_id, kind, ref) do update
    set risk_codes = excluded.risk_codes, note = excluded.note, reviewed_by = excluded.reviewed_by, reviewed_at = now();
  if to_regclass('security.threat_alerts') is not null then
    execute $q$update security.threat_alerts set status = 'acknowledged', status_by = auth.uid(), status_at = now(),
                 status_note = 'Reviewed on the Connected apps page'
               where tenant_id = $1 and rule = 'connected_app' and status = 'open' and fingerprint = $2$q$
      using p_tenant, left('connected_app:' || p_kind || ':' || left(p_ref, 100) || ':' || (v_item ->> 'risk_codes'), 300);
  end if;
  return jsonb_build_object('kind', p_kind, 'ref', p_ref, 'reviewed', true);
end;
$function$;

revoke all on function security.capps_row(text, text, text, text, uuid, timestamptz, timestamptz, boolean, timestamptz,
    boolean, boolean, text, text, text, text, jsonb, text, boolean),
  security.capps_host(text), security.capps_plain_secret_keys(jsonb), security.capps_collect(uuid),
  security.capps_risk(text, text, text), security.capps_assess(uuid), security.capps_open_count(uuid),
  security.capps_raise_alerts(uuid, jsonb),
  public.connected_apps(uuid), public.connected_app_switch_off(uuid, text, text),
  public.connected_app_mark_reviewed(uuid, text, text, text)
  from public, anon, authenticated;
grant execute on function public.connected_apps(uuid), public.connected_app_switch_off(uuid, text, text),
  public.connected_app_mark_reviewed(uuid, text, text, text) to authenticated;

-- ---------------------------------------------------------------------------------------------------- threat watch

-- Threat watch alerts gain 'connected_app' (keeps 8650's 'login_rule'). Only when 8600 is installed.
do $$
begin
  if to_regclass('security.threat_alerts') is not null then
    alter table security.threat_alerts drop constraint if exists threat_alerts_rule_check;
    alter table security.threat_alerts add constraint threat_alerts_rule_check
      check (rule in ('new_country', 'odd_hours', 'impossible_travel', 'failed_logins',
                      'bulk_export', 'mass_delete', 'role_grant', 'login_rule', 'connected_app',
                      'file_quarantined', 'file_scan_failed'));
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------------- security score

-- The score's 'api_keys' check (8670) now counts every risky connected app nobody has reviewed, not only old API
-- keys. Same weight and key; the rest of the function is unchanged from 8670. Only when 8670 is installed.
do $do$
begin
  if to_regprocedure('security.score_activity_checks(uuid)') is not null then
    execute $ddl$
create or replace function security.score_activity_checks(p_tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $score$
declare
  v_items jsonb := '[]'::jsonb;
  v_n int; v_big int; v_busy int; v_on boolean; v_block boolean;
  c_export_rows constant int := 5000;
  c_exports_per_person constant int := 5;
begin
  if to_regclass('security.threat_alerts') is null then
    v_items := v_items || security.score_item('open_threats', 15, 'skip', 'No open serious threat alerts',
      'Threat watch is not installed yet.', 'Threat watch flags risky sign-ins, big exports and mass deletes.', 'Open threat watch', '/dashboard/security/anomalies');
  else
    execute 'select count(*) from security.threat_alerts where tenant_id = $1 and status = ''open'' and severity = ''high'''
      into v_n using p_tenant;
    v_items := v_items || security.score_item('open_threats', 15, case when v_n = 0 then 'pass' else 'fail' end,
      'No open serious threat alerts',
      case when v_n = 0 then 'No serious alert is waiting.' else v_n || ' serious alert(s) have not been looked at.' end,
      'A serious alert can mean someone is inside an account who should not be. Each one needs a look.',
      'Review alerts', '/dashboard/security/anomalies');
  end if;

  if to_regclass('security.ai_guard_settings') is null then
    v_items := v_items || security.score_item('ai_guard', 10, 'skip', 'AI guard stops unsafe requests',
      'AI guard is not installed yet.', 'AI guard checks what is sent to the AI.', 'Open AI guard', '/dashboard/security/ai-guard');
  else
    execute 'select enabled, block_injection from security.ai_guard_settings where tenant_id = $1' into v_on, v_block using p_tenant;
    v_on := coalesce(v_on, true); v_block := coalesce(v_block, true);
    v_items := v_items || security.score_item('ai_guard', 10, case when v_on and v_block then 'pass' else 'fail' end,
      'AI guard stops unsafe requests',
      case when not v_on then 'AI guard is off.' when not v_block then 'AI guard only flags unsafe requests; it lets them through.'
           else 'AI guard is on and stops unsafe requests.' end,
      'Text in an email or document can try to trick the AI into leaking data. Stopping it is safer than flagging it.',
      'Change AI guard', '/dashboard/security/ai-guard');
  end if;

  if to_regprocedure('security.capps_open_count(uuid)') is not null then
    v_n := security.capps_open_count(p_tenant);
    v_items := v_items || security.score_item('api_keys', 10, case when v_n = 0 then 'pass' else 'fail' end,
      'No risky connected apps or keys',
      case when v_n = 0 then 'Every connected app, key and webhook is in use, limited and looked after, or has been reviewed.'
           else v_n || ' connected app(s), key(s) or webhook(s) are risky and not reviewed.' end,
      'A key nobody uses, a webhook to an unknown address or an app added by someone who left still opens your data.',
      'Check connected apps', '/dashboard/security/connected-apps');
  else
    select count(*) into v_n from integrations.api_keys k
     where k.tenant_id = p_tenant and k.revoked_at is null and (k.expires_at is null or k.expires_at > now())
       and (coalesce(k.last_used_at, k.created_at::timestamptz) < now() - interval '90 days'
            or k.created_at::timestamptz < now() - interval '365 days');
    v_items := v_items || security.score_item('api_keys', 10, case when v_n = 0 then 'pass' else 'fail' end,
      'No forgotten API keys',
      case when v_n = 0 then 'Every active API key is in use and less than a year old.'
           else v_n || ' active key(s) are unused for 90 days or older than a year.' end,
      'A key that nobody uses still opens your data. Old keys are more likely to have been copied somewhere.',
      'Switch off old keys', '/dashboard/access');
  end if;

  select count(*) filter (where e.row_count >= c_export_rows) into v_big
    from accounting.data_exports e where e.tenant_id = p_tenant and e.created_at > now() - interval '7 days';
  select count(*) into v_busy from (
    select 1 from accounting.data_exports e where e.tenant_id = p_tenant and e.created_at > now() - interval '7 days'
     group by coalesce(e.user_id::text, e.user_email, '') having count(*) >= c_exports_per_person) s;
  v_items := v_items || security.score_item('mass_exports', 10, case when v_big = 0 and v_busy = 0 then 'pass' else 'fail' end,
    'No big data downloads this week',
    case when v_big = 0 and v_busy = 0 then 'No large or repeated exports in the last 7 days.'
         else v_big || ' export(s) of ' || c_export_rows || '+ rows and ' || v_busy || ' person(s) with '
              || c_exports_per_person || '+ exports in the last 7 days.' end,
    'Taking a full copy of company data is the most common way data leaves with someone who is about to quit.',
    'See who exported', '/dashboard/security/anomalies');
  return v_items;
end;
$score$;
    $ddl$;
  end if;
end $do$;

notify pgrst, 'reload schema';
