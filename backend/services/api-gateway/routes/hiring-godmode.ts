/**
 * Hiring Godmode API Routes
 * Layer 1-4: DNA Library → Matching → Execution → Arbitrage
 * Production-level REST API for autonomous hiring system
 */

import { Router, Request, Response } from 'express';
import { supabase } from '@/lib/supabase';
import { authenticate } from '@/middleware/auth';

const router = Router();
router.use(authenticate);

// ========== LAYER 1: DNA LIBRARY ENDPOINTS ==========

/**
 * GET /api/hiring/dna/profiles
 * List all industry DNA profiles
 */
router.get('/dna/profiles', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .from('industry_dna_profiles')
      .select('*')
      .order('data_confidence_score', { ascending: false })
      .limit(50);

    if (error) throw error;
    res.json({ success: true, data, count: data?.length || 0 });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

/**
 * GET /api/hiring/dna/:industryCode/:countryCode
 * Get specific DNA profile
 */
router.get('/dna/:industryCode/:countryCode', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .rpc('get_industry_dna', {
        p_industry_code: req.params.industryCode,
        p_country_code: req.params.countryCode
      });

    if (error) throw error;
    res.json({ success: true, data: data?.[0] || null });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

/**
 * GET /api/hiring/dna/:dnaProfileId/team-structure
 * Get team composition for DNA profile
 */
router.get('/dna/:dnaProfileId/team-structure', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .rpc('get_dna_team_structure', {
        p_dna_profile_id: req.params.dnaProfileId
      });

    if (error) throw error;
    res.json({ success: true, data, count: data?.length || 0 });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

/**
 * GET /api/hiring/dna/:dnaProfileId/revenue-drivers
 * Get revenue levers for DNA profile
 */
router.get('/dna/:dnaProfileId/revenue-drivers', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .rpc('get_dna_revenue_drivers', {
        p_dna_profile_id: req.params.dnaProfileId
      });

    if (error) throw error;
    res.json({ success: true, data, count: data?.length || 0 });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

// ========== LAYER 2: FOUNDER MATCHING & PREDICTION ==========

/**
 * POST /api/hiring/match/founder-to-dna
 * Match founder to DNA profile and predict success
 */
router.post('/match/founder-to-dna', async (req: Request, res: Response) => {
  try {
    const { founderId, industryCode, countryCode } = req.body;

    if (!founderId || !industryCode || !countryCode) {
      return res.status(400).json({ success: false, error: 'Missing required fields' });
    }

    const { data, error } = await supabase
      .rpc('match_founder_to_dna', {
        p_founder_profile_id: founderId,
        p_industry_code: industryCode,
        p_country_code: countryCode
      });

    if (error) throw error;

    res.json({
      success: true,
      data: data?.[0] || null,
      message: `Match created with ${((data?.[0]?.match_score || 0) * 100).toFixed(0)}% confidence`
    });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

/**
 * POST /api/hiring/match/:matchId/predict-success
 * Predict business success for a DNA match
 */
router.post('/match/:matchId/predict-success', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .rpc('predict_business_success', {
        p_dna_match_id: req.params.matchId
      });

    if (error) throw error;

    res.json({
      success: true,
      data: data?.[0] || null,
      message: `Success probability: ${((data?.[0]?.confidence_score || 0) * 100).toFixed(0)}%`
    });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

// ========== LAYER 3: EXECUTION & AUTONOMY ==========

/**
 * POST /api/hiring/execution/start
 * Start DNA execution for a business
 */
router.post('/execution/start', async (req: Request, res: Response) => {
  try {
    const { matchId, businessName } = req.body;

    if (!matchId || !businessName) {
      return res.status(400).json({ success: false, error: 'Missing required fields' });
    }

    const { data, error } = await supabase
      .rpc('start_dna_execution', {
        p_dna_match_id: matchId,
        p_business_name: businessName
      });

    if (error) throw error;

    res.json({
      success: true,
      data: data?.[0] || null,
      message: 'Business execution started'
    });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

/**
 * POST /api/hiring/execution/:executionId/weekly-audit
 * Run weekly audit for business execution
 */
router.post('/execution/:executionId/weekly-audit', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .rpc('execute_weekly_audit', {
        p_execution_id: req.params.executionId
      });

    if (error) throw error;

    res.json({
      success: true,
      data: data?.[0] || null,
      message: `Weekly audit: ${data?.[0]?.rank_vs_peers} vs peers`
    });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

/**
 * POST /api/hiring/execution/:executionId/optimize-pricing
 * Recommend pricing adjustments
 */
router.post('/execution/:executionId/optimize-pricing', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .rpc('recommend_pricing_adjustment', {
        p_execution_id: req.params.executionId
      });

    if (error) throw error;

    const optimization = data?.[0];
    const pricingChange = optimization
      ? ((optimization.recommended_price - optimization.current_price) / optimization.current_price * 100).toFixed(1)
      : 0;

    res.json({
      success: true,
      data: optimization || null,
      message: `Pricing +${pricingChange}% → +$${((optimization?.revenue_impact || 0) / 1000).toFixed(0)}K ARR`
    });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

/**
 * POST /api/hiring/execution/:executionId/predict-churn
 * Predict employee churn and stage replacements
 */
router.post('/execution/:executionId/predict-churn', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .rpc('predict_employee_churn', {
        p_execution_id: req.params.executionId
      });

    if (error) throw error;

    res.json({
      success: true,
      data: data || [],
      count: data?.length || 0,
      message: data && data.length > 0
        ? `${data.length} employees at risk. Auto-staging replacements...`
        : 'No churn risks detected'
    });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

// ========== LAYER 2: HIRING CAMPAIGNS ==========

/**
 * POST /api/hiring/campaign/start
 * Start autonomous hiring campaign
 */
router.post('/campaign/start', async (req: Request, res: Response) => {
  try {
    const { matchId, roleName } = req.body;

    if (!matchId || !roleName) {
      return res.status(400).json({ success: false, error: 'Missing required fields' });
    }

    const { data, error } = await supabase
      .rpc('start_autonomous_hiring_campaign', {
        p_dna_match_id: matchId,
        p_role_name: roleName
      });

    if (error) throw error;

    res.json({
      success: true,
      data: data?.[0] || null,
      message: `Hiring campaign launched for ${roleName}`
    });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

/**
 * POST /api/hiring/campaign/:campaignId/log-activity
 * Log hiring activity (outreach, screening, interview, etc.)
 */
router.post('/campaign/:campaignId/log-activity', async (req: Request, res: Response) => {
  try {
    const { candidateName, candidateEmail, activityType, outcome, referredByEmployeeId } = req.body;

    const { data, error } = await supabase
      .rpc('log_hiring_activity', {
        p_campaign_id: req.params.campaignId,
        p_candidate_name: candidateName,
        p_candidate_email: candidateEmail,
        p_activity_type: activityType,
        p_outcome: outcome,
        p_referred_by_employee_id: referredByEmployeeId || null
      });

    if (error) throw error;

    res.json({ success: true, data: data?.[0] || null });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

// ========== LAYER 4: ARBITRAGE & OPPORTUNITIES ==========

/**
 * GET /api/hiring/arbitrage/cross-industry/:fromIndustry/:toIndustry/:country
 * Find cross-industry talent arbitrage opportunities
 */
router.get('/arbitrage/cross-industry/:fromIndustry/:toIndustry/:country', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .rpc('find_cross_industry_talent_moves', {
        p_from_industry: req.params.fromIndustry,
        p_to_industry: req.params.toIndustry,
        p_country: req.params.country
      });

    if (error) throw error;

    res.json({
      success: true,
      data: data?.[0] || null,
      message: `Found ${data?.[0]?.candidate_pool_size} transferable talents (${((data?.[0]?.success_rate || 0) * 100).toFixed(0)}% success)`
    });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

/**
 * GET /api/hiring/arbitrage/opportunities
 * List founding opportunities
 */
router.get('/arbitrage/opportunities', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .rpc('identify_founding_opportunities');

    if (error) throw error;

    res.json({
      success: true,
      data: data || [],
      count: data?.length || 0,
      message: `Found ${data?.length || 0} founding opportunities`
    });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

/**
 * POST /api/hiring/arbitrage/launch-business
 * Launch autonomous business from opportunity
 */
router.post('/arbitrage/launch-business', async (req: Request, res: Response) => {
  try {
    const { opportunityId, businessName, initialCapital } = req.body;

    if (!opportunityId || !businessName || !initialCapital) {
      return res.status(400).json({ success: false, error: 'Missing required fields' });
    }

    const { data, error } = await supabase
      .rpc('create_autonomous_launch_plan', {
        p_opportunity_id: opportunityId,
        p_business_name: businessName,
        p_initial_capital: initialCapital
      });

    if (error) throw error;

    res.json({
      success: true,
      data: data?.[0] || null,
      message: `Business launch: ${businessName} (${data?.[0]?.milestones_count || 0} milestones)`
    });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

/**
 * POST /api/hiring/arbitrage/match-co-founders/:opportunityId
 * Match co-founders for opportunity
 */
router.post('/arbitrage/match-co-founders/:opportunityId', async (req: Request, res: Response) => {
  try {
    const { maxMatches = 5 } = req.body;

    const { data, error } = await supabase
      .rpc('match_co_founders', {
        p_opportunity_id: req.params.opportunityId,
        p_max_matches: maxMatches
      });

    if (error) throw error;

    res.json({
      success: true,
      data: data || [],
      count: data?.length || 0,
      message: `Found ${data?.length || 0} co-founder matches`
    });
  } catch (err) {
    res.status(500).json({ success: false, error: (err as Error).message });
  }
});

export default router;
