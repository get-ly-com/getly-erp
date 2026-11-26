/**
 * Template Revenue OS - API Endpoints
 * Production REST API for all 4 tracks
 */

import express, { Request, Response } from 'express';
import { templateRevenueExtractor } from '../services/template-revenue-os/extraction-pipeline';
import { templateMutationEngine } from '../services/template-revenue-os/mutation-engine';
import { createClient } from '@supabase/supabase-js';

const router = express.Router();
const supabase = createClient(
  process.env.SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_KEY!
);

// ============================================
// TRACK 1: Extract Winner DNA
// ============================================

/**
 * POST /api/template-revenue-os/extract
 * Extract winning DNA from external sources
 */
router.post('/extract', async (req: Request, res: Response) => {
  try {
    const { sourceType, industryId, countryCode } = req.body;

    if (!sourceType) {
      return res.status(400).json({ error: 'sourceType is required' });
    }

    // Call Supabase RPC
    const { data, error } = await supabase.rpc('rpc_extract_winner_dna', {
      p_source_type: sourceType,
      p_industry_id: industryId,
      p_country_code: countryCode,
    });

    if (error) throw error;

    return res.json({
      success: true,
      extraction: data,
      timestamp: new Date(),
    });
  } catch (error: any) {
    console.error('Extraction error:', error);
    return res.status(500).json({
      success: false,
      error: error.message,
    });
  }
});

/**
 * GET /api/template-revenue-os/dna/:sourceId
 * Get extracted DNA patterns
 */
router.get('/dna/:sourceId', async (req: Request, res: Response) => {
  try {
    const { sourceId } = req.params;

    const { data, error } = await supabase
      .from('core.template_dna_patterns')
      .select('*')
      .eq('source_id', sourceId)
      .order('conversion_impact', { ascending: false });

    if (error) throw error;

    return res.json({ patterns: data });
  } catch (error: any) {
    return res.status(500).json({ error: error.message });
  }
});

// ============================================
// TRACK 2: Mutate Templates
// ============================================

/**
 * POST /api/template-revenue-os/mutate
 * Generate template mutations across industries/countries
 */
router.post('/mutate', async (req: Request, res: Response) => {
  try {
    const {
      sourceTemplateId,
      dnaId,
      targetIndustries,
      targetCountries,
      mutationStrategy,
    } = req.body;

    if (!sourceTemplateId || !dnaId) {
      return res.status(400).json({
        error: 'sourceTemplateId and dnaId are required',
      });
    }

    // Call RPC to create batch
    const { data, error } = await supabase.rpc('rpc_mutate_templates_batch', {
      p_source_template_id: sourceTemplateId,
      p_dna_id: dnaId,
      p_target_industries: targetIndustries || [0],
      p_target_countries: targetCountries || ['US'],
      p_mutation_strategy: mutationStrategy || 'industry_adapt',
    });

    if (error) throw error;

    return res.json({
      success: true,
      batch: data,
      message: `Generated ${data.total_mutations_generated} template variants`,
    });
  } catch (error: any) {
    console.error('Mutation error:', error);
    return res.status(500).json({ error: error.message });
  }
});

/**
 * GET /api/template-revenue-os/batch/:batchId
 * Get mutation batch status
 */
router.get('/batch/:batchId', async (req: Request, res: Response) => {
  try {
    const { batchId } = req.params;

    const status = await templateMutationEngine.getBatchStatus(parseInt(batchId));
    return res.json(status);
  } catch (error: any) {
    return res.status(500).json({ error: error.message });
  }
});

/**
 * GET /api/template-revenue-os/mutations/:industryId/:countryCode
 * Get generated mutations for industry/country
 */
router.get(
  '/mutations/:industryId/:countryCode',
  async (req: Request, res: Response) => {
    try {
      const { industryId, countryCode } = req.params;

      const { data, error } = await supabase
        .from('core.template_mutations')
        .select('*')
        .eq('target_industry_id', industryId)
        .eq('target_country_code', countryCode)
        .eq('status', 'ready')
        .order('predicted_conversion_rate', { ascending: false })
        .limit(10);

      if (error) throw error;

      return res.json({ mutations: data });
    } catch (error: any) {
      return res.status(500).json({ error: error.message });
    }
  }
);

// ============================================
// TRACK 3: Revenue Tracking
// ============================================

/**
 * POST /api/template-revenue-os/event
 * Track template revenue event
 */
router.post('/event', async (req: Request, res: Response) => {
  try {
    const {
      companyId,
      templateId,
      eventType,
      revenueAmount,
      revenueCurrency,
      customerId,
    } = req.body;

    if (!companyId || !templateId || !eventType) {
      return res.status(400).json({
        error: 'companyId, templateId, and eventType are required',
      });
    }

    const { data, error } = await supabase.rpc(
      'rpc_track_template_revenue_event',
      {
        p_company_id: companyId,
        p_template_id: templateId,
        p_event_type: eventType,
        p_revenue_amount: revenueAmount,
        p_revenue_currency: revenueCurrency || 'USD',
        p_customer_id: customerId,
      }
    );

    if (error) throw error;

    return res.json({ success: true, event: data });
  } catch (error: any) {
    console.error('Event tracking error:', error);
    return res.status(500).json({ error: error.message });
  }
});

/**
 * GET /api/template-revenue-os/tracking/:templateId
 * Get template performance metrics
 */
router.get('/tracking/:templateId', async (req: Request, res: Response) => {
  try {
    const { templateId } = req.params;
    const { companyId } = req.query;

    let query = supabase
      .from('core.template_revenue_tracking')
      .select('*')
      .eq('template_id', templateId)
      .order('date_period', { ascending: false });

    if (companyId) {
      query = query.eq('company_id', companyId);
    }

    const { data, error } = await query.limit(30);

    if (error) throw error;

    // Calculate trend
    const trend =
      data && data.length > 1
        ? {
            current: data[0],
            previous: data[1],
            improvement_pct: (
              ((data[0].conversion_rate - data[1].conversion_rate) /
                data[1].conversion_rate) *
              100
            ).toFixed(2),
          }
        : null;

    return res.json({
      template_id: templateId,
      metrics: data,
      trend,
    });
  } catch (error: any) {
    return res.status(500).json({ error: error.message });
  }
});

// ============================================
// TRACK 4: Ecosystem Sharing
// ============================================

/**
 * POST /api/template-revenue-os/share
 * Share template to ecosystem
 */
router.post('/share', async (req: Request, res: Response) => {
  try {
    const {
      sourceCompanyId,
      templateId,
      shareScope,
      targetIndustries,
      targetCountries,
    } = req.body;

    if (!sourceCompanyId || !templateId) {
      return res.status(400).json({
        error: 'sourceCompanyId and templateId are required',
      });
    }

    const { data, error } = await supabase.rpc(
      'rpc_share_template_ecosystem',
      {
        p_source_company_id: sourceCompanyId,
        p_template_id: templateId,
        p_share_scope: shareScope || 'industry',
        p_target_industries: targetIndustries,
        p_target_countries: targetCountries,
      }
    );

    if (error) throw error;

    return res.json({
      success: true,
      sharing: data,
      message: `Template shared with ${data.deployments_created} recipients`,
    });
  } catch (error: any) {
    console.error('Sharing error:', error);
    return res.status(500).json({ error: error.message });
  }
});

/**
 * GET /api/template-revenue-os/recommendations/:companyId
 * Get ecosystem recommendations
 */
router.get(
  '/recommendations/:companyId',
  async (req: Request, res: Response) => {
    try {
      const { companyId } = req.params;

      const { data, error } = await supabase.rpc(
        'rpc_generate_ecosystem_recommendations',
        {
          p_for_company_id: companyId,
          p_limit: 5,
        }
      );

      if (error) throw error;

      // Fetch recommendations
      const { data: recommendations } = await supabase
        .from('core.template_ecosystem_recommendations')
        .select('*')
        .eq('for_company_id', companyId)
        .eq('status', 'recommended')
        .order('confidence_score', { ascending: false })
        .limit(5);

      return res.json({
        company_id: companyId,
        recommendations,
      });
    } catch (error: any) {
      return res.status(500).json({ error: error.message });
    }
  }
);

/**
 * GET /api/template-revenue-os/cluster/:industryId/:countryCode
 * Get market cluster data
 */
router.get(
  '/cluster/:industryId/:countryCode',
  async (req: Request, res: Response) => {
    try {
      const { industryId, countryCode } = req.params;

      const { data, error } = await supabase
        .from('core.template_ecosystem_market_clusters')
        .select('*')
        .eq('industry_id', industryId)
        .eq('country_code', countryCode)
        .single();

      if (error && error.code !== 'PGRST116') throw error;

      return res.json({
        cluster: data,
        performanceLevel: data?.performance_tier || 'developing',
      });
    } catch (error: any) {
      return res.status(500).json({ error: error.message });
    }
  }
);

// ============================================
// System Admin Endpoints
// ============================================

/**
 * GET /api/template-revenue-os/stats
 * System statistics
 */
router.get('/stats', async (req: Request, res: Response) => {
  try {
    // Get counts
    const [sources, patterns, mutations, deployments] = await Promise.all([
      supabase.from('core.template_dna_sources').select('*', { count: 'exact' }),
      supabase
        .from('core.template_dna_patterns')
        .select('*', { count: 'exact' }),
      supabase.from('core.template_mutations').select('*', { count: 'exact' }),
      supabase
        .from('core.template_ecosystem_deployments')
        .select('*', { count: 'exact' }),
    ]);

    // Get queue stats
    const queueStats = await templateMutationEngine.getQueueStats();

    return res.json({
      sources_created: sources.count,
      patterns_extracted: patterns.count,
      mutations_generated: mutations.count,
      deployments_active: deployments.count,
      queue: queueStats,
      timestamp: new Date(),
    });
  } catch (error: any) {
    return res.status(500).json({ error: error.message });
  }
});

/**
 * POST /api/template-revenue-os/admin/trigger-extraction
 * Manually trigger extraction jobs
 */
router.post(
  '/admin/trigger-extraction',
  async (req: Request, res: Response) => {
    try {
      const { sourceType } = req.body;

      if (!sourceType) {
        return res.status(400).json({ error: 'sourceType is required' });
      }

      let result;
      if (sourceType === 'linkedin') {
        result = await templateRevenueExtractor.extractFromLinkedIn({} as any);
      } else if (sourceType === 'crunchbase') {
        result = await templateRevenueExtractor.extractFromCrunchbase({} as any);
      } else if (sourceType === 'shopify') {
        result = await templateRevenueExtractor.extractFromShopify({} as any);
      }

      return res.json({ success: true, result });
    } catch (error: any) {
      return res.status(500).json({ error: error.message });
    }
  }
);

export default router;
