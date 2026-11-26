-- 1584: Unified social media management module (god-mode)
-- Multi-platform orchestration for Instagram, TikTok, LinkedIn, Twitter/X, Facebook, YouTube, etc.

-- Create schema
create schema if not exists social;

-- Platform connections (OAuth, API keys)
create table if not exists social.platform_connections (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  platform text not null check (platform in ('instagram', 'tiktok', 'linkedin', 'twitter', 'facebook', 'youtube', 'pinterest', 'threads', 'gbp')),
  account_id text not null,
  account_name text,
  access_token text not null, -- encrypted
  refresh_token text, -- encrypted
  expires_at timestamptz,
  metadata jsonb default '{}',
  connected_by uuid references auth.users(id),
  connected_at timestamptz default now(),
  last_sync timestamptz,
  status text default 'active' check (status in ('active', 'inactive', 'revoked')),
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  unique(tenant_id, platform, account_id)
);
alter table social.platform_connections enable row level security;
create index idx_platform_connections_tenant on social.platform_connections(tenant_id);
create index idx_platform_connections_platform on social.platform_connections(platform);

-- Content drafts
create table if not exists social.content_drafts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  created_by uuid not null references auth.users(id),
  title text,
  body text not null,
  media_urls text[] default '{}', -- array of URLs to media files
  media_metadata jsonb default '{}', -- {video_duration, thumbnail, etc}
  format text check (format in ('text', 'carousel', 'video', 'reel', 'story', 'live')),
  tags text[] default '{}',
  mentions text[] default '{}',
  call_to_action text,
  schedule_for timestamptz,
  is_template boolean default false,
  template_category text, -- e.g., 'product_launch', 'engagement', 'promotional'
  ai_suggested boolean default false,
  status text default 'draft' check (status in ('draft', 'review', 'scheduled', 'published', 'archived')),
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table social.content_drafts enable row level security;
create index idx_content_drafts_tenant on social.content_drafts(tenant_id);
create index idx_content_drafts_status on social.content_drafts(status);
create index idx_content_drafts_schedule_for on social.content_drafts(schedule_for);

-- Publishing queue
create table if not exists social.publishing_queue (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  draft_id uuid not null references social.content_drafts(id) on delete cascade,
  connection_id uuid not null references social.platform_connections(id) on delete cascade,
  scheduled_for timestamptz not null,
  platform text not null,
  account_id text not null,
  status text default 'pending' check (status in ('pending', 'publishing', 'published', 'failed', 'cancelled')),
  platform_post_id text,
  error_message text,
  published_at timestamptz,
  queued_at timestamptz default now(),
  created_at timestamptz default now()
);
alter table social.publishing_queue enable row level security;
create index idx_publishing_queue_tenant on social.publishing_queue(tenant_id);
create index idx_publishing_queue_status on social.publishing_queue(status);
create index idx_publishing_queue_scheduled_for on social.publishing_queue(scheduled_for);

-- Published posts
create table if not exists social.published_posts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  draft_id uuid references social.content_drafts(id),
  connection_id uuid not null references social.platform_connections(id),
  platform text not null,
  account_id text not null,
  platform_post_id text not null unique,
  url text,
  status text default 'live' check (status in ('live', 'deleted', 'archived')),
  published_at timestamptz not null,
  engagement_synced_at timestamptz,
  created_at timestamptz default now(),
  unique(platform, account_id, platform_post_id)
);
alter table social.published_posts enable row level security;
create index idx_published_posts_tenant on social.published_posts(tenant_id);
create index idx_published_posts_platform on social.published_posts(platform);

-- Analytics snapshots
create table if not exists social.post_analytics (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references social.published_posts(id) on delete cascade,
  platform text not null,
  likes_count int default 0,
  comments_count int default 0,
  shares_count int default 0,
  saves_count int default 0,
  impressions int default 0,
  reach int default 0,
  engagement_rate numeric(5,2) default 0,
  clicks_count int default 0,
  conversions int default 0,
  metadata jsonb default '{}', -- platform-specific metrics
  synced_at timestamptz not null default now(),
  created_at timestamptz default now()
);
alter table social.post_analytics enable row level security;
create index idx_post_analytics_post_id on social.post_analytics(post_id);
create index idx_post_analytics_synced_at on social.post_analytics(synced_at);

-- Community engagement (comments, messages, mentions)
create table if not exists social.community_engagement (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  connection_id uuid references social.platform_connections(id),
  post_id uuid references social.published_posts(id),
  platform text not null,
  account_id text not null,
  engagement_type text check (engagement_type in ('comment', 'dm', 'mention', 'reply')),
  author_id text not null,
  author_name text,
  author_avatar text,
  content text not null,
  platform_engagement_id text unique,
  parent_engagement_id text,
  status text default 'new' check (status in ('new', 'read', 'replied', 'archived')),
  sentiment text check (sentiment in ('positive', 'neutral', 'negative')),
  responded_by uuid references auth.users(id),
  response_text text,
  response_sent_at timestamptz,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table social.community_engagement enable row level security;
create index idx_community_engagement_tenant on social.community_engagement(tenant_id);
create index idx_community_engagement_status on social.community_engagement(status);
create index idx_community_engagement_created_at on social.community_engagement(created_at);

-- Collaboration (approvals, assignments)
create table if not exists social.collaboration (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  draft_id uuid not null references social.content_drafts(id) on delete cascade,
  assigned_to uuid references auth.users(id),
  assigned_by uuid references auth.users(id),
  role text check (role in ('creator', 'reviewer', 'approver', 'publisher')),
  approval_status text default 'pending' check (approval_status in ('pending', 'approved', 'rejected', 'changes_requested')),
  comments text,
  approved_at timestamptz,
  created_at timestamptz default now()
);
alter table social.collaboration enable row level security;
create index idx_collaboration_tenant on social.collaboration(tenant_id);
create index idx_collaboration_draft_id on social.collaboration(draft_id);

-- Content templates (AI-generated or manual)
create table if not exists social.content_templates (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  created_by uuid references auth.users(id),
  name text not null,
  description text,
  category text, -- 'product_launch', 'engagement', 'promotional', 'educational', 'entertaining'
  template_body text not null, -- with {{placeholders}}
  media_placeholders text[] default '{}',
  suggested_hashtags text[] default '{}',
  suggested_cta text,
  format text check (format in ('text', 'carousel', 'video', 'reel', 'story')),
  platforms text[] default '{}', -- which platforms this works best on
  usage_count int default 0,
  performance_score numeric(3,2) default 0, -- 0-1 based on historical performance
  is_public boolean default false, -- sharable across all tenants
  is_ai_generated boolean default false,
  created_at timestamptz default now()
);
alter table social.content_templates enable row level security;
create index idx_content_templates_tenant on social.content_templates(tenant_id);

-- Team access & permissions
create table if not exists social.team_access (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  user_id uuid not null references auth.users(id),
  permission text check (permission in ('admin', 'editor', 'creator', 'reviewer', 'viewer')),
  can_publish boolean default false,
  can_delete boolean default false,
  created_at timestamptz default now(),
  unique(tenant_id, user_id)
);
alter table social.team_access enable row level security;

-- Multi-platform analytics dashboard snapshots
create table if not exists social.dashboard_metrics (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  date date not null,
  total_posts int default 0,
  total_engagement int default 0,
  total_reach int default 0,
  average_engagement_rate numeric(5,2) default 0,
  top_post_id uuid references social.published_posts(id),
  platform_breakdown jsonb default '{}', -- {instagram: {posts: 5, engagement: 100}, ...}
  created_at timestamptz default now(),
  unique(tenant_id, date)
);
alter table social.dashboard_metrics enable row level security;

-- RPC: Create content draft
create or replace function public.social_create_draft(
  p_tenant_id uuid,
  p_title text,
  p_body text,
  p_format text default 'text',
  p_media_urls text[] default '{}',
  p_schedule_for timestamptz default null
)
returns uuid language plpgsql security definer as $$
declare v_draft_id uuid;
begin
  perform sysadmin.require_tenant_access(p_tenant_id);
  insert into social.content_drafts (
    tenant_id, created_by, title, body, format, media_urls, schedule_for
  ) values (p_tenant_id, auth.uid(), p_title, p_body, p_format, p_media_urls, p_schedule_for)
  returning id into v_draft_id;

  perform sysadmin.log('social_draft_created', p_tenant_id, auth.uid(), jsonb_build_object('draft_id', v_draft_id, 'title', p_title));
  return v_draft_id;
end $$;

-- RPC: Get drafts with pagination
create or replace function public.social_drafts(
  p_tenant_id uuid,
  p_status text default null,
  p_limit int default 20,
  p_offset int default 0
)
returns table (
  id uuid,
  title text,
  body text,
  format text,
  status text,
  schedule_for timestamptz,
  created_by uuid,
  created_at timestamptz,
  total_count int
) language sql security definer as $$
  select
    cd.id, cd.title, cd.body, cd.format, cd.status, cd.schedule_for,
    cd.created_by, cd.created_at,
    count(*) over ()::int
  from social.content_drafts cd
  where cd.tenant_id = p_tenant_id
    and (p_status is null or cd.status = p_status)
  order by cd.created_at desc
  limit p_limit offset p_offset;
$$;

-- RPC: Queue content for publishing
create or replace function public.social_queue_post(
  p_tenant_id uuid,
  p_draft_id uuid,
  p_connection_ids uuid[],
  p_scheduled_for timestamptz
)
returns jsonb language plpgsql security definer as $$
declare
  v_connection_id uuid;
  v_count int := 0;
begin
  perform sysadmin.require_tenant_access(p_tenant_id);

  -- Verify draft belongs to tenant
  if not exists (select 1 from social.content_drafts where id = p_draft_id and tenant_id = p_tenant_id) then
    raise exception 'Draft not found';
  end if;

  -- Queue for each platform
  foreach v_connection_id in array p_connection_ids loop
    insert into social.publishing_queue (
      tenant_id, draft_id, connection_id, scheduled_for, platform, account_id
    )
    select
      p_tenant_id, p_draft_id, v_connection_id, p_scheduled_for,
      spc.platform, spc.account_id
    from social.platform_connections spc
    where spc.id = v_connection_id and spc.tenant_id = p_tenant_id;

    v_count := v_count + 1;
  end loop;

  update social.content_drafts set status = 'scheduled' where id = p_draft_id;
  perform sysadmin.log('social_post_queued', p_tenant_id, auth.uid(), jsonb_build_object('draft_id', p_draft_id, 'platforms', array_length(p_connection_ids, 1)));

  return jsonb_build_object('success', true, 'queued_count', v_count);
end $$;

-- RPC: Get analytics for dashboard
create or replace function public.social_analytics(
  p_tenant_id uuid,
  p_days int default 30
)
returns jsonb language plpgsql security definer as $$
declare
  v_result jsonb;
begin
  perform sysadmin.require_tenant_access(p_tenant_id);

  with post_stats as (
    select
      spp.platform,
      count(*) as total_posts,
      coalesce(sum((spa.likes_count + spa.comments_count + spa.shares_count)::int), 0) as total_engagement,
      coalesce(avg(spa.engagement_rate), 0) as avg_engagement_rate
    from social.published_posts spp
    left join social.post_analytics spa on spa.post_id = spp.id
    where spp.tenant_id = p_tenant_id
      and spp.published_at > now() - (p_days || ' days')::interval
    group by spp.platform
  )
  select jsonb_object_agg(
    platform,
    jsonb_build_object(
      'total_posts', total_posts,
      'engagement', total_engagement,
      'avg_engagement_rate', round(avg_engagement_rate::numeric, 2)
    )
  )
  into v_result
  from post_stats;

  return coalesce(v_result, '{}'::jsonb);
end $$;

grant execute on function public.social_create_draft to authenticated;
grant execute on function public.social_drafts to authenticated;
grant execute on function public.social_queue_post to authenticated;
grant execute on function public.social_analytics to authenticated;
