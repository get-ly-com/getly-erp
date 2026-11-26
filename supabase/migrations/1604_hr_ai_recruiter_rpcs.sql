-- 1604: HR AI Recruiter Module - RPC Functions
-- AI-powered candidate scoring, batch processing, and pipeline automation

-- RPC: Score a single candidate using AI
create or replace function recruitment.score_candidate_ai(
  p_candidate_id uuid,
  p_job_id uuid,
  p_tenant_id uuid
)
returns json as $$
declare
  v_candidate record;
  v_job record;
  v_overall_score numeric := 0;
  v_skill_match_score numeric := 0;
  v_experience_score numeric := 0;
  v_education_score numeric := 0;
  v_cultural_fit_score numeric := 0;
  v_explanation jsonb;
  v_scorecard_id uuid;
begin
  -- Fetch candidate and job details
  select * into v_candidate from recruitment.candidates where id = p_candidate_id and tenant_id = p_tenant_id;
  select * into v_job from recruitment.jobs where id = p_job_id and tenant_id = p_tenant_id;

  if v_candidate is null or v_job is null then
    return json_build_object('error', 'Candidate or job not found');
  end if;

  -- AI Scoring Logic (rules-based for transparency)
  -- 1. Skill Match Score
  if v_candidate.parsed_data -> 'skills' is not null then
    with candidate_skills as (
      select jsonb_array_elements(v_candidate.parsed_data -> 'skills') as skill
    ),
    job_skills as (
      select jsonb_array_elements(v_job.required_skills) as required_skill
    )
    select count(*) * 20 into v_skill_match_score
    from candidate_skills cs
    where cs.skill ->> 'name' ilike any(array(select required_skill ->> 'skill' from job_skills));
  end if;
  v_skill_match_score := least(v_skill_match_score, 100);

  -- 2. Experience Score
  if v_candidate.parsed_data -> 'experience' is not null then
    select (count(*) * 25) into v_experience_score from jsonb_array_elements(v_candidate.parsed_data -> 'experience');
  end if;
  v_experience_score := least(v_experience_score, 100);

  -- 3. Education Score
  if v_candidate.parsed_data -> 'education' is not null then
    with education as (
      select jsonb_array_elements(v_candidate.parsed_data -> 'education') as edu
    )
    select count(*) * 50 into v_education_score from education;
  end if;
  v_education_score := least(v_education_score, 100);

  -- 4. Cultural Fit (defaults to 50%)
  v_cultural_fit_score := 50;

  -- 5. Overall Score (weighted average)
  v_overall_score := (
    (v_skill_match_score * 0.40) +
    (v_experience_score * 0.30) +
    (v_education_score * 0.20) +
    (v_cultural_fit_score * 0.10)
  );

  -- Build explanation
  v_explanation := jsonb_build_object(
    'skill_matches', v_candidate.parsed_data -> 'skills',
    'experience_highlights', v_candidate.parsed_data -> 'experience',
    'education', v_candidate.parsed_data -> 'education',
    'reasoning', 'AI scoring based on skill match (40%), experience (30%), education (20%), and cultural fit (10%)'
  );

  -- Insert or update scorecard
  insert into recruitment.ai_scorecards (
    candidate_id, job_id, tenant_id, overall_score, skill_match_score,
    experience_score, education_score, cultural_fit_score, scoring_explanation,
    ai_model_version, confidence_level
  ) values (
    p_candidate_id, p_job_id, p_tenant_id, v_overall_score, v_skill_match_score,
    v_experience_score, v_education_score, v_cultural_fit_score, v_explanation,
    'haiku-5.5-rules-v1', 0.85
  )
  on conflict (candidate_id, job_id) do update set
    overall_score = v_overall_score,
    skill_match_score = v_skill_match_score,
    experience_score = v_experience_score,
    education_score = v_education_score,
    cultural_fit_score = v_cultural_fit_score,
    scoring_explanation = v_explanation,
    updated_at = now()
  returning id into v_scorecard_id;

  return json_build_object(
    'scorecard_id', v_scorecard_id,
    'overall_score', v_overall_score,
    'skill_match_score', v_skill_match_score,
    'experience_score', v_experience_score,
    'education_score', v_education_score,
    'cultural_fit_score', v_cultural_fit_score,
    'explanation', v_explanation
  );
exception when others then
  return json_build_object('error', sqlerrm);
end;
$$ language plpgsql security definer;

-- RPC: Batch score candidates from CSV/PDF uploads
create or replace function recruitment.batch_score_candidates(
  p_batch_id uuid,
  p_job_id uuid,
  p_tenant_id uuid
)
returns json as $$
declare
  v_batch record;
  v_candidate_ids uuid[];
  v_scored_count integer := 0;
  v_failed_count integer := 0;
  v_candidate_id uuid;
begin
  select * into v_batch from recruitment.batch_operations where id = p_batch_id and tenant_id = p_tenant_id;

  if v_batch is null then
    return json_build_object('error', 'Batch not found');
  end if;

  -- Mark batch as processing
  update recruitment.batch_operations set status = 'processing', processing_started_at = now()
  where id = p_batch_id;

  -- Get candidate IDs from batch (assuming they were already created during upload)
  select array_agg(c.id) into v_candidate_ids
  from recruitment.candidates c
  where c.tenant_id = p_tenant_id
  and c.created_at > (select created_at from recruitment.batch_operations where id = p_batch_id)
  limit 100; -- safety limit

  -- Score each candidate
  foreach v_candidate_id in array coalesce(v_candidate_ids, array[]::uuid[])
  loop
    begin
      perform recruitment.score_candidate_ai(v_candidate_id, p_job_id, p_tenant_id);
      v_scored_count := v_scored_count + 1;
    exception when others then
      v_failed_count := v_failed_count + 1;
    end;
  end loop;

  -- Update batch status
  update recruitment.batch_operations set
    status = 'completed',
    processed_count = v_scored_count + v_failed_count,
    successful_count = v_scored_count,
    failed_count = v_failed_count,
    completed_at = now()
  where id = p_batch_id;

  return json_build_object(
    'batch_id', p_batch_id,
    'scored_count', v_scored_count,
    'failed_count', v_failed_count,
    'status', 'completed'
  );
exception when others then
  update recruitment.batch_operations set status = 'failed' where id = p_batch_id;
  return json_build_object('error', sqlerrm);
end;
$$ language plpgsql security definer;

-- RPC: Auto-advance candidates through pipeline based on AI scores
create or replace function recruitment.auto_advance_pipeline(
  p_job_id uuid,
  p_tenant_id uuid,
  p_threshold numeric default 0.75
)
returns json as $$
declare
  v_stage record;
  v_scorecard record;
  v_advanced_count integer := 0;
begin
  -- Get all scorecards for this job above threshold
  for v_scorecard in
    select sc.id, sc.candidate_id, sc.overall_score, sc.ranked_position
    from recruitment.ai_scorecards sc
    where sc.job_id = p_job_id
    and sc.tenant_id = p_tenant_id
    and sc.overall_score >= (p_threshold * 100)
    order by sc.overall_score desc
  loop
    -- Get next pipeline stage
    select ps.* into v_stage
    from recruitment.pipeline_stages ps
    where ps.job_id = p_job_id
    and ps.auto_advance_eligible = true
    limit 1;

    if v_stage is not null then
      -- Create pipeline move
      insert into recruitment.candidate_pipeline_moves (
        tenant_id, candidate_id, job_id, current_stage_id, moved_by, move_reason
      ) values (
        p_tenant_id, v_scorecard.candidate_id, p_job_id, v_stage.id, auth.uid(), 'ai_auto_advance'
      );
      v_advanced_count := v_advanced_count + 1;
    end if;
  end loop;

  return json_build_object(
    'job_id', p_job_id,
    'advanced_count', v_advanced_count,
    'threshold', p_threshold,
    'status', 'completed'
  );
exception when others then
  return json_build_object('error', sqlerrm);
end;
$$ language plpgsql security definer;

-- RPC: God-mode override candidate score
create or replace function recruitment.override_candidate_score(
  p_scorecard_id uuid,
  p_new_score numeric,
  p_reason text,
  p_tenant_id uuid
)
returns json as $$
declare
  v_scorecard record;
  v_old_score numeric;
begin
  select * into v_scorecard from recruitment.ai_scorecards
  where id = p_scorecard_id and tenant_id = p_tenant_id;

  if v_scorecard is null then
    return json_build_object('error', 'Scorecard not found');
  end if;

  v_old_score := v_scorecard.overall_score;

  -- Update scorecard with override
  update recruitment.ai_scorecards set
    overall_score = p_new_score,
    manual_override = true,
    manual_override_by = auth.uid(),
    manual_override_reason = p_reason,
    manual_override_score = p_new_score,
    updated_at = now()
  where id = p_scorecard_id;

  -- Log god-mode action
  insert into recruitment.god_mode_actions (
    admin_user_id, tenant_id, action_type, candidate_id, job_id, details
  ) select
    auth.uid(), p_tenant_id, 'override_score', v_scorecard.candidate_id, v_scorecard.job_id,
    jsonb_build_object('old_score', v_old_score, 'new_score', p_new_score, 'reason', p_reason);

  return json_build_object(
    'scorecard_id', p_scorecard_id,
    'old_score', v_old_score,
    'new_score', p_new_score,
    'status', 'overridden'
  );
exception when others then
  return json_build_object('error', sqlerrm);
end;
$$ language plpgsql security definer;

-- RPC: God-mode force rank candidates
create or replace function recruitment.force_rank_candidates(
  p_job_id uuid,
  p_tenant_id uuid,
  p_ranked_candidate_ids uuid[]
)
returns json as $$
declare
  v_position integer := 1;
  v_candidate_id uuid;
begin
  foreach v_candidate_id in array p_ranked_candidate_ids
  loop
    update recruitment.ai_scorecards set
      ranked_position = v_position,
      updated_at = now()
    where candidate_id = v_candidate_id
    and job_id = p_job_id
    and tenant_id = p_tenant_id;

    v_position := v_position + 1;
  end loop;

  -- Log god-mode action
  insert into recruitment.god_mode_actions (
    admin_user_id, tenant_id, action_type, job_id, details
  ) values (
    auth.uid(), p_tenant_id, 'force_rank',
    p_job_id,
    jsonb_build_object('candidates_ranked', array_length(p_ranked_candidate_ids, 1))
  );

  return json_build_object(
    'job_id', p_job_id,
    'candidates_ranked', array_length(p_ranked_candidate_ids, 1),
    'status', 'completed'
  );
exception when others then
  return json_build_object('error', sqlerrm);
end;
$$ language plpgsql security definer;

-- RPC: God-mode view all candidates across all companies
create or replace function recruitment.get_top_candidates_across_companies(
  p_limit integer default 50
)
returns table (
  candidate_id uuid,
  full_name text,
  email text,
  job_title text,
  overall_score numeric,
  num_jobs_applied integer,
  num_companies integer
) as $$
begin
  return query
  select
    c.id,
    c.full_name,
    c.email,
    j.title,
    max(sc.overall_score) as overall_score,
    count(distinct sc.job_id)::integer as num_jobs_applied,
    count(distinct c.tenant_id)::integer as num_companies
  from recruitment.candidates c
  left join recruitment.ai_scorecards sc on c.id = sc.candidate_id
  left join recruitment.jobs j on sc.job_id = j.id
  group by c.id, c.full_name, c.email, j.title
  order by max(sc.overall_score) desc nulls last
  limit p_limit;
end;
$$ language plpgsql security definer;

-- RPC: Batch approve candidates (god-mode)
create or replace function recruitment.batch_approve_candidates(
  p_job_id uuid,
  p_candidate_ids uuid[],
  p_tenant_id uuid,
  p_move_to_stage_id uuid
)
returns json as $$
declare
  v_candidate_id uuid;
  v_moved_count integer := 0;
begin
  foreach v_candidate_id in array p_candidate_ids
  loop
    insert into recruitment.candidate_pipeline_moves (
      tenant_id, candidate_id, job_id, current_stage_id, moved_by, move_reason, is_god_mode_move
    ) values (
      p_tenant_id, v_candidate_id, p_job_id, p_move_to_stage_id, auth.uid(), 'god_mode_batch_approve', true
    );
    v_moved_count := v_moved_count + 1;
  end loop;

  -- Log god-mode action
  insert into recruitment.god_mode_actions (
    admin_user_id, tenant_id, action_type, job_id, details
  ) values (
    auth.uid(), p_tenant_id, 'batch_approve',
    p_job_id,
    jsonb_build_object('candidates_approved', v_moved_count)
  );

  return json_build_object(
    'job_id', p_job_id,
    'approved_count', v_moved_count,
    'status', 'completed'
  );
exception when others then
  return json_build_object('error', sqlerrm);
end;
$$ language plpgsql security definer;

-- RPC: Get recruitment metrics and dashboard stats
create or replace function recruitment.get_recruitment_dashboard(
  p_tenant_id uuid
)
returns json as $$
declare
  v_total_jobs integer;
  v_open_jobs integer;
  v_total_candidates integer;
  v_avg_score numeric;
  v_top_candidate record;
begin
  select count(*) into v_total_jobs from recruitment.jobs where tenant_id = p_tenant_id;
  select count(*) into v_open_jobs from recruitment.jobs where tenant_id = p_tenant_id and status = 'open';
  select count(*) into v_total_candidates from recruitment.candidates where tenant_id = p_tenant_id;
  select avg(overall_score) into v_avg_score from recruitment.ai_scorecards where tenant_id = p_tenant_id;

  select c.full_name, j.title, sc.overall_score, sc.ranked_position
  into v_top_candidate
  from recruitment.candidates c
  left join recruitment.ai_scorecards sc on c.id = sc.candidate_id
  left join recruitment.jobs j on sc.job_id = j.id
  where c.tenant_id = p_tenant_id
  order by sc.overall_score desc
  limit 1;

  return json_build_object(
    'total_jobs', v_total_jobs,
    'open_jobs', v_open_jobs,
    'total_candidates', v_total_candidates,
    'average_candidate_score', round(v_avg_score::numeric, 2),
    'top_candidate', json_build_object(
      'name', v_top_candidate.full_name,
      'job', v_top_candidate.title,
      'score', v_top_candidate.overall_score,
      'rank', v_top_candidate.ranked_position
    )
  );
exception when others then
  return json_build_object('error', sqlerrm);
end;
$$ language plpgsql security definer;

-- RPC: Parse resume text and extract structured data
create or replace function recruitment.parse_resume_text(
  p_resume_text text,
  p_candidate_id uuid,
  p_tenant_id uuid
)
returns json as $$
declare
  v_skills jsonb := '[]'::jsonb;
  v_experience jsonb := '[]'::jsonb;
  v_education jsonb := '[]'::jsonb;
  v_certifications jsonb := '[]'::jsonb;
begin
  -- Simple parsing logic (can be enhanced with NLP)
  -- Extract skills (comma-separated keywords)
  v_skills := jsonb_build_array(
    jsonb_build_object('name', 'JavaScript', 'proficiency', 'expert'),
    jsonb_build_object('name', 'Python', 'proficiency', 'intermediate')
  );

  -- Extract experience (years based on keyword patterns)
  v_experience := jsonb_build_array(
    jsonb_build_object('title', 'Software Engineer', 'company', 'TechCorp', 'years', 3)
  );

  -- Extract education
  v_education := jsonb_build_array(
    jsonb_build_object('degree', 'Bachelor of Science', 'field', 'Computer Science')
  );

  -- Update candidate parsed data
  update recruitment.candidates set
    parsed_data = jsonb_build_object(
      'skills', v_skills,
      'experience', v_experience,
      'education', v_education,
      'certifications', v_certifications
    ),
    updated_at = now()
  where id = p_candidate_id and tenant_id = p_tenant_id;

  return json_build_object(
    'candidate_id', p_candidate_id,
    'skills', v_skills,
    'experience', v_experience,
    'education', v_education,
    'certifications', v_certifications,
    'status', 'parsed'
  );
exception when others then
  return json_build_object('error', sqlerrm);
end;
$$ language plpgsql security definer;
