-- 1585: Social media publishing automation and analytics sync jobs

-- Processing queue for publishing
create or replace function social.process_publishing_queue()
returns void language plpgsql as $$
declare
  v_queue_item record;
  v_post record;
  v_draft record;
  v_connection record;
begin
  -- Process all pending items scheduled for now or earlier
  for v_queue_item in
    select * from social.publishing_queue
    where status = 'pending' and scheduled_for <= now()
    order by scheduled_for asc
    limit 50
  loop
    -- Get draft and connection details
    select * into v_draft from social.content_drafts where id = v_queue_item.draft_id;
    select * into v_connection from social.platform_connections where id = v_queue_item.connection_id;

    if v_draft is not null and v_connection is not null then
      begin
        -- Update status to publishing
        update social.publishing_queue set status = 'publishing' where id = v_queue_item.id;

        -- Call platform-specific publishing function
        -- In production, this would call an external service
        perform social.publish_to_platform(
          v_queue_item.platform,
          v_connection.access_token,
          v_draft.body,
          v_draft.media_urls,
          v_draft.tags
        );

        -- Mark as published
        update social.publishing_queue
        set status = 'published', published_at = now()
        where id = v_queue_item.id;

        -- Create published post record
        insert into social.published_posts (
          tenant_id, draft_id, connection_id, platform, account_id,
          platform_post_id, published_at
        ) values (
          v_draft.tenant_id, v_draft.id, v_queue_item.connection_id,
          v_queue_item.platform, v_queue_item.account_id,
          gen_random_uuid()::text, now()
        );

      exception when others then
        -- Log error and mark as failed
        update social.publishing_queue
        set status = 'failed', error_message = SQLERRM
        where id = v_queue_item.id;
      end;
    end if;
  end loop;
end $$;

-- Sync analytics from platforms
create or replace function social.sync_platform_analytics()
returns void language plpgsql as $$
declare
  v_post record;
  v_platform_data jsonb;
begin
  -- Get recently published posts that need analytics sync
  for v_post in
    select * from social.published_posts
    where engagement_synced_at is null or engagement_synced_at < now() - interval '1 hour'
    order by published_at desc
    limit 100
  loop
    begin
      -- Fetch analytics from platform (this would call external API)
      v_platform_data := social.fetch_post_analytics(v_post.platform, v_post.platform_post_id, v_post.account_id);

      if v_platform_data is not null then
        insert into social.post_analytics (
          post_id, platform, likes_count, comments_count, shares_count,
          saves_count, impressions, reach, engagement_rate, metadata
        ) values (
          v_post.id, v_post.platform,
          (v_platform_data->>'likes')::int,
          (v_platform_data->>'comments')::int,
          (v_platform_data->>'shares')::int,
          (v_platform_data->>'saves')::int,
          (v_platform_data->>'impressions')::int,
          (v_platform_data->>'reach')::int,
          (v_platform_data->>'engagement_rate')::numeric,
          v_platform_data
        );

        -- Update last sync time
        update social.published_posts
        set engagement_synced_at = now()
        where id = v_post.id;
      end if;

    exception when others then
      -- Log but continue
      perform sysadmin.log('social_analytics_sync_error', null, null,
        jsonb_build_object('post_id', v_post.id, 'error', SQLERRM));
    end;
  end loop;
end $$;

-- Daily dashboard metrics aggregation
create or replace function social.aggregate_daily_metrics()
returns void language plpgsql as $$
declare
  v_tenant record;
  v_today date;
begin
  v_today := current_date;

  for v_tenant in select distinct tenant_id from social.published_posts loop
    insert into social.dashboard_metrics (
      tenant_id, date, total_posts, total_engagement, total_reach, average_engagement_rate
    )
    select
      v_tenant.tenant_id,
      v_today,
      count(distinct spp.id),
      coalesce(sum(spa.likes_count + spa.comments_count + spa.shares_count), 0),
      coalesce(sum(spa.reach), 0),
      coalesce(avg(spa.engagement_rate), 0)
    from social.published_posts spp
    left join social.post_analytics spa on spa.post_id = spp.id
    where spp.tenant_id = v_tenant.tenant_id
      and date(spp.published_at) = v_today
    on conflict (tenant_id, date) do update set
      total_engagement = excluded.total_engagement,
      total_reach = excluded.total_reach,
      average_engagement_rate = excluded.average_engagement_rate;
  end loop;
end $$;

-- Schedule jobs (requires pg_cron extension)
select cron.schedule(
  'social-process-queue',
  '*/5 * * * *',  -- Every 5 minutes
  'select social.process_publishing_queue()'
);

select cron.schedule(
  'social-sync-analytics',
  '0 * * * *',  -- Every hour
  'select social.sync_platform_analytics()'
);

select cron.schedule(
  'social-aggregate-metrics',
  '0 1 * * *',  -- Daily at 1 AM
  'select social.aggregate_daily_metrics()'
);

-- Cleanup old analytics snapshots (keep 90 days)
select cron.schedule(
  'social-cleanup-old-analytics',
  '0 2 * * *',  -- Daily at 2 AM
  'delete from social.post_analytics where synced_at < now() - interval ''90 days'''
);
