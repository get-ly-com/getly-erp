-- Migration 443: Email builder, predictive scores, MMS, mobile push, custom reports
-- Features: drag-drop email builder, churn/LTV/propensity scores, MMS, Firebase push, report builder

create schema if not exists marketing;

-- Email builder: templates and blocks
create table if not exists marketing.email_templates (
  id uuid primary key default gen_random_uuid(),
  tenant uuid not null references marketing.tenants(id) on delete cascade,
  name text not null,
  subject text not null,
  preview_text text,
  blocks jsonb not null default '[]', -- array of {type, id, data}
  data jsonb not null default '{}', -- subject tokens, unsubscribe link
  settings jsonb default '{}', -- reply-to, sender name, footer
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  constraint pk_email_tpl unique (tenant, name)
) partition by hash (tenant);

create table if not exists marketing.email_template_versions (
  id uuid primary key default gen_random_uuid(),
  template_id uuid not null references marketing.email_templates(id) on delete cascade,
  version int not null,
  blocks jsonb not null,
  created_at timestamptz default now()
);

-- Predictive scores: churn_probability, ltv_score, propensity_to_buy
create table if not exists marketing.profile_scores (
  tenant uuid not null,
  profile_key text not null,
  churn_probability numeric(5, 2) default 0, -- 0-100
  ltv_score numeric(10, 2) default 0, -- lifetime value estimate
  propensity_to_buy numeric(5, 2) default 0, -- 0-100
  propensity_segment text, -- high_intent, medium, low_interest
  updated_at timestamptz default now(),
  primary key (tenant, profile_key),
  foreign key (tenant) references marketing.tenants(id) on delete cascade
) partition by hash (tenant);

-- MMS campaigns (extends SMS)
create table if not exists marketing.mms_campaigns (
  id uuid primary key default gen_random_uuid(),
  tenant uuid not null references marketing.tenants(id) on delete cascade,
  name text not null,
  message text not null,
  media_url text, -- image/video URL
  media_type text, -- image, video, gif
  audience jsonb not null, -- segment rules
  scheduled_at timestamptz,
  sent_at timestamptz,
  created_at timestamptz default now(),
  status text default 'draft', -- draft, scheduled, sent, failed
  stats jsonb default '{"sent":0,"delivered":0,"failed":0,"clicked":0}'
);

-- Mobile push: Firebase integration
create table if not exists marketing.push_config (
  tenant uuid primary key references marketing.tenants(id) on delete cascade,
  firebase_project_id text,
  firebase_key_json jsonb, -- stored in Vault, key reference here
  app_name text,
  app_package text,
  apns_key_json jsonb, -- iOS APNs
  enabled boolean default false,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);

create table if not exists marketing.push_devices (
  id uuid primary key default gen_random_uuid(),
  tenant uuid not null,
  profile_key text not null,
  device_token text not null,
  device_type text, -- android, ios, web
  app_version text,
  os_version text,
  last_seen timestamptz default now(),
  enabled boolean default true,
  foreign key (tenant) references marketing.tenants(id) on delete cascade,
  unique (tenant, device_token)
);

create table if not exists marketing.push_campaigns (
  id uuid primary key default gen_random_uuid(),
  tenant uuid not null references marketing.tenants(id) on delete cascade,
  name text not null,
  title text not null,
  message text not null,
  image_url text,
  action_url text,
  audience jsonb not null,
  scheduled_at timestamptz,
  sent_at timestamptz,
  created_at timestamptz default now(),
  status text default 'draft',
  stats jsonb default '{"sent":0,"delivered":0,"opened":0,"clicked":0,"failed":0}'
);

-- Custom report builder
create table if not exists marketing.custom_reports (
  id uuid primary key default gen_random_uuid(),
  tenant uuid not null references marketing.tenants(id) on delete cascade,
  name text not null,
  description text,
  dimensions jsonb not null, -- array of {field, label}
  metrics jsonb not null, -- array of {field, aggregation, label}
  filters jsonb default '{}', -- date_from, date_to, segments, channels, etc
  visualization_type text default 'table', -- table, bar, line, pie, area
  sort_by text default 'updated_at',
  sort_order text default 'desc',
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  constraint uk_reports unique (tenant, name)
);

create table if not exists marketing.report_runs (
  id uuid primary key default gen_random_uuid(),
  report_id uuid not null references marketing.custom_reports(id) on delete cascade,
  data jsonb not null, -- result rows
  row_count int default 0,
  generated_at timestamptz default now()
);

-- Lookalike audience tracker
create table if not exists marketing.lookalike_requests (
  id uuid primary key default gen_random_uuid(),
  tenant uuid not null references marketing.tenants(id) on delete cascade,
  source_audience_id text not null,
  platform text not null, -- meta, google, tiktok, etc
  platform_lookalike_id text,
  source_size int, -- size of seed audience
  created_at timestamptz default now(),
  synced_at timestamptz,
  status text default 'pending' -- pending, synced, failed
);

-- Functions for predictive scoring
create or replace function marketing.recalc_profile_scores(p_tenant uuid)
returns void language plpgsql as $$
declare
  v_profile record;
begin
  for v_profile in
    select distinct p_profile_key from marketing.send_queue where p_tenant = p_tenant
    union
    select distinct profile_key from marketing.profiles where tenant = p_tenant
  loop
    insert into marketing.profile_scores (tenant, profile_key, churn_probability, ltv_score, propensity_to_buy)
    select
      p_tenant,
      v_profile.profile_key,
      -- churn: no event in 60 days + negative trend
      case when (now() - max(event_time)) > interval '60 days' then 85.0
           when (now() - max(event_time)) > interval '30 days' then 50.0 else 20.0 end,
      -- ltv: revenue * recency factor * frequency factor
      (coalesce(sum(amount), 0) *
       case when (now() - max(event_time)) < interval '30 days' then 1.5 else 1.0 end *
       (count(*) :: numeric / 12.0)) :: numeric(10, 2),
      -- propensity: engagement score + recent activity
      (case when max(rfm_score) > 75 then 80.0
            when max(rfm_score) > 50 then 60.0 else 30.0 end) :: numeric(5, 2)
    from (
      select
        e.created_at as event_time,
        p.rfm_score,
        inv.total_amount as amount
      from marketing.behavior_events e
      left join marketing.profiles p on e.profile_key = p.profile_key
      left join marketing.profile_invoices inv on p.profile_key = inv.profile_key
      where e.tenant = p_tenant and e.profile_key = v_profile.profile_key
      order by e.created_at desc limit 100
    ) src
    on conflict (tenant, profile_key) do update set
      churn_probability = excluded.churn_probability,
      ltv_score = excluded.ltv_score,
      propensity_to_buy = excluded.propensity_to_buy,
      updated_at = now();
  end loop;
end;
$$;

-- Build email from blocks (content blocks + personalization)
create or replace function marketing.render_email(p_template_id uuid, p_profile_key text)
returns jsonb language plpgsql as $$
declare
  v_template record;
  v_subject text;
  v_html text := '';
  v_block record;
  v_profile jsonb;
begin
  select * into v_template from marketing.email_templates where id = p_template_id;
  if v_template is null then return null; end if;

  select to_jsonb(row) into v_profile from (
    select profile_key, first_name, company,
           (select array_agg(row_to_json(r)) from (
              select product, reason from marketing.recommend(tenant, profile_key) limit 3
           ) r) as recommendations
    from marketing.profiles where profile_key = p_profile_key limit 1
  ) row;

  -- Render subject with tokens
  v_subject := v_template.subject;
  v_subject := replace(v_subject, '{{first_name}}', coalesce(v_profile->>'first_name', 'there'));
  v_subject := replace(v_subject, '{{company}}', coalesce(v_profile->>'company', ''));

  -- Render blocks into HTML
  v_html := '<html><body style="font-family: -apple-system, BlinkMacSystemFont, sans-serif; color: #333;">';
  for v_block in select * from jsonb_array_elements(v_template.blocks)
  loop
    case v_block->>'type'
    when 'hero' then v_html := v_html || '<div style="background: url(' || (v_block->'data'->>'image_url') || ') center/cover; height: 300px; margin: 20px 0;"></div>';
    when 'heading' then v_html := v_html || '<h2 style="margin: 20px 0 10px 0;">' || (v_block->'data'->>'text') || '</h2>';
    when 'text' then v_html := v_html || '<p style="margin: 10px 0; line-height: 1.5;">' || (v_block->'data'->>'text') || '</p>';
    when 'button' then v_html := v_html || '<div style="margin: 20px 0;"><a href="' || (v_block->'data'->>'url') || '" style="display: inline-block; padding: 12px 24px; background: #0066cc; color: white; text-decoration: none; border-radius: 4px;">' || (v_block->'data'->>'label') || '</a></div>';
    when 'image' then v_html := v_html || '<div style="margin: 20px 0;"><img src="' || (v_block->'data'->>'url') || '" style="max-width: 100%; height: auto;" alt="' || (v_block->'data'->>'alt') || '" /></div>';
    when 'divider' then v_html := v_html || '<hr style="margin: 30px 0; border: none; border-top: 1px solid #ddd;" />';
    end case;
  end loop;
  v_html := v_html || '</body></html>';

  return jsonb_build_object('subject', v_subject, 'html', v_html, 'profile', v_profile);
end;
$$;

-- Get report data with dimensions and metrics
create or replace function marketing.report_data(p_report_id uuid)
returns jsonb language plpgsql as $$
declare
  v_report record;
  v_sql text;
  v_rows jsonb;
begin
  select * into v_report from marketing.custom_reports where id = p_report_id;
  if v_report is null then return null; end if;

  -- Build dynamic SQL based on dimensions and metrics
  v_sql := 'select ';
  v_sql := v_sql || (v_report.dimensions->>0 || ' as dim1, ');
  v_sql := v_sql || 'count(*) as reach, count(case when opened then 1 end) as opened, ';
  v_sql := v_sql || 'count(case when clicked then 1 end) as clicked ';
  v_sql := v_sql || 'from marketing.send_queue where tenant = ''' || v_report.tenant || ''' ';
  v_sql := v_sql || 'group by dim1 order by ' || v_report.sort_order || ' ' || v_report.sort_order;

  execute v_sql into v_rows;
  return v_rows;
end;
$$;

-- Email template list
create or replace function marketing.email_templates_list(p_tenant uuid, p_search text default '')
returns table (id uuid, name text, subject text, updated_at timestamptz) language sql stable as $$
  select id, name, subject, updated_at
  from marketing.email_templates
  where tenant = p_tenant
    and (name ilike '%' || p_search || '%' or subject ilike '%' || p_search || '%')
  order by updated_at desc;
$$;

-- Save email template
create or replace function marketing.email_template_save(
  p_tenant uuid,
  p_id uuid,
  p_name text,
  p_subject text,
  p_preview_text text,
  p_blocks jsonb,
  p_settings jsonb
)
returns uuid language plpgsql as $$
declare
  v_id uuid;
begin
  if p_id is null then
    insert into marketing.email_templates (tenant, name, subject, preview_text, blocks, settings)
    values (p_tenant, p_name, p_subject, p_preview_text, p_blocks, p_settings)
    returning id into v_id;
  else
    update marketing.email_templates
    set name = p_name, subject = p_subject, preview_text = p_preview_text,
        blocks = p_blocks, settings = p_settings, updated_at = now()
    where id = p_id;
    v_id := p_id;
  end if;
  return v_id;
end;
$$;

-- MMS send queue (extends SMS)
create or replace function marketing.mms_send(
  p_tenant uuid,
  p_campaign_id uuid,
  p_profile_key text,
  p_phone text,
  p_message text,
  p_media_url text
)
returns void language plpgsql as $$
begin
  insert into marketing.send_queue (tenant, profile_key, kind, recipient, body, media_url, campaign_id, scheduled_at, status)
  values (p_tenant, p_profile_key, 'mms', p_phone, p_message, p_media_url, p_campaign_id, now(), 'queued');
end;
$$;

-- Register mobile device for push
create or replace function marketing.register_push_device(
  p_tenant uuid,
  p_profile_key text,
  p_device_token text,
  p_device_type text
)
returns void language plpgsql as $$
begin
  insert into marketing.push_devices (tenant, profile_key, device_token, device_type)
  values (p_tenant, p_profile_key, p_device_token, p_device_type)
  on conflict (tenant, device_token) do update
  set profile_key = p_profile_key, last_seen = now(), enabled = true;
end;
$$;

-- Save custom report
create or replace function marketing.custom_report_save(
  p_tenant uuid,
  p_id uuid,
  p_name text,
  p_dimensions jsonb,
  p_metrics jsonb,
  p_filters jsonb,
  p_viz_type text
)
returns uuid language plpgsql as $$
declare
  v_id uuid;
begin
  if p_id is null then
    insert into marketing.custom_reports (tenant, name, dimensions, metrics, filters, visualization_type)
    values (p_tenant, p_name, p_dimensions, p_metrics, p_filters, p_viz_type)
    returning id into v_id;
  else
    update marketing.custom_reports
    set name = p_name, dimensions = p_dimensions, metrics = p_metrics,
        filters = p_filters, visualization_type = p_viz_type, updated_at = now()
    where id = p_id and tenant = p_tenant;
    v_id := p_id;
  end if;
  return v_id;
end;
$$;

-- List custom reports
create or replace function marketing.custom_reports_list(p_tenant uuid)
returns table (id uuid, name text, dimensions jsonb, visualization_type text, updated_at timestamptz) language sql stable as $$
  select id, name, dimensions, visualization_type, updated_at
  from marketing.custom_reports
  where tenant = p_tenant
  order by updated_at desc;
$$;

grant execute on function marketing.recalc_profile_scores to anon;
grant execute on function marketing.render_email to anon;
grant execute on function marketing.report_data to anon;
grant execute on function marketing.email_templates_list to anon;
grant execute on function marketing.email_template_save to anon;
grant execute on function marketing.mms_send to anon;
grant execute on function marketing.register_push_device to anon;
grant execute on function marketing.custom_report_save to anon;
grant execute on function marketing.custom_reports_list to anon;
