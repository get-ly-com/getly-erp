// Morning Godmode Orchestrator - Master controller for all 4 phases
// PRODUCTION-LEVEL API endpoints

import { createClient } from '@supabase/supabase-js';
import { Response } from 'express';
import { z } from 'zod';

const supabase = createClient(process.env.SUPABASE_URL!, process.env.SUPABASE_SERVICE_ROLE_KEY!);

// ============================================================================
// PHASE 1: MARKET OMNISCIENCE ENGINE ENDPOINTS
// ============================================================================

export const Phase1_AggregateMarketSignals = async (req: any, res: Response) => {
  try {
    const tenantId = req.user.tenant_id;

    // Call RPC
    const { data, error } = await supabase.rpc('rpc_aggregate_market_signals', {}, {
      headers: { 'x-tenant-id': tenantId }
    });

    if (error) throw error;

    res.json({
      success: true,
      phase: 1,
      data: data?.[0],
      timestamp: new Date().toISOString(),
    });
  } catch (error: any) {
    res.status(500).json({ error: error.message });
  }
};

// ============================================================================

export const Phase1_DetectCompetitorMoves = async (req: any, res: Response) => {
  try {
    const tenantId = req.user.tenant_id;

    const { data, error } = await supabase.rpc('rpc_detect_competitor_moves', {}, {
      headers: { 'x-tenant-id': tenantId }
    });

    if (error) throw error;

    // Auto-stage responses for high-confidence moves
    const autoStagedMoves = data?.filter((move: any) => move.time_to_respond_minutes < 60);

    res.json({
      success: true,
      phase: 1,
      detected_moves: data?.length || 0,
      auto_staged: autoStagedMoves?.length || 0,
      moves: data,
      urgent_actions: autoStagedMoves,
    });
  } catch (error: any) {
    res.status(500).json({ error: error.message });
  }
};

// ============================================================================

export const Phase1_StageDemandForecasts = async (req: any, res: Response) => {
  try {
    const tenantId = req.user.tenant_id;

    const { data, error } = await supabase.rpc('rpc_stage_demand_forecast_actions', {}, {
      headers: { 'x-tenant-id': tenantId }
    });

    if (error) throw error;

    const forecasts = data || [];
    const totalUnits = forecasts.reduce((sum: number, f: any) => sum + (f.pre_position_units || 0), 0);
    const totalExpectedRevenue = forecasts.reduce((sum: number, f: any) => sum + (f.expected_revenue || 0), 0);

    res.json({
      success: true,
      phase: 1,
      forecasts_staged: forecasts.length,
      total_units_to_preposition: totalUnits,
      total_expected_revenue: totalExpectedRevenue,
      details: forecasts,
    });
  } catch (error: any) {
    res.status(500).json({ error: error.message });
  }
};

// ============================================================================
// PHASE 2: AUTONOMOUS REVENUE MATCHING ENDPOINTS
// ============================================================================

export const Phase2_FindBuyerSellerMatches = async (req: any, res: Response) => {
  try {
    const tenantId = req.user.tenant_id;

    const { data, error } = await supabase.rpc('rpc_find_buyer_seller_matches', {}, {
      headers: { 'x-tenant-id': tenantId }
    });

    if (error) throw error;

    const matches = data || [];
    const totalCommission = matches.reduce((sum: number, m: any) => sum + (m.estimated_commission || 0), 0);

    res.json({
      success: true,
      phase: 2,
      matches_found: matches.length,
      total_brokerage_opportunity: totalCommission,
      average_match_score: (matches.reduce((sum: number, m: any) => sum + (m.match_score || 0), 0) / Math.max(matches.length, 1)),
      matches: matches,
    });
  } catch (error: any) {
    res.status(500).json({ error: error.message });
  }
};

// ============================================================================

export const Phase2_StageMatchingExecution = async (req: any, res: Response) => {
  try {
    const { matchingId } = req.body as { matchingId: number };
    const tenantId = req.user.tenant_id;

    if (!matchingId) {
      return res.status(400).json({ error: 'matchingId required' });
    }

    const { data, error } = await supabase.rpc('rpc_stage_matching_execution', {
      p_matching_id: matchingId
    }, {
      headers: { 'x-tenant-id': tenantId }
    });

    if (error) throw error;

    res.json({
      success: true,
      phase: 2,
      matching_id: matchingId,
      execution_queued: data?.[0]?.execution_queued,
      contract_generated: data?.[0]?.contract_generated,
      total_steps: data?.[0]?.total_steps,
      message: 'Matching execution staged and queued for 6-step orchestration',
    });
  } catch (error: any) {
    res.status(500).json({ error: error.message });
  }
};

// ============================================================================

export const Phase2_BrokerageRevenueSummary = async (req: any, res: Response) => {
  try {
    const tenantId = req.user.tenant_id;

    const { data, error } = await supabase.rpc('rpc_brokerage_revenue_summary', {}, {
      headers: { 'x-tenant-id': tenantId }
    });

    if (error) throw error;

    const summary = data?.[0] || {};

    res.json({
      success: true,
      phase: 2,
      overnight_deals: summary.overnight_deals || 0,
      total_brokerage_revenue: summary.total_brokerage_revenue || 0,
      buyer_total_savings: summary.buyer_savings_total || 0,
      seller_new_revenue: summary.seller_new_revenue || 0,
      message: `${summary.overnight_deals} autonomous deals brokered, $${summary.total_brokerage_revenue.toLocaleString()} revenue earned`,
    });
  } catch (error: any) {
    res.status(500).json({ error: error.message });
  }
};

// ============================================================================
// PHASE 3: DYNAMIC PRICING & COMPLIANCE ENDPOINTS
// ============================================================================

export const Phase3_ApplyDynamicPricing = async (req: any, res: Response) => {
  try {
    const tenantId = req.user.tenant_id;

    const { data, error } = await supabase.rpc('rpc_apply_dynamic_pricing', {}, {
      headers: { 'x-tenant-id': tenantId }
    });

    if (error) throw error;

    const result = data?.[0] || {};

    res.json({
      success: true,
      phase: 3,
      skus_repriced: result.skus_repriced || 0,
      total_price_adjustments: result.total_price_adjustments || 0,
      expected_revenue_lift: result.expected_revenue_lift || 0,
      next_repricing_in_minutes: result.reprice_window_minutes || 240,
      message: `${result.skus_repriced} SKUs repriced, +$${result.expected_revenue_lift.toLocaleString()} expected daily revenue`,
    });
  } catch (error: any) {
    res.status(500).json({ error: error.message });
  }
};

// ============================================================================

export const Phase3_DetectTaxArbitrage = async (req: any, res: Response) => {
  try {
    const tenantId = req.user.tenant_id;

    const { data, error } = await supabase.rpc('rpc_detect_tax_arbitrage_opportunities', {}, {
      headers: { 'x-tenant-id': tenantId }
    });

    if (error) throw error;

    const opportunities = data || [];
    const totalSavings = opportunities.reduce((sum: number, o: any) => sum + (o.estimated_tax_savings || 0), 0);

    res.json({
      success: true,
      phase: 3,
      opportunities_found: opportunities.length,
      total_tax_savings_opportunity: totalSavings,
      opportunities: opportunities,
    });
  } catch (error: any) {
    res.status(500).json({ error: error.message });
  }
};

// ============================================================================

export const Phase3_StageTaxFilings = async (req: any, res: Response) => {
  try {
    const tenantId = req.user.tenant_id;

    const { data, error } = await supabase.rpc('rpc_stage_tax_filings', {}, {
      headers: { 'x-tenant-id': tenantId }
    });

    if (error) throw error;

    const result = data?.[0] || {};

    res.json({
      success: true,
      phase: 3,
      filings_staged: result.filings_staged || 0,
      total_tax_savings: result.total_tax_savings || 0,
      message: `${result.filings_staged} tax filings staged for submission, $${result.total_tax_savings.toLocaleString()} savings captured`,
    });
  } catch (error: any) {
    res.status(500).json({ error: error.message });
  }
};

// ============================================================================
// PHASE 4: NETWORK EFFECTS ENDPOINTS
// ============================================================================

export const Phase4_PeerBenchmarking = async (req: any, res: Response) => {
  try {
    const tenantId = req.user.tenant_id;

    const { data, error } = await supabase.rpc('rpc_peer_benchmarking_comparison', {}, {
      headers: { 'x-tenant-id': tenantId }
    });

    if (error) throw error;

    const benchmarks = data || [];

    res.json({
      success: true,
      phase: 4,
      metrics_compared: benchmarks.length,
      benchmarks: benchmarks,
      message: `Your company benchmarked against ${benchmarks.length} peer metrics`,
    });
  } catch (error: any) {
    res.status(500).json({ error: error.message });
  }
};

// ============================================================================
// MASTER ENDPOINT: Complete Morning Godmode Summary
// ============================================================================

export const MorningGodmodeSummary = async (req: any, res: Response) => {
  try {
    const tenantId = req.user.tenant_id;

    // Execute all 4 phases in parallel
    const [
      phase1Signals,
      phase1Competitors,
      phase2Matches,
      phase2Brokerage,
      phase3Pricing,
      phase3TaxArb,
      phase4Benchmarks,
      godmodeSummary
    ] = await Promise.all([
      supabase.rpc('rpc_aggregate_market_signals', {}, { headers: { 'x-tenant-id': tenantId } }),
      supabase.rpc('rpc_detect_competitor_moves', {}, { headers: { 'x-tenant-id': tenantId } }),
      supabase.rpc('rpc_find_buyer_seller_matches', {}, { headers: { 'x-tenant-id': tenantId } }),
      supabase.rpc('rpc_brokerage_revenue_summary', {}, { headers: { 'x-tenant-id': tenantId } }),
      supabase.rpc('rpc_apply_dynamic_pricing', {}, { headers: { 'x-tenant-id': tenantId } }),
      supabase.rpc('rpc_detect_tax_arbitrage_opportunities', {}, { headers: { 'x-tenant-id': tenantId } }),
      supabase.rpc('rpc_peer_benchmarking_comparison', {}, { headers: { 'x-tenant-id': tenantId } }),
      supabase.rpc('rpc_morning_godmode_summary', {}, { headers: { 'x-tenant-id': tenantId } })
    ]);

    const errors = [
      phase1Signals.error,
      phase1Competitors.error,
      phase2Matches.error,
      phase2Brokerage.error,
      phase3Pricing.error,
      phase3TaxArb.error,
      phase4Benchmarks.error,
      godmodeSummary.error
    ].filter(Boolean);

    if (errors.length > 0) {
      throw new Error(`RPC errors: ${errors.map((e: any) => e?.message).join(', ')}`);
    }

    const phase1Data = phase1Signals.data?.[0];
    const competitors = phase1Competitors.data || [];
    const matches = phase2Matches.data || [];
    const brokerage = phase2Brokerage.data?.[0];
    const pricing = phase3Pricing.data?.[0];
    const taxArb = phase3TaxArb.data || [];
    const benchmarks = phase4Benchmarks.data || [];
    const summary = godmodeSummary.data?.[0];

    // Calculate total impact
    const totalRevenueOpportunity = (phase1Data?.revenue_opportunities || 0) + (brokerage?.total_brokerage_revenue || 0) + (pricing?.expected_revenue_lift || 0);
    const totalRiskItems = competitors.length + taxArb.filter((t: any) => t.audit_risk > 0.5).length;

    res.json({
      success: true,
      timestamp: new Date().toISOString(),

      // Executive summary
      executive_summary: {
        total_opportunities: summary?.total_opportunities || 0,
        total_revenue_opportunity: totalRevenueOpportunity,
        critical_alerts: summary?.critical_alerts || 0,
        risk_items: totalRiskItems,
        actions_staged: summary?.actions_staged || 0,
      },

      // Phase 1: Market Omniscience
      phase1: {
        market_signals: phase1Data?.signal_count || 0,
        critical_signals: phase1Data?.critical_signals || 0,
        competitor_moves_detected: competitors.length,
        revenue_at_risk: competitors.reduce((sum: number, c: any) => sum + (c.revenue_at_risk || 0), 0),
      },

      // Phase 2: Revenue Matching
      phase2: {
        buyer_seller_matches: matches.length,
        overnight_deals_brokered: brokerage?.overnight_deals || 0,
        brokerage_revenue: brokerage?.total_brokerage_revenue || 0,
        buyer_savings: brokerage?.buyer_savings_total || 0,
        seller_new_revenue: brokerage?.seller_new_revenue || 0,
      },

      // Phase 3: Pricing & Compliance
      phase3: {
        skus_repriced: pricing?.skus_repriced || 0,
        expected_pricing_revenue_lift: pricing?.expected_revenue_lift || 0,
        tax_arbitrage_opportunities: taxArb.length,
        total_tax_savings_opportunity: taxArb.reduce((sum: number, t: any) => sum + (t.estimated_tax_savings || 0), 0),
      },

      // Phase 4: Network Effects
      phase4: {
        peer_metrics_compared: benchmarks.length,
        performance_percentile: 'calculating',
      },

      // All details for expanded view
      details: {
        phase1: { competitors: competitors.slice(0, 10) },
        phase2: { matches: matches.slice(0, 10) },
        phase3: { tax_opportunities: taxArb.slice(0, 5) },
        phase4: { benchmarks: benchmarks.slice(0, 5) },
      },

      // Actions ready to approve
      actions_pending_approval: summary?.actions_staged || 0,
      next_window_hours: summary?.next_window_hours || 4,
    });
  } catch (error: any) {
    console.error('Morning Godmode Error:', error);
    res.status(500).json({ error: error.message, phase: 'orchestration' });
  }
};

// ============================================================================

export const ExecuteStagedAction = async (req: any, res: Response) => {
  try {
    const { actionId } = req.body as { actionId: number };
    const tenantId = req.user.tenant_id;

    if (!actionId) {
      return res.status(400).json({ error: 'actionId required' });
    }

    const { data, error } = await supabase.rpc('rpc_execute_staged_action', {
      p_action_id: actionId
    }, {
      headers: { 'x-tenant-id': tenantId }
    });

    if (error) throw error;

    const result = data?.[0];

    res.json({
      success: result?.execution_success || false,
      phase: 'execution',
      action_id: actionId,
      steps_executed: result?.steps_executed || 0,
      revenue_impact: result?.revenue_impact || 0,
      reversible_until: result?.reversible_until,
      message: result?.execution_success
        ? `Action executed successfully with $${result.revenue_impact.toLocaleString()} revenue impact. Reversible for 2 hours.`
        : 'Action execution failed or not approved',
    });
  } catch (error: any) {
    res.status(500).json({ error: error.message });
  }
};
