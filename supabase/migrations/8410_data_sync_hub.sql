-- 8410 Data sync hub: connector catalogue, sync jobs, field mapping, schedules, conflict rules, run log, retry queue.
--
-- A company sets up a "sync job": which outside system (from the catalogue), which kind of record (customers, items,
-- invoices...), which direction, how often, and what to do when both sides changed the same field. Each job has a
-- field map (our field -> their field, with a simple transform). Runs are logged; failed records go to a retry queue
-- with back-off (5, 15, 60, 240 minutes, then give up); clashes go to a conflict list where the rule picks a winner
-- and says why, or the owner picks when the rule is "ask me".
--
-- The connector workers that talk to outside systems record into these tables through planning.sync_record_result
-- (service role only). Screens: /dashboard/integrations/sync and /dashboard/integrations/sync-log.
-- Rules only, no AI. Owner and admin only.

-- Catalogue: shared reference list, read by everyone signed in.
create table if not exists planning.sync_catalogue (
  key         text primary key,
  name        text not null,
  category    text not null,
  entities    text[] not null,
  directions  text[] not null default array['pull','push','both'],
  how         text not null
);
alter table planning.sync_catalogue enable row level security;
revoke all on planning.sync_catalogue from public, anon, authenticated;
grant select on planning.sync_catalogue to authenticated;
drop policy if exists sync_catalogue_read on planning.sync_catalogue;
create policy sync_catalogue_read on planning.sync_catalogue for select to authenticated using (true);

insert into planning.sync_catalogue (key, name, category, entities, directions, how) values
  ('quickbooks', 'QuickBooks Online', 'Accounting', array['customers','suppliers','items','invoices','bills','payments'], array['pull','push','both'], 'Your own QuickBooks app keys'),
  ('xero', 'Xero', 'Accounting', array['customers','suppliers','items','invoices','bills','payments'], array['pull','push','both'], 'Your own Xero app keys'),
  ('sage', 'Sage Business Cloud', 'Accounting', array['customers','suppliers','invoices','bills'], array['pull','push','both'], 'API key'),
  ('zoho_books', 'Zoho Books', 'Accounting', array['customers','suppliers','items','invoices'], array['pull','push','both'], 'Your own Zoho app keys'),
  ('freshbooks', 'FreshBooks', 'Accounting', array['customers','invoices','payments'], array['pull'], 'Your own app keys'),
  ('shopify', 'Shopify', 'Shop', array['customers','items','orders','stock'], array['pull','push','both'], 'Your own Shopify app'),
  ('woocommerce', 'WooCommerce', 'Shop', array['customers','items','orders','stock'], array['pull','push','both'], 'Store key and secret'),
  ('magento', 'Adobe Commerce (Magento)', 'Shop', array['customers','items','orders','stock'], array['pull','push','both'], 'Integration token'),
  ('bigcommerce', 'BigCommerce', 'Shop', array['customers','items','orders','stock'], array['pull','push','both'], 'API account'),
  ('amazon', 'Amazon Seller Central', 'Marketplace', array['items','orders','stock'], array['pull','push'], 'Seller app authorisation'),
  ('noon', 'noon', 'Marketplace', array['items','orders','stock'], array['pull','push'], 'Partner keys'),
  ('ebay', 'eBay', 'Marketplace', array['items','orders','stock'], array['pull','push'], 'Developer keys'),
  ('stripe', 'Stripe', 'Payments', array['customers','payments'], array['pull'], 'Read-only restricted key'),
  ('paypal', 'PayPal', 'Payments', array['payments'], array['pull'], 'REST app keys'),
  ('hubspot', 'HubSpot', 'CRM', array['customers','contacts','deals'], array['pull','push','both'], 'Private app token'),
  ('salesforce', 'Salesforce', 'CRM', array['customers','contacts','deals'], array['pull','push','both'], 'Connected app'),
  ('pipedrive', 'Pipedrive', 'CRM', array['contacts','deals'], array['pull','push','both'], 'API token'),
  ('zoho_crm', 'Zoho CRM', 'CRM', array['customers','contacts','deals'], array['pull','push','both'], 'Your own Zoho app keys'),
  ('mailchimp', 'Mailchimp', 'Marketing', array['contacts'], array['push','both'], 'API key'),
  ('google_sheets', 'Google Sheets', 'Files', array['customers','suppliers','items','contacts','stock'], array['pull','push','both'], 'Google sign-in'),
  ('excel_online', 'Excel Online', 'Files', array['customers','suppliers','items','contacts','stock'], array['pull','push','both'], 'Microsoft sign-in'),
  ('sftp_csv', 'CSV files over SFTP', 'Files', array['customers','suppliers','items','orders','stock','invoices'], array['pull','push'], 'SFTP host and login'),
  ('bamboohr', 'BambooHR', 'People', array['employees'], array['pull'], 'API key'),
  ('gusto', 'Gusto', 'People', array['employees'], array['pull'], 'Partner app'),
  ('shipstation', 'ShipStation', 'Shipping', array['orders','shipments'], array['pull','push','both'], 'API key and secret'),
  ('aramex', 'Aramex', 'Shipping', array['shipments'], array['push'], 'Account credentials'),
  ('custom_rest', 'Any REST API', 'Custom', array['customers','suppliers','items','orders','stock','invoices','contacts','employees'], array['pull','push','both'], 'URL and key you supply'),
  ('webhook_in', 'Incoming webhook', 'Custom', array['customers','items','orders','contacts'], array['pull'], 'A link we give you')
on conflict (key) do update set name = excluded.name, category = excluded.category, entities = excluded.entities,
  directions = excluded.directions, how = excluded.how;

create table if not exists planning.sync_jobs (
  id             uuid primary key default gen_random_uuid(),
  tenant_id      uuid not null references public.tenants(id) on delete cascade,
  name           text not null check (length(btrim(name)) between 1 and 120),
  connector      text not null references planning.sync_catalogue(key),
  entity         text not null check (length(entity) between 1 and 40),
  direction      text not null check (direction in ('pull','push','both')),
  schedule       text not null default 'daily' check (schedule in ('manual','every_15_min','hourly','daily','weekly')),
  run_at_hour    int not null default 2 check (run_at_hour between 0 and 23),
  conflict_rule  text not null default 'newest_wins' check (conflict_rule in ('newest_wins','ours_wins','theirs_wins','ask_me')),
  active         boolean not null default true,
  next_run_at    timestamptz,
  created_by     uuid,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index if not exists sync_jobs_tenant on planning.sync_jobs (tenant_id);
create index if not exists sync_jobs_due on planning.sync_jobs (next_run_at) where active;

create table if not exists planning.sync_field_maps (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references public.tenants(id) on delete cascade,
  job_id      uuid not null references planning.sync_jobs(id) on delete cascade,
  our_field   text not null check (length(btrim(our_field)) between 1 and 80),
  their_field text not null check (length(btrim(their_field)) between 1 and 120),
  transform   text not null default 'none' check (transform in ('none','trim','upper','lower','number','date','yes_no')),
  is_key      boolean not null default false,
  position    int not null default 0
);
create index if not exists sync_field_maps_job on planning.sync_field_maps (job_id);

create table if not exists planning.sync_runs (
  id          uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references public.tenants(id) on delete cascade,
  job_id      uuid not null references planning.sync_jobs(id) on delete cascade,
  trigger     text not null check (trigger in ('schedule','manual','retry')),
  status      text not null default 'queued' check (status in ('queued','running','done','partial','failed')),
  read_count  int not null default 0,
  written     int not null default 0,
  skipped     int not null default 0,
  failed      int not null default 0,
  conflicts   int not null default 0,
  message     text,
  queued_at   timestamptz not null default now(),
  started_at  timestamptz,
  finished_at timestamptz,
  requested_by uuid
);
create index if not exists sync_runs_tenant on planning.sync_runs (tenant_id, queued_at desc);
create index if not exists sync_runs_job on planning.sync_runs (job_id, queued_at desc);

create table if not exists planning.sync_conflicts (
  id               uuid primary key default gen_random_uuid(),
  tenant_id        uuid not null references public.tenants(id) on delete cascade,
  job_id           uuid not null references planning.sync_jobs(id) on delete cascade,
  run_id           uuid references planning.sync_runs(id) on delete set null,
  record_ref       text not null,
  field            text not null,
  our_value        text,
  their_value      text,
  our_changed_at   timestamptz,
  their_changed_at timestamptz,
  status           text not null default 'open' check (status in ('open','resolved')),
  winner           text check (winner in ('ours','theirs')),
  resolved_how     text,
  resolved_by      uuid,
  resolved_at      timestamptz,
  created_at       timestamptz not null default now()
);
create index if not exists sync_conflicts_open on planning.sync_conflicts (tenant_id, status);

create table if not exists planning.sync_retry_queue (
  id           uuid primary key default gen_random_uuid(),
  tenant_id    uuid not null references public.tenants(id) on delete cascade,
  job_id       uuid not null references planning.sync_jobs(id) on delete cascade,
  run_id       uuid references planning.sync_runs(id) on delete set null,
  record_ref   text not null,
  error        text not null,
  attempts     int not null default 1,
  max_attempts int not null default 5 check (max_attempts between 1 and 10),
  next_try_at  timestamptz not null default now() + interval '5 minutes',
  status       text not null default 'waiting' check (status in ('waiting','retrying','done','gave_up')),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);
create index if not exists sync_retry_tenant on planning.sync_retry_queue (tenant_id, status);

-- Row level security: owners and admins of the company may read; all writes go through the functions below.
do $$
declare t text;
begin
  foreach t in array array['sync_jobs','sync_field_maps','sync_runs','sync_conflicts','sync_retry_queue'] loop
    execute format('alter table planning.%I enable row level security', t);
    execute format('revoke all on planning.%I from public, anon, authenticated', t);
    execute format('grant select on planning.%I to authenticated', t);
    execute format('drop policy if exists %I on planning.%I', t || '_managers_read', t);
    execute format('create policy %I on planning.%I for select to authenticated using (tenant_id in (
      select tm.tenant_id from public.tenant_members tm where tm.user_id = (select auth.uid()) and tm.role in (''owner'', ''admin'')))',
      t || '_managers_read', t);
  end loop;
end $$;
