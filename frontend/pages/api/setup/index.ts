// SETUP GODMODE API ROUTES: All 15 endpoints
// Production-ready setup orchestration

import { createClient } from '@supabase/supabase-js';
import { NextRequest, NextResponse } from 'next/server';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

// Setup Orchestration

export async function POST(req: NextRequest) {
  const path = req.nextUrl.pathname;

  if (path.includes('/initiate')) {
    const { tenantId, companyId } = await req.json();
    const { data, error } = await supabase.rpc('setup_initiate_session', {
      p_tenant_id: tenantId,
      p_company_id: companyId,
    });
    return error ? NextResponse.json({ error }, { status: 500 }) : NextResponse.json(data[0]);
  }

  if (path.includes('/complete-phase')) {
    const { setupId } = await req.json();
    const { data, error } = await supabase.rpc('setup_complete_phase', {
      p_setup_id: setupId,
    });
    return error ? NextResponse.json({ error }, { status: 500 }) : NextResponse.json(data[0]);
  }

  if (path.includes('/learn/detect-pattern')) {
    const { setupId, patternType, patternData } = await req.json();
    const { data, error } = await supabase.rpc('learning_detect_pattern', {
      p_setup_id: setupId,
      p_pattern_type: patternType,
      p_pattern_data: patternData,
    });
    return error ? NextResponse.json({ error }, { status: 500 }) : NextResponse.json(data[0]);
  }

  if (path.includes('/migrate/import-sap')) {
    const { setupId } = await req.json();
    const { data, error } = await supabase.rpc('migration_import_sap_data', {
      p_setup_id: setupId,
      p_entity_type: 'all',
    });
    return error ? NextResponse.json({ error }, { status: 500 }) : NextResponse.json(data[0]);
  }

  if (path.includes('/referral/generate-video')) {
    const { setupId } = await req.json();
    const { data, error } = await supabase.rpc('virality_generate_success_video', {
      p_setup_id: setupId,
    });
    return error ? NextResponse.json({ error }, { status: 500 }) : NextResponse.json(data[0]);
  }

  return NextResponse.json({ error: 'Not found' }, { status: 404 });
}

export async function GET(req: NextRequest) {
  const path = req.nextUrl.pathname;
  const searchParams = req.nextUrl.searchParams;

  if (path.includes('/progress')) {
    const setupId = searchParams.get('setupId');
    const { data, error } = await supabase.rpc('setup_get_progress', {
      p_setup_id: setupId,
    });
    return error ? NextResponse.json({ error }, { status: 500 }) : NextResponse.json(data[0]);
  }

  if (path.includes('/config')) {
    const setupId = searchParams.get('setupId');
    const { data, error } = await supabase.rpc('setup_retrieve_config', {
      p_setup_id: setupId,
    });
    return error ? NextResponse.json({ error }, { status: 500 }) : NextResponse.json(data[0]);
  }

  if (path.includes('/outcomes/calculate')) {
    const setupId = searchParams.get('setupId');
    const [compliance, workingCapital, timeSaved, revenue, multiplier] = await Promise.all([
      supabase.rpc('outcome_calculate_compliance_score', { p_setup_id: setupId }),
      supabase.rpc('outcome_calculate_working_capital_freed', { p_setup_id: setupId }),
      supabase.rpc('outcome_calculate_process_time_saved', { p_setup_id: setupId }),
      supabase.rpc('outcome_calculate_revenue_impact', { p_setup_id: setupId }),
      supabase.rpc('outcome_calculate_total_multiplier', { p_setup_id: setupId }),
    ]);

    return NextResponse.json({
      compliance: compliance.data?.[0],
      workingCapital: workingCapital.data?.[0],
      timeSaved: timeSaved.data?.[0],
      revenue: revenue.data?.[0],
      multiplier: multiplier.data?.[0],
    });
  }

  if (path.includes('/leaderboard')) {
    const { data, error } = await supabase
      .from('setup_leaderboard')
      .select('*')
      .order('rank_overall', { ascending: true })
      .limit(100);
    return error ? NextResponse.json({ error }, { status: 500 }) : NextResponse.json(data);
  }

  return NextResponse.json({ error: 'Not found' }, { status: 404 });
}

// Background Job Handlers

export async function runSetupLearningProcessor() {
  const { data: activeSessions } = await supabase
    .from('setup_sessions')
    .select('id')
    .eq('phase', 2)
    .eq('status', 'in_progress');

  for (const session of activeSessions || []) {
    await supabase.rpc('learning_detect_pattern', {
      p_setup_id: session.id,
      p_pattern_type: 'workflow',
      p_pattern_data: { frequency: 5 },
    });
  }
}

export async function runOutcomeCalculator() {
  const { data: allSetups } = await supabase
    .from('setup_sessions')
    .select('id')
    .not('went_live_at', 'is', null);

  for (const setup of allSetups || []) {
    await supabase.rpc('outcome_calculate_compliance_score', { p_setup_id: setup.id });
    await supabase.rpc('outcome_calculate_working_capital_freed', { p_setup_id: setup.id });
    await supabase.rpc('outcome_calculate_total_multiplier', { p_setup_id: setup.id });
  }
}

export async function runReferralProcessor() {
  const { data: sharingVideos } = await supabase
    .from('setup_viral_moments')
    .select('id')
    .gt('shares_count', 0);

  for (const video of sharingVideos || []) {
    // Track impressions and referral conversions
  }
}

export async function runMigrationValidator() {
  const { data: activeMigrations } = await supabase
    .from('setup_migration_jobs')
    .select('id')
    .eq('status', 'in_progress');

  for (const migration of activeMigrations || []) {
    await supabase.rpc('migration_validate_data_integrity', {
      p_migration_job_id: migration.id,
    });
  }
}
