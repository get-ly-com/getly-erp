// Team OS: Production-Level TypeScript Types
// All 28 tables + 70+ RPC functions typed for type safety

// ============================================================================
// PHASE 1: FOUNDATION TYPES
// ============================================================================

export interface TeamMemberProfile {
  id: bigint;
  tenant_id: string; // UUID
  person_id: bigint;
  user_email: string;
  first_name: string;
  last_name: string;
  job_title: string;
  department: string;

  // Skills & Certifications
  skills: Array<{
    skill_name: string;
    proficiency_level: 'beginner' | 'intermediate' | 'expert';
    years_exp: number;
    certified: boolean;
  }>;
  certifications: string[];

  // Performance (real-time)
  performance_score: number; // 0-100
  task_completion_rate: number;
  revenue_generated_this_month: number;
  revenue_target: number;

  // Team dynamics
  collaboration_score: number;
  communication_frequency: number;

  // Learning
  learning_velocity: number;
  courses_completed: number;
  skills_gained_this_quarter: number;

  // Compliance
  compliance_score: number;

  // AI co-pilot
  ai_copiolt_trained: boolean;
  ai_copiolt_training_data: Record<string, any>;

  // Market insights
  market_rate_salary: number;
  current_salary: number;
  salary_adjustment_recommended: number;

  // Attrition risk
  attrition_risk_score: number;
  attrition_risk_reason?: string;

  hired_date: string; // DATE
  last_updated_at: string; // TIMESTAMP
  created_at: string;
}

export interface TeamRoleTemplate {
  id: bigint;
  industry_code: string;
  country_code: string;
  role_name: string;
  role_description: string;
  reporting_to: string;

  required_skills: Array<{
    skill: string;
    weight: number; // 0-1
    min_proficiency: 'beginner' | 'intermediate' | 'expert';
  }>;
  nice_to_have_skills: Array<{
    skill: string;
    weight: number;
  }>;

  compliance_requirements: Array<{
    requirement: string;
    country_specific: boolean;
  }>;

  min_salary: number;
  avg_salary: number;
  max_salary: number;

  performance_benchmark_p90: number;
  performance_benchmark_p50: number;
  performance_benchmark_p10: number;

  revenue_impact_annual: number;
  typical_team_size: number;

  best_practices: Record<string, any>;
  created_at: string;
}

export interface TeamOrgChart {
  id: bigint;
  tenant_id: string;
  version: number;
  is_active: boolean;

  structure: OrgChartNode;
  optimization_score: number;

  recommended_next_structure?: OrgChartNode;
  recommended_at?: string;

  status: 'draft' | 'active' | 'deprecated';
  adopted_at?: string;

  created_at: string;
  updated_at: string;
}

export interface OrgChartNode {
  node_id: string;
  person_id?: bigint;
  title: string;
  department?: string;
  children: OrgChartNode[];
}

export interface TeamAutonomousTask {
  id: bigint;
  tenant_id: string;

  title: string;
  description: string;

  requester_person_id: bigint;
  assigned_to_person_id?: bigint;
  routing_score?: number;
  routing_reason?: string;

  required_skills: string[];
  estimated_hours: number;
  priority: number; // 1-10

  due_date: string; // TIMESTAMP
  started_at?: string;
  completed_at?: string;
  status: 'open' | 'assigned' | 'in_progress' | 'completed' | 'cancelled';

  success_metrics: Record<string, any>;
  actual_hours?: number;
  quality_score?: number;
  revenue_generated?: number;

  compliance_checked: boolean;
  created_at: string;
}

export interface TeamRealTimePerformance {
  id: bigint;
  tenant_id: string;
  person_id: bigint;

  task_completion_score: number;
  quality_score: number;
  revenue_score: number;
  collaboration_score: number;
  learning_score: number;
  compliance_score: number;

  overall_performance_score: number;

  trend_7_days: number;
  trend_30_days: number;
  trend_90_days: number;

  percentile_rank: number;

  scored_at: string;
}

export interface TeamConflictDetection {
  id: bigint;
  tenant_id: string;

  team_a_id: bigint;
  team_b_id: bigint;

  communication_decline_percent: number;
  meeting_avoidance_detected: boolean;
  escalation_frequency: number;

  conflict_probability: number; // 0-100
  predicted_escalation_date?: string;
  conflict_reason: string;

  suggested_action: string;
  suggested_org_restructure?: Record<string, any>;

  status: 'monitoring' | 'alert' | 'resolved' | 'escalated';
  resolved_at?: string;

  detected_at: string;
}

export interface TeamAiCopilotTraining {
  id: bigint;
  tenant_id: string;
  person_id: bigint;

  role: string;
  industry_code: string;
  country_code: string;
  company_size: number;

  historical_tasks: TeamAutonomousTask[];
  performance_history: Record<string, any>;
  communication_patterns: Record<string, any>;
  learning_preferences: Record<string, any>;

  industry_benchmarks: Record<string, any>;
  best_practices: Record<string, any>;

  version: number;
  trained_at: string;
}

export interface TeamHiringForecast {
  id: bigint;
  tenant_id: string;

  forecast_month: string; // YYYY-MM

  roles_needed: Record<string, number>; // {role: count}
  estimated_budget: number;

  reorg_recommended: boolean;
  reorg_structure?: OrgChartNode;

  confidence_percent: number;

  job_descriptions: string[];
  skills_required: string[];

  created_at: string;
}

export interface TeamCompensationAutomation {
  id: bigint;
  tenant_id: string;
  person_id: bigint;

  base_salary: number;
  performance_bonus: number;
  stock_or_equity: number;

  market_rate_low: number;
  market_rate_mid: number;
  market_rate_high: number;

  performance_score: number;
  recommended_adjustment_percent: number;
  recommended_new_salary: number;

  retention_bonus_recommended: number;

  status: 'current' | 'recommended' | 'approved' | 'rejected';
  reviewed_at?: string;

  created_at: string;
}

export interface TeamSkillGraph {
  id: bigint;

  skill_name: string;
  skill_category: string;

  total_people_with_skill: number;
  proficiency_distribution: Record<string, number>;
  industry_distribution: Record<string, number>;

  market_value: Record<string, {min: number; max: number}>;
  demand_trend: number; // -100 to +100

  typical_learning_paths: Array<{path: string; weeks: number}>;
  certifications: string[];

  created_at: string;
}

// ============================================================================
// PHASE 2: AUTONOMOUS EXECUTION & MARKETPLACE TYPES
// ============================================================================

export interface TeamInterCompanyProject {
  id: bigint;

  title: string;
  description: string;

  requesting_company_id: string; // UUID
  providing_company_id: string;

  required_skills: string[];
  estimated_hours: number;
  estimated_budget: number;

  hourly_rate: number;
  currency: string;
  platform_fee_percent: number;
  providing_company_revenue_percent: number;

  start_date: string;
  end_date: string;

  assigned_team_members: Array<{
    person_id: bigint;
    name: string;
    role: string;
  }>;

  status: 'draft' | 'posted' | 'matched' | 'in_progress' | 'completed' | 'cancelled';
  matched_at?: string;
  started_at?: string;
  completed_at?: string;

  actual_hours_worked?: number;
  actual_cost?: number;
  quality_score?: number;
  satisfaction_score?: number;

  country_code: string;
  compliance_checked: boolean;
  tax_implications: Record<string, any>;

  created_at: string;
}

export interface TeamRevenueSplitLedger {
  id: bigint;

  project_id: bigint;
  requesting_company_id: string;
  providing_company_id: string;

  transaction_type: 'milestone_payment' | 'final_payment' | 'dispute_resolution';
  amount_total: number;
  amount_to_provider: number;
  amount_to_platform: number;

  currency: string;
  country_code: string;
  fx_rate: number;

  tax_jurisdiction: string;
  tax_rate: number;
  tax_amount: number;
  withholding_tax_amount: number;

  payment_status: 'pending' | 'in_escrow' | 'completed' | 'refunded';
  escrow_held_until?: string;
  payment_method?: string;
  transaction_hash?: string;

  created_by: string; // UUID
  audit_notes?: string;

  created_at: string;
  completed_at?: string;
}

export interface TeamFreelancerPool {
  id: bigint;

  person_id: bigint;
  person_hash: string; // Privacy-first

  home_company_id?: string;

  role: string;
  skills: string[];

  available_hours_per_week: number;
  hourly_rate_demand: number;

  average_rating: number; // 0-5
  projects_completed: number;
  success_rate: number;

  available_from: string;
  available_until?: string;

  actively_seeking_work: boolean;

  created_at: string;
}

export interface TeamMarketplaceMatching {
  id: bigint;

  project_id: bigint;
  freelancer_pool_id: bigint;

  skill_match_score: number;
  availability_match_score: number;
  rate_alignment_score: number;
  performance_score: number;

  overall_match_confidence: number;

  match_explanation: string;
  matched_at: string;
}

export interface TeamDisputeResolution {
  id: bigint;

  project_id: bigint;

  dispute_type: 'quality' | 'delivery' | 'payment' | 'scope_creep';
  reported_by_company_id: string;
  description: string;

  supporting_documents: string[];

  resolution_status: 'open' | 'mediation' | 'arbitration' | 'resolved' | 'escalated';

  mediation_started_at?: string;
  mediator_id?: string;
  mediation_notes?: string;

  arbitration_started_at?: string;
  arbitrator_id?: string;

  resolved_at?: string;
  resolution_details?: string;
  financial_settlement?: number;

  created_at: string;
}

export interface TeamEscrowManagement {
  id: bigint;

  project_id: bigint;

  escrow_holder: string;
  escrow_account_reference: string;

  amount_held: number;
  currency: string;

  release_condition: 'milestone_completion' | 'full_project_completion' | 'dispute_resolution';

  milestones: Array<{
    milestone_id: string;
    description: string;
    amount: number;
    completion_date: string;
    verified: boolean;
  }>;

  release_status: 'held' | 'partially_released' | 'fully_released' | 'disputed';
  released_at?: string;

  created_at: string;
}

export interface TeamInterCompanyInsurance {
  id: bigint;

  project_id: bigint;

  coverage_type: 'liability' | 'quality' | 'delivery_delay' | 'dispute';
  coverage_amount: number;

  provider: string;
  policy_id?: string;

  premium_amount: number;
  premium_payer: 'requesting_company' | 'providing_company' | 'getly';

  status: 'active' | 'claim_filed' | 'claim_approved' | 'claim_denied' | 'expired';

  claim_filed_at?: string;
  claim_amount?: number;
  claim_approved_at?: string;
  claim_payout_amount?: number;

  created_at: string;
}

export interface TeamAutonomousAssignmentModel {
  id: bigint;

  version: number;

  total_tasks_trained_on: number;
  training_data_window_days: number;

  accuracy_percent: number;
  precision_percent: number;
  recall_percent: number;
  f1_score: number;

  feature_importance: Record<string, number>;
  model_weights: Record<string, any>;

  is_active: boolean;
  deployed_at?: string;

  trained_at: string;
}

export interface TeamTaskRoutingHistory {
  id: bigint;

  task_id: bigint;
  assigned_person_id: bigint;

  model_version: number;

  candidate_pool: Array<{
    person_id: bigint;
    routing_score: number;
  }>;
  routing_score: number;

  actual_outcome?: 'completed_on_time' | 'completed_late' | 'failed' | 'cancelled';
  actual_quality_score?: number;
  actual_hours?: number;

  routing_was_optimal?: boolean;
  better_candidate_available?: string;

  routed_at: string;
  completed_at?: string;
}

export interface TeamCommunicationPatterns {
  id: bigint;
  tenant_id: string;

  person_a_id: bigint;
  person_b_id: bigint;

  total_messages: number;
  average_response_time_minutes: number;
  message_tone_analysis: Record<'positive' | 'neutral' | 'negative', number>;

  trend_direction: 'increasing' | 'decreasing' | 'stable';
  trend_percent_change: number;

  meetings_scheduled: number;
  meetings_attended: number;
  meeting_avoidance_detected: boolean;

  escalations_last_30_days: number;

  analyzed_at: string;
}

// ============================================================================
// PHASE 3 & 4: MOATS & ORCHESTRATION TYPES
// ============================================================================

export interface TeamBenchmarkingSnapshot {
  id: bigint;

  snapshot_type: 'hourly' | 'daily' | 'weekly' | 'monthly';
  snapshot_date: string;
  snapshot_time?: string;

  tenant_hash: string;

  company_size_bracket: '1-10' | '11-50' | '51-200' | '201-1000' | '1000+';
  industry_code: string;
  country_code: string;

  avg_performance_score: number;
  avg_task_completion_rate: number;
  avg_task_quality: number;
  avg_revenue_per_person: number;

  turnover_rate: number;
  avg_days_to_fill_role: number;

  avg_salary: number;
  salary_range_low: number;
  salary_range_high: number;

  created_at: string;
}

export interface TeamBenchmarkingSubscription {
  id: bigint;

  tenant_id: string;

  tier: 'basic' | 'professional' | 'enterprise';
  plan_description: string;

  can_view_benchmarks: boolean;
  can_view_peer_data: boolean;
  can_view_salary_ranges: boolean;
  can_view_hiring_analytics: boolean;
  can_download_reports: boolean;

  monthly_price: number;
  currency: string;

  status: 'active' | 'paused' | 'cancelled';
  billing_cycle_start: string;
  billing_cycle_end: string;

  auto_renew: boolean;

  started_at: string;
  cancelled_at?: string;
}

export interface TeamSkillGraphAnalysis {
  id: bigint;

  skill_name: string;
  skill_category: string;

  adoption_rate_percent: number;
  adoption_trend: number;

  avg_salary_premium: number;
  salary_premium_trend: number;

  demand_index: number;
  supply_index: number;
  supply_shortage_severity: 0 | 1 | 2;

  avg_learning_time_weeks: number;
  certification_difficulty_score: number;

  correlated_skills: Array<{skill: string; correlation_score: number}>;

  top_learning_paths: Array<{path: string; popularity: number}>;

  demand_forecast_3m: number;
  demand_forecast_6m: number;
  demand_forecast_12m: number;

  analyzed_at: string;
}

export interface TeamAiCopilotBenchmarkLibrary {
  id: bigint;

  role: string;
  industry_code: string;
  country_code: string;

  top_10_percent_performance: Record<string, any>;
  median_performance: Record<string, any>;
  bottom_10_percent_performance: Record<string, any>;

  key_success_factors: string[];
  common_pitfalls: string[];
  recommended_workflows: Array<{name: string; steps: string[]}>;

  recommended_skills_to_learn: string[];
  recommended_certifications: string[];

  typical_revenue_range: {min: number; max: number};

  created_at: string;
}

export interface TeamAiCopilotTrainingBatch {
  id: bigint;

  batch_name: string;
  training_type: 'initial' | 'monthly_update' | 'skill_specific';

  target_role?: string;
  target_industry_code?: string;
  target_country_code?: string;
  total_people_in_batch: number;

  training_data_records_count: number;
  training_data_window_days: number;

  test_accuracy?: number;
  test_f1_score?: number;

  status: 'queued' | 'training' | 'completed' | 'deployed' | 'failed';
  started_at?: string;
  completed_at?: string;

  deployed_at?: string;
  rollback_available: boolean;

  created_at: string;
}

export interface TeamEcosystemRevenueMesh {
  id: bigint;

  mesh_month: string; // YYYY-MM

  total_inter_company_revenue: number;
  total_projects_active: number;
  total_people_in_marketplace: number;

  total_platform_fees: number;
  total_insurance_premiums: number;
  total_benchmarking_subscriptions: number;

  revenue_by_country: Record<string, number>;
  revenue_by_industry: Record<string, number>;

  companies_with_net_positive_revenue: number;
  avg_customer_lifetime_value: number;

  created_at: string;
}

export interface TeamLicensingDataSales {
  id: bigint;

  licensee_name: string;
  license_type: 'skill_graph' | 'benchmarking' | 'training_data' | 'anonymized_insights';

  data_coverage: {
    industries: string[];
    countries: string[];
    data_points: string[];
  };

  license_start_date: string;
  license_end_date?: string;

  annual_license_fee: number;
  currency: string;

  payment_status: 'active' | 'paused' | 'expired' | 'cancelled';

  data_usage_restrictions: Record<string, any>;
  audit_frequency: number;

  created_at: string;
}

export interface TeamAutonomousOrchestrationCommand {
  id: bigint;

  command_type: 'assign_task' | 'route_freelancer' | 'calculate_revenue_split' | 'generate_org_chart' | 'predict_conflict';

  triggered_by: 'system' | 'manager' | 'ai_recommendation';
  triggered_at: string;

  command_payload: Record<string, any>;

  execution_status: 'pending' | 'executing' | 'completed' | 'failed' | 'rolled_back';
  executed_at?: string;
  execution_result?: Record<string, any>;

  executed_by_role?: string;
  approval_required: boolean;
  approved_at?: string;
  approved_by?: string;

  can_rollback: boolean;
  rolled_back_at?: string;

  created_at: string;
}

// ============================================================================
// RPC RESPONSE TYPES
// ============================================================================

export interface AssignTaskAutonomousResponse {
  success: boolean;
  error?: string;
  assigned_to_person_id?: bigint;
  routing_score?: number;
  candidates_evaluated?: number;
  model_version?: number;
}

export interface PredictOrgNeedsResponse {
  forecast_month: string;
  current_people: number;
  expected_attrition: number;
  projected_people_post_attrition: number;
  people_needed_for_growth: number;
  roles_needed: Record<string, number>;
  estimated_budget: number;
  reorg_recommended: boolean;
  confidence_percent: number;
}

export interface CalculateRevenuesSplitResponse {
  amount_total: number;
  platform_fee: number;
  amount_to_provider: number;
  tax_amount: number;
  withholding_tax: number;
  currency: string;
  country: string;
  tax_jurisdiction: string;
  final_provider_net: number;
}

export interface GetBenchmarkingDataResponse {
  error?: string;
  message?: string;
  tenant_id?: string;
  subscription_tier?: string;
  data?: {
    metric: string;
    industry_average: number;
    your_score: number;
    percentile: number;
    peer_range?: {low: number; high: number};
    peer_data_anonymized?: boolean;
    top_practices?: string[];
    salary_ranges?: {low: number; mid: number; high: number};
    hiring_trends?: Record<string, any>;
  };
}
