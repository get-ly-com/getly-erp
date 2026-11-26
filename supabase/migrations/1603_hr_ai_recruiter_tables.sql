-- 1603: HR AI Recruiter Module (god-mode)
-- Multi-industry AI-powered recruitment, candidate scoring, and pipeline automation
-- Supports job posting, resume parsing, candidate ranking, and pipeline management

-- Create schema
create schema if not exists recruitment;

-- Job postings
create table if not exists recruitment.jobs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  created_by uuid not null references auth.users(id),
  title text not null, -- e.g., "Senior Software Engineer"
  industry_id uuid references industries(id),
  description text,
  requirements text, -- comma-separated skills/experience requirements
  salary_min numeric,
  salary_max numeric,
  location text,
  job_type text check (job_type in ('full-time', 'part-time', 'contract', 'temporary')),
  status text default 'open' check (status in ('draft', 'open', 'closed', 'filled')),
  required_skills jsonb, -- array of {skill, proficiency_level, years_experience}
  ai_scoring_enabled boolean default true,
  auto_advance_threshold numeric default 0.75, -- advance candidates with score > 75%
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table recruitment.jobs enable row level security;
create index idx_jobs_tenant on recruitment.jobs(tenant_id);
create index idx_jobs_status on recruitment.jobs(status);
create index idx_jobs_created_at on recruitment.jobs(created_at);

-- Candidates
create table if not exists recruitment.candidates (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  source_channel text check (source_channel in ('api', 'email', 'upload', 'linkedin', 'indeed')),
  full_name text not null,
  email text not null,
  phone text,
  resume_file_path text,
  resume_text text, -- parsed resume content
  linkedin_url text,
  resume_hash text unique, -- to prevent duplicates
  parsed_data jsonb, -- {skills: [], education: [], experience: [], certifications: []}
  status text default 'new' check (status in ('new', 'screening', 'interviewed', 'offered', 'hired', 'rejected', 'archived')),
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  unique(tenant_id, resume_hash)
);
alter table recruitment.candidates enable row level security;
create index idx_candidates_tenant on recruitment.candidates(tenant_id);
create index idx_candidates_status on recruitment.candidates(status);
create index idx_candidates_email on recruitment.candidates(email);
create index idx_candidates_created_at on recruitment.candidates(created_at);

-- AI Scoring Scorecards
create table if not exists recruitment.ai_scorecards (
  id uuid primary key default gen_random_uuid(),
  candidate_id uuid not null references recruitment.candidates(id) on delete cascade,
  job_id uuid not null references recruitment.jobs(id) on delete cascade,
  tenant_id uuid not null references tenants(id) on delete cascade,
  overall_score numeric not null check (overall_score >= 0 and overall_score <= 100),
  skill_match_score numeric check (skill_match_score >= 0 and skill_match_score <= 100),
  experience_score numeric check (experience_score >= 0 and experience_score <= 100),
  education_score numeric check (education_score >= 0 and education_score <= 100),
  cultural_fit_score numeric check (cultural_fit_score >= 0 and cultural_fit_score <= 100),
  scoring_explanation jsonb, -- {skill_matches: [], missing_skills: [], experience_highlights: [], reasoning: ""}
  ai_model_version text, -- version of AI model used for scoring
  confidence_level numeric check (confidence_level >= 0 and confidence_level <= 1),
  manual_override boolean default false,
  manual_override_by uuid references auth.users(id),
  manual_override_reason text,
  manual_override_score numeric check (manual_override_score >= 0 and manual_override_score <= 100),
  ranked_position integer, -- position in ranked list for this job
  is_flagged boolean default false, -- god-mode admin flag
  flag_reason text,
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  unique(candidate_id, job_id)
);
alter table recruitment.ai_scorecards enable row level security;
create index idx_scorecards_tenant on recruitment.ai_scorecards(tenant_id);
create index idx_scorecards_job on recruitment.ai_scorecards(job_id);
create index idx_scorecards_candidate on recruitment.ai_scorecards(candidate_id);
create index idx_scorecards_overall_score on recruitment.ai_scorecards(overall_score desc);
create index idx_scorecards_ranked on recruitment.ai_scorecards(job_id, ranked_position);

-- Pipeline Stages (customizable per job)
create table if not exists recruitment.pipeline_stages (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  job_id uuid not null references recruitment.jobs(id) on delete cascade,
  stage_name text not null, -- e.g., "Resume Review", "Phone Screen", "Technical Interview", "Offer"
  stage_order integer not null,
  auto_advance_eligible boolean default false, -- can AI auto-advance to next stage?
  min_score_to_advance numeric, -- min AI score required to auto-advance
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  unique(job_id, stage_order)
);
alter table recruitment.pipeline_stages enable row level security;
create index idx_pipeline_stages_job on recruitment.pipeline_stages(job_id);

-- Candidate Pipeline Positions (track candidate movement through job pipeline)
create table if not exists recruitment.candidate_pipeline_moves (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  candidate_id uuid not null references recruitment.candidates(id) on delete cascade,
  job_id uuid not null references recruitment.jobs(id) on delete cascade,
  current_stage_id uuid references recruitment.pipeline_stages(id),
  previous_stage_id uuid references recruitment.pipeline_stages(id),
  moved_by uuid not null references auth.users(id),
  move_reason text, -- 'ai_auto_advance', 'manual_move', 'god_mode_override', etc.
  is_god_mode_move boolean default false,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table recruitment.candidate_pipeline_moves enable row level security;
create index idx_pipeline_moves_tenant on recruitment.candidate_pipeline_moves(tenant_id);
create index idx_pipeline_moves_candidate on recruitment.candidate_pipeline_moves(candidate_id);
create index idx_pipeline_moves_job on recruitment.candidate_pipeline_moves(job_id);
create index idx_pipeline_moves_created_at on recruitment.candidate_pipeline_moves(created_at);

-- Batch Scoring Operations (track bulk resume processing)
create table if not exists recruitment.batch_operations (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references tenants(id) on delete cascade,
  created_by uuid not null references auth.users(id),
  job_id uuid not null references recruitment.jobs(id) on delete cascade,
  batch_name text,
  file_path text, -- S3/Storage path to uploaded CSV or PDF batch
  file_type text check (file_type in ('csv', 'pdf', 'xlsx')),
  total_resumes integer,
  processed_count integer default 0,
  successful_count integer default 0,
  failed_count integer default 0,
  status text default 'queued' check (status in ('queued', 'processing', 'completed', 'failed')),
  error_log jsonb, -- array of {resume_index, error_message}
  processing_started_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table recruitment.batch_operations enable row level security;
create index idx_batch_ops_tenant on recruitment.batch_operations(tenant_id);
create index idx_batch_ops_status on recruitment.batch_operations(status);
create index idx_batch_ops_job on recruitment.batch_operations(job_id);

-- God-Mode Admin Overrides (audit trail of admin actions)
create table if not exists recruitment.god_mode_actions (
  id uuid primary key default gen_random_uuid(),
  admin_user_id uuid not null references auth.users(id),
  tenant_id uuid references tenants(id), -- null = cross-tenant action
  action_type text not null check (action_type in (
    'override_score', 'force_rank', 'batch_approve', 'batch_reject',
    'force_advance', 'force_reject', 'see_all_candidates', 'reset_pipeline',
    'delete_candidate', 'merge_candidates'
  )),
  candidate_id uuid references recruitment.candidates(id),
  job_id uuid references recruitment.jobs(id),
  details jsonb, -- action-specific details (old_score, new_score, reason, etc.)
  created_at timestamptz default now()
);
alter table recruitment.god_mode_actions enable row level security;
create index idx_god_mode_actions_admin on recruitment.god_mode_actions(admin_user_id);
create index idx_god_mode_actions_created_at on recruitment.god_mode_actions(created_at);

-- Candidate Interview Feedback
create table if not exists recruitment.interview_feedback (
  id uuid primary key default gen_random_uuid(),
  candidate_id uuid not null references recruitment.candidates(id) on delete cascade,
  job_id uuid not null references recruitment.jobs(id) on delete cascade,
  tenant_id uuid not null references tenants(id) on delete cascade,
  interviewer_id uuid not null references auth.users(id),
  interview_round integer,
  feedback_text text,
  rating numeric check (rating >= 0 and rating <= 5),
  recommendation text check (recommendation in ('advance', 'hold', 'reject')),
  created_at timestamptz default now(),
  updated_at timestamptz default now()
);
alter table recruitment.interview_feedback enable row level security;
create index idx_feedback_candidate on recruitment.interview_feedback(candidate_id);
create index idx_feedback_job on recruitment.interview_feedback(job_id);
create index idx_feedback_tenant on recruitment.interview_feedback(tenant_id);

-- Grants for god-mode access (recruiters vs admins)
grant select on recruitment.jobs to authenticated;
grant select on recruitment.candidates to authenticated;
grant select on recruitment.ai_scorecards to authenticated;
grant select on recruitment.pipeline_stages to authenticated;
grant select on recruitment.candidate_pipeline_moves to authenticated;
grant select on recruitment.batch_operations to authenticated;
grant select on recruitment.interview_feedback to authenticated;
grant select on recruitment.god_mode_actions to authenticated;
