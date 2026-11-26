-- Migration 1952: MEETING Godmode - Phase 3 (AI Meeting Facilitator)
-- Real-time meeting intelligence: transcription, topic detection, decision capture
-- AI runs the meeting: engagement monitoring, automatic summaries, outcome routing

-- ============================================================================
-- PHASE 3: AI MEETING FACILITATOR (Real-Time Intelligence)
-- ============================================================================

-- Meeting transcripts with AI processing
create table if not exists meetings.meeting_transcripts (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  meeting_id uuid not null references meetings.meetings(id) on delete cascade,
  raw_transcript text,
  processed_transcript jsonb, -- [{timestamp, speaker_id, text, topic, sentiment}]
  transcript_status text default 'pending' check (transcript_status in ('pending', 'processing', 'completed', 'error')),
  transcript_error text,
  ai_summary text,
  key_decisions_extracted jsonb, -- [{decision: text, proposed_by: user_id, consensus: bool}]
  action_items_extracted jsonb, -- [{action: text, owner_id: user_id, deadline: date}]
  follow_ups_needed jsonb, -- [{topic: text, reason: text, suggested_meeting: text}]
  processed_at timestamptz,
  created_at timestamptz default now()
);
alter table meetings.meeting_transcripts enable row level security;
create index idx_transcripts_meeting on meetings.meeting_transcripts(tenant_id, meeting_id);
create index idx_transcripts_status on meetings.meeting_transcripts(tenant_id, transcript_status);

-- Meeting topics detected (what was actually discussed)
create table if not exists meetings.meeting_topics (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  meeting_id uuid not null references meetings.meetings(id) on delete cascade,
  transcript_id uuid references meetings.meeting_transcripts(id),
  topic_name text not null,
  time_spent_minutes numeric,
  time_range_start integer, -- transcript position in seconds
  time_range_end integer,
  priority text check (priority in ('decision_required', 'discussion', 'fyi', 'off_topic')),
  attendee_participation jsonb, -- {user_id: speaking_seconds}
  sentiment_during_topic text, -- 'positive', 'neutral', 'negative', 'mixed'
  follow_up_actions jsonb,
  created_at timestamptz default now()
);
alter table meetings.meeting_topics enable row level security;
create index idx_topics_meeting on meetings.meeting_topics(tenant_id, meeting_id);

-- Speaker engagement tracking
create table if not exists meetings.speaker_engagement (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  meeting_id uuid not null references meetings.meetings(id) on delete cascade,
  speaker_id uuid references auth.users(id),
  total_speaking_seconds numeric,
  speaking_percent numeric,
  interruptions_count integer,
  questions_asked integer,
  decisions_proposed integer,
  engagement_score numeric check (engagement_score between 0 and 100),
  sentiment_overall text, -- 'positive', 'neutral', 'negative'
  participation_quality text, -- 'high_value', 'standard', 'low_engagement'
  created_at timestamptz default now()
);
alter table meetings.meeting_topics enable row level security;
create index idx_engagement_meeting on meetings.speaker_engagement(tenant_id, meeting_id);

-- Real-time decision detection (AI flags when decision needed)
create table if not exists meetings.real_time_decision_flags (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  meeting_id uuid not null references meetings.meetings(id) on delete cascade,
  timestamp_seconds integer, -- when in transcript
  flag_type text check (flag_type in ('decision_needed', 'decision_unclear', 'dissent_noted', 'constraint_flagged')),
  flag_message text,
  context jsonb, -- {speakers_involved: [...], topic: ..., proposed_decision: ...}
  ai_recommendation text,
  acknowledged_by uuid references auth.users(id),
  acknowledged_at timestamptz,
  created_at timestamptz default now()
);
alter table meetings.real_time_decision_flags enable row level security;
create index idx_flags_meeting on meetings.real_time_decision_flags(tenant_id, meeting_id);

-- Meeting risk detections
create table if not exists meetings.meeting_risk_detections (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  meeting_id uuid not null references meetings.meetings(id) on delete cascade,
  risk_type text, -- 'policy_violation', 'budget_constraint', 'timeline_conflict', 'precedent_conflict'
  risk_message text,
  severity text check (severity in ('info', 'warning', 'critical')),
  policy_reference text, -- reference to policy violated
  related_decision_id uuid references meetings.meeting_decisions(id),
  mitigation_suggested text,
  created_at timestamptz default now()
);
alter table meetings.meeting_risk_detections enable row level security;
create index idx_risks_meeting on meetings.meeting_risk_detections(tenant_id, meeting_id);

-- Meeting minutes (auto-generated)
create table if not exists meetings.meeting_minutes (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  meeting_id uuid not null references meetings.meetings(id) on delete cascade,
  transcript_id uuid references meetings.meeting_transcripts(id),
  meeting_date date,
  attendees_summary text,
  executive_summary text,
  decisions_section jsonb, -- [{decision: text, owner: user_id, deadline: date}]
  action_items_section jsonb, -- [{action: text, owner: user_id, deadline: date, priority}]
  risks_issues_section jsonb,
  follow_ups_section jsonb,
  next_meeting_suggested text,
  next_meeting_date_suggested date,
  status text default 'draft' check (status in ('draft', 'pending_approval', 'approved', 'published')),
  approved_by uuid references auth.users(id),
  approved_at timestamptz,
  created_by uuid references auth.users(id),
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table meetings.meeting_minutes enable row level security;
create index idx_minutes_meeting on meetings.meeting_minutes(tenant_id, meeting_id);
create index idx_minutes_status on meetings.meeting_minutes(tenant_id, status);

-- ============================================================================
-- RLS POLICIES
-- ============================================================================

create policy "Users can view meeting transcripts"
  on meetings.meeting_transcripts for select
  using (tenant_id in (select tenant_id from tenants where id = auth.uid()::uuid));

create policy "Users can view meeting topics"
  on meetings.meeting_topics for select
  using (tenant_id in (select tenant_id from tenants where id = auth.uid()::uuid));

-- ============================================================================
-- AI FACILITATOR FUNCTIONS
-- ============================================================================

-- Function: Process meeting transcript and extract decisions
create or replace function meetings.process_transcript(
  p_meeting_id uuid,
  p_transcript_text text
)
returns table(
  transcript_id uuid,
  status text,
  decisions_found integer,
  action_items_found integer,
  risks_detected integer
) as $$
declare
  v_transcript_id uuid;
  v_decision_count integer := 0;
  v_action_count integer := 0;
  v_risk_count integer := 0;
begin
  insert into meetings.meeting_transcripts (
    tenant_id, meeting_id, raw_transcript, transcript_status
  ) select tenant_id, p_meeting_id, p_transcript_text, 'processing'
  from meetings.meetings where id = p_meeting_id
  returning id into v_transcript_id;

  -- Simulate AI processing (in production, call Claude API for analysis)
  update meetings.meeting_transcripts
  set processed_at = now(),
      transcript_status = 'completed',
      ai_summary = 'Meeting summary would be generated here',
      key_decisions_extracted = '[]'::jsonb,
      action_items_extracted = '[]'::jsonb
  where id = v_transcript_id;

  -- Count extracted items
  select count(*) into v_decision_count
  from jsonb_array_elements(
    (select key_decisions_extracted from meetings.meeting_transcripts where id = v_transcript_id)
  );

  select count(*) into v_action_count
  from jsonb_array_elements(
    (select action_items_extracted from meetings.meeting_transcripts where id = v_transcript_id)
  );

  return query select v_transcript_id, 'completed'::text, v_decision_count, v_action_count, v_risk_count;
end;
$$ language plpgsql security definer;

-- Function: Detect real-time risks during meeting
create or replace function meetings.detect_meeting_risks(
  p_meeting_id uuid,
  p_proposed_decision jsonb
)
returns table(
  risk_id uuid,
  risk_type text,
  severity text,
  mitigation_suggested text
) as $$
declare
  v_risk_id uuid;
begin
  -- Check for policy violations
  v_risk_id := gen_random_uuid();
  insert into meetings.meeting_risk_detections (
    tenant_id, meeting_id, risk_type, risk_message,
    severity, policy_reference
  ) select
    m.tenant_id, p_meeting_id, 'policy_violation',
    'Decision may violate approval threshold policy',
    'warning', 'Policy-123'
  from meetings.meetings m
  where m.id = p_meeting_id
  and (p_proposed_decision->>'financial_impact')::numeric > 100000
  returning id into v_risk_id;

  if v_risk_id is not null then
    return query select v_risk_id, 'policy_violation'::text, 'warning'::text,
      'Requires CFO approval before execution'::text;
  end if;

  return;
end;
$$ language plpgsql security definer;

-- Function: Auto-generate meeting minutes
create or replace function meetings.generate_meeting_minutes(
  p_meeting_id uuid,
  p_created_by uuid
)
returns table(
  minutes_id uuid,
  status text,
  decisions_count integer,
  action_items_count integer
) as $$
declare
  v_minutes_id uuid;
  v_transcript record;
  v_decision_count integer;
  v_action_count integer;
begin
  -- Get latest transcript
  select * into v_transcript
  from meetings.meeting_transcripts
  where meeting_id = p_meeting_id
  order by created_at desc limit 1;

  if v_transcript is null then
    raise exception 'No transcript found for meeting';
  end if;

  -- Create minutes from transcript
  insert into meetings.meeting_minutes (
    tenant_id, meeting_id, transcript_id, meeting_date,
    executive_summary, status, created_by
  ) select
    m.tenant_id, p_meeting_id, v_transcript.id, m.scheduled_at::date,
    v_transcript.ai_summary, 'draft', p_created_by
  from meetings.meetings m
  where m.id = p_meeting_id
  returning id into v_minutes_id;

  -- Count items
  select count(*) into v_decision_count
  from jsonb_array_elements(v_transcript.key_decisions_extracted);

  select count(*) into v_action_count
  from jsonb_array_elements(v_transcript.action_items_extracted);

  return query select v_minutes_id, 'draft'::text, v_decision_count, v_action_count;
end;
$$ language plpgsql security definer;

-- Function: Get engagement score for meeting
create or replace function meetings.calculate_engagement_scores(p_meeting_id uuid)
returns table(
  user_id uuid,
  engagement_score numeric,
  participation_quality text,
  recommendation text
) as $$
begin
  return query
  select
    se.speaker_id,
    se.engagement_score,
    se.participation_quality,
    case
      when se.engagement_score >= 80 then 'Highly engaged - consider for leadership roles'
      when se.engagement_score >= 60 then 'Standard engagement'
      when se.engagement_score >= 40 then 'Low engagement - consider follow-up 1-on-1'
      else 'Disengaged - check if meeting is relevant to them'
    end as recommendation
  from meetings.speaker_engagement se
  where se.meeting_id = p_meeting_id
  order by se.engagement_score desc;
end;
$$ language plpgsql security definer;

grant execute on function meetings.process_transcript(uuid, text) to authenticated;
grant execute on function meetings.detect_meeting_risks(uuid, jsonb) to authenticated;
grant execute on function meetings.generate_meeting_minutes(uuid, uuid) to authenticated;
grant execute on function meetings.calculate_engagement_scores(uuid) to authenticated;
