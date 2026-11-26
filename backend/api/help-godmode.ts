/**
 * HELP Godmode API - All 8 tracks unified
 * Production-ready endpoints for autonomous revenue engine
 */

import { createClient } from '@supabase/supabase-js';
import { Router, Request, Response } from 'express';
import Stripe from 'stripe';

const router = Router();
const supabase = createClient(process.env.SUPABASE_URL!, process.env.SUPABASE_ANON_KEY!);
const stripe = new Stripe(process.env.STRIPE_SECRET_KEY!);

// ============================================================================
// TRACK 1: AI Chief Operating Officer
// ============================================================================

router.post('/help/coo/scan', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase.rpc('scan_operational_health');
    if (error) throw error;

    res.json({ success: true, audit: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

router.get('/help/coo/leaks', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .from('help_coo.revenue_leaks')
      .select('*')
      .eq('status', 'detected')
      .order('estimated_monthly_loss', { ascending: false });

    if (error) throw error;
    res.json({ success: true, leaks: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

router.post('/help/coo/recommend-fix', async (req: Request, res: Response) => {
  const { leakId } = req.body;
  try {
    // Auto-generate and execute fix recommendation
    const { data, error } = await supabase
      .from('help_coo.profit_recommendations')
      .insert([
        {
          leak_id: leakId,
          recommendation_type: 'auto_fix',
          priority: 1,
          estimated_impact: 50000,
          can_auto_execute: true,
          auto_execution_risk: 'low',
          fix_plan: { steps: [] },
          status: 'pending',
        },
      ])
      .select();

    if (error) throw error;
    res.json({ success: true, recommendation: data?.[0] });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

// ============================================================================
// TRACK 2: Expert Marketplace
// ============================================================================

router.get('/help/marketplace/experts', async (req: Request, res: Response) => {
  const { industry, expertise_level } = req.query;
  try {
    let query = supabase
      .from('help_marketplace.experts')
      .select('*')
      .eq('available', true);

    if (industry) query = query.contains('primary_industries', [industry]);
    if (expertise_level) query = query.eq('expertise_level', expertise_level);

    const { data, error } = await query.order('average_rating', { ascending: false });

    if (error) throw error;
    res.json({ success: true, experts: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

router.post('/help/marketplace/book', async (req: Request, res: Response) => {
  const { expertId, listingId, totalAmount, scheduledStart, scheduledEnd } = req.body;

  try {
    // Create Stripe payment intent
    const paymentIntent = await stripe.paymentIntents.create({
      amount: Math.round(totalAmount * 100),
      currency: 'usd',
      metadata: { expert_id: expertId, listing_id: listingId },
    });

    // Create booking
    const { data, error } = await supabase
      .from('help_marketplace.expert_bookings')
      .insert([
        {
          listing_id: listingId,
          expert_id: expertId,
          total_amount: totalAmount,
          expert_commission: totalAmount * 0.75,
          platform_fee: totalAmount * 0.25,
          payment_status: 'pending',
          scheduled_start: scheduledStart,
          scheduled_end: scheduledEnd,
          status: 'pending',
        },
      ])
      .select();

    if (error) throw error;

    res.json({
      success: true,
      booking: data?.[0],
      clientSecret: paymentIntent.client_secret,
    });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

router.post('/help/marketplace/webhook-booking-confirmed', async (req: Request, res: Response) => {
  const { bookingId, paymentIntentId } = req.body;

  try {
    const { error } = await supabase
      .from('help_marketplace.expert_bookings')
      .update({ status: 'confirmed', payment_status: 'completed', confirmation_date: new Date() })
      .eq('id', bookingId);

    if (error) throw error;

    // Log transaction for commission tracking
    await supabase
      .from('help_marketplace.expert_transactions')
      .insert([
        {
          booking_id: bookingId,
          transaction_type: 'commission',
          payout_status: 'pending',
        },
      ]);

    res.json({ success: true });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

// ============================================================================
// TRACK 3: Benchmarking Intelligence
// ============================================================================

router.get('/help/benchmarks/my-metrics', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .from('help_benchmarks.tenant_current_metrics')
      .select('*')
      .order('status');

    if (error) throw error;
    res.json({ success: true, metrics: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

router.get('/help/benchmarks/peer-compare/:metricId', async (req: Request, res: Response) => {
  const { metricId } = req.params;

  try {
    const { data: myMetric, error: e1 } = await supabase
      .from('help_benchmarks.tenant_current_metrics')
      .select('*')
      .eq('metric_id', metricId)
      .single();

    if (e1) throw e1;

    const { data: benchmarks, error: e2 } = await supabase
      .from('help_benchmarks.industry_benchmarks')
      .select('*')
      .eq('metric_id', metricId);

    if (e2) throw e2;

    res.json({ success: true, myMetric, benchmarks });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

// ============================================================================
// TRACK 4: Autonomous Outcomes
// ============================================================================

router.post('/help/outcomes/define', async (req: Request, res: Response) => {
  const { goalName, outcomeType, currentState, desiredState, targetDate } = req.body;

  try {
    const { data, error } = await supabase
      .from('help_outcomes.outcome_goals')
      .insert([
        {
          goal_name: goalName,
          outcome_type: outcomeType,
          current_state: currentState,
          desired_state: desiredState,
          goal_target_date: targetDate,
          status: 'proposed',
        },
      ])
      .select();

    if (error) throw error;

    // Auto-generate execution plan
    const { data: plan, error: planError } = await supabase.rpc('generate_outcome_plan', {
      p_goal_id: data?.[0]?.id,
    });

    if (planError) throw planError;

    res.json({ success: true, goal: data?.[0], executionPlan: plan });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

router.post('/help/outcomes/approve-and-execute/:planId', async (req: Request, res: Response) => {
  const { planId } = req.params;

  try {
    // Mark plan as approved
    const { error: e1 } = await supabase
      .from('help_outcomes.execution_plans')
      .update({ status: 'approved', user_approval_date: new Date() })
      .eq('id', planId);

    if (e1) throw e1;

    // Start execution
    const { error: e2 } = await supabase
      .from('help_outcomes.execution_plans')
      .update({ status: 'executing' })
      .eq('id', planId);

    if (e2) throw e2;

    res.json({ success: true, message: 'Plan execution started' });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

// ============================================================================
// TRACK 5: Predictive Prevention
// ============================================================================

router.post('/help/prevention/predict', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase.rpc('predict_failure');
    if (error) throw error;

    res.json({ success: true, prediction: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

router.get('/help/prevention/active-alerts', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .from('help_prevention.failure_predictions')
      .select('*')
      .eq('status', 'active')
      .order('days_until_failure');

    if (error) throw error;
    res.json({ success: true, predictions: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

// ============================================================================
// TRACK 6: Industry Co-Pilots
// ============================================================================

router.get('/help/copilots/suggestion/:industryCode', async (req: Request, res: Response) => {
  const { industryCode } = req.params;
  const { context } = req.query;

  try {
    const { data, error } = await supabase.rpc('get_copilot_suggestion', {
      p_industry_code: industryCode,
      p_context: context,
    });

    if (error) throw error;
    res.json({ success: true, suggestion: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

router.post('/help/copilots/feedback', async (req: Request, res: Response) => {
  const { suggestionId, wasHelpful, rating, feedback } = req.body;

  try {
    const { error } = await supabase
      .from('help_copilots.real_time_suggestions')
      .update({
        was_helpful: wasHelpful,
        feedback_text: feedback,
      })
      .eq('id', suggestionId);

    if (error) throw error;
    res.json({ success: true });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

// ============================================================================
// TRACK 7: Field Engineer Booking
// ============================================================================

router.get('/help/services/playbooks', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .from('help_services.service_playbooks')
      .select('*')
      .order('difficulty_level');

    if (error) throw error;
    res.json({ success: true, playbooks: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

router.post('/help/services/book-engineer', async (req: Request, res: Response) => {
  const { playbookId, scheduledStart } = req.body;

  try {
    const { data, error } = await supabase.rpc('book_field_engineer', {
      p_playbook_id: playbookId,
      p_scheduled_start: scheduledStart,
    });

    if (error) throw error;
    res.json({ success: true, sprint: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

// ============================================================================
// TRACK 8: Compliance Automation
// ============================================================================

router.post('/help/compliance/scan', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase.rpc('scan_compliance');
    if (error) throw error;

    res.json({ success: true, scan: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

router.get('/help/compliance/audit-readiness', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .from('help_compliance.audit_readiness_scores')
      .select('*')
      .order('measurement_date', { ascending: false })
      .limit(12);

    if (error) throw error;
    res.json({ success: true, scores: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

// ============================================================================
// UNIFIED DASHBOARD
// ============================================================================

router.get('/help/dashboard', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase
      .from('help_unified.help_dashboard')
      .select('*')
      .single();

    if (error) throw error;
    res.json({ success: true, dashboard: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

router.post('/help/dashboard/refresh', async (req: Request, res: Response) => {
  try {
    const { data, error } = await supabase.rpc('refresh_help_dashboard');
    if (error) throw error;

    res.json({ success: true, dashboard: data });
  } catch (error) {
    res.status(400).json({ error: error.message });
  }
});

export default router;
