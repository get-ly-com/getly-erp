import { Router } from 'express';
import { AuthenticatedRequest, requireAuth } from '../middleware/auth';
import { approvalWorkflow } from '../lib/approval-workflow';
import { impactCalculator } from '../lib/impact-calculator';
import { getDatabase } from '../lib/database';
import { logger } from '../lib/logger';

const router = Router();

// Get pending recommendations
router.get('/recommendations', requireAuth, async (req: AuthenticatedRequest, res) => {
  try {
    const tenantId = req.tenantId!;

    const recommendations = await approvalWorkflow.getPendingRecommendations(tenantId);

    res.json({
      count: recommendations.length,
      recommendations: recommendations.map(r => ({
        id: r.id,
        agent_type: r.agent_type,
        title: r.title,
        description: r.description,
        estimated_impact: r.estimated_impact,
        status: r.status,
        country: r.country,
        industry: r.industry,
        created_at: r.created_at,
      })),
    });
  } catch (error) {
    logger.error('Failed to fetch recommendations', error);
    res.status(500).json({ error: 'Failed to fetch recommendations' });
  }
});

// Approve recommendation
router.post('/recommendations/:id/approve', requireAuth, async (req: AuthenticatedRequest, res) => {
  try {
    const tenantId = req.tenantId!;
    const { id } = req.params;
    const { reason } = req.body;

    if (!reason) {
      return res.status(400).json({ error: 'Approval reason required' });
    }

    const recommendation = await approvalWorkflow.approveRecommendation(
      tenantId,
      id,
      reason,
    );

    res.json({
      message: 'Recommendation approved',
      recommendation: {
        id: recommendation.id,
        status: recommendation.status,
        approval_reason: recommendation.approval_reason,
        updated_at: recommendation.updated_at,
      },
    });
  } catch (error) {
    logger.error('Failed to approve recommendation', error);
    res.status(500).json({ error: 'Failed to approve recommendation' });
  }
});

// Reject recommendation
router.post('/recommendations/:id/reject', requireAuth, async (req: AuthenticatedRequest, res) => {
  try {
    const tenantId = req.tenantId!;
    const { id } = req.params;
    const { reason } = req.body;

    if (!reason) {
      return res.status(400).json({ error: 'Rejection reason required' });
    }

    const recommendation = await approvalWorkflow.rejectRecommendation(tenantId, id, reason);

    res.json({
      message: 'Recommendation rejected',
      recommendation: {
        id: recommendation.id,
        status: recommendation.status,
        rejection_reason: recommendation.rejection_reason,
        updated_at: recommendation.updated_at,
      },
    });
  } catch (error) {
    logger.error('Failed to reject recommendation', error);
    res.status(500).json({ error: 'Failed to reject recommendation' });
  }
});

// Get action history
router.get('/actions', requireAuth, async (req: AuthenticatedRequest, res) => {
  try {
    const tenantId = req.tenantId!;
    const db = getDatabase();

    const { data: actions } = await db
      .from('autonomous_actions')
      .select('*')
      .eq('tenant_id', tenantId)
      .order('created_at', { ascending: false })
      .limit(100);

    res.json({
      count: actions?.length || 0,
      actions: actions || [],
    });
  } catch (error) {
    logger.error('Failed to fetch actions', error);
    res.status(500).json({ error: 'Failed to fetch actions' });
  }
});

// Get business impact dashboard
router.get('/impact', requireAuth, async (req: AuthenticatedRequest, res) => {
  try {
    const tenantId = req.tenantId!;

    const metrics = await impactCalculator.getMetrics(tenantId);

    res.json({
      business_impact: {
        total_revenue_generated: metrics.totalRevenueGenerated,
        total_cost_savings: metrics.totalCostSavings,
        total_impact: metrics.totalRevenueGenerated + metrics.totalCostSavings,
        average_model_accuracy: (metrics.averageAccuracy * 100).toFixed(1) + '%',
        implemented_recommendations: metrics.implementedRecommendations,
        rejected_recommendations: metrics.rejectedRecommendations,
        current_mrr: metrics.currentMRR,
        projected_mrr: metrics.projectedMRR,
        mrr_increase: metrics.projectedMRR - metrics.currentMRR,
        mrr_increase_percent: ((metrics.projectedMRR - metrics.currentMRR) / metrics.currentMRR * 100).toFixed(1) + '%',
      },
    });
  } catch (error) {
    logger.error('Failed to fetch impact metrics', error);
    res.status(500).json({ error: 'Failed to fetch impact metrics' });
  }
});

// Get recommendations by agent type
router.get('/recommendations/agent/:agent_type', requireAuth, async (req: AuthenticatedRequest, res) => {
  try {
    const tenantId = req.tenantId!;
    const { agent_type } = req.params;
    const db = getDatabase();

    const { data: recommendations } = await db
      .from('autonomous_recommendations')
      .select('*')
      .eq('tenant_id', tenantId)
      .eq('agent_type', agent_type)
      .order('created_at', { ascending: false });

    res.json({
      agent_type,
      count: recommendations?.length || 0,
      recommendations: recommendations || [],
    });
  } catch (error) {
    logger.error('Failed to fetch recommendations', error);
    res.status(500).json({ error: 'Failed to fetch recommendations' });
  }
});

export default router;
