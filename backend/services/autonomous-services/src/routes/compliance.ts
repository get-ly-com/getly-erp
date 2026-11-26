import { Router } from 'express';
import { AuthenticatedRequest, requireAuth } from '../middleware/auth';
import { getDatabase } from '../lib/database';
import { logger } from '../lib/logger';

const router = Router();

// Get upcoming compliance deadlines
router.get('/deadlines', requireAuth, async (req: AuthenticatedRequest, res) => {
  try {
    const tenantId = req.tenantId!;
    const { country, priority } = req.query;
    const db = getDatabase();

    let query = db
      .from('compliance_deadlines')
      .select('*')
      .eq('tenant_id', tenantId)
      .eq('status', 'pending')
      .order('deadline_date', { ascending: true });

    if (country) {
      query = query.eq('country', country as string);
    }

    if (priority) {
      query = query.eq('priority', priority as string);
    }

    const { data: deadlines } = await query;

    // Group by country
    const byCountry: Record<string, any[]> = {};
    for (const deadline of deadlines || []) {
      if (!byCountry[deadline.country]) {
        byCountry[deadline.country] = [];
      }
      byCountry[deadline.country].push(deadline);
    }

    res.json({
      total_deadlines: deadlines?.length || 0,
      by_country: byCountry,
      upcoming: (deadlines || []).slice(0, 10),
    });
  } catch (error) {
    logger.error('Failed to fetch deadlines', error);
    res.status(500).json({ error: 'Failed to fetch deadlines' });
  }
});

// Get compliance status by country
router.get('/status/:country', requireAuth, async (req: AuthenticatedRequest, res) => {
  try {
    const tenantId = req.tenantId!;
    const { country } = req.params;
    const db = getDatabase();

    // Get deadlines
    const { data: deadlines } = await db
      .from('compliance_deadlines')
      .select('*')
      .eq('tenant_id', tenantId)
      .eq('country', country);

    // Get tax filings
    const { data: filings } = await db
      .from('tax_filings')
      .select('*')
      .eq('tenant_id', tenantId)
      .eq('country', country);

    // Get compliance issues
    const { data: issues } = await db
      .from('compliance_issues')
      .select('*')
      .eq('tenant_id', tenantId)
      .eq('country', country);

    // Calculate compliance score
    const totalDeadlines = deadlines?.length || 0;
    const completedDeadlines = deadlines?.filter(d => d.status === 'completed').length || 0;
    const complianceScore = totalDeadlines > 0
      ? Math.round((completedDeadlines / totalDeadlines) * 100)
      : 100;

    res.json({
      country,
      compliance_score: complianceScore + '%',
      status: complianceScore >= 80 ? 'compliant' : complianceScore >= 60 ? 'warning' : 'critical',
      deadlines: {
        total: totalDeadlines,
        completed: completedDeadlines,
        pending: totalDeadlines - completedDeadlines,
        missed: deadlines?.filter(d => d.status === 'missed').length || 0,
      },
      tax_filings: {
        total: filings?.length || 0,
        filed: filings?.filter(f => f.status === 'filed').length || 0,
        pending: filings?.filter(f => f.status === 'pending').length || 0,
      },
      issues: {
        count: issues?.length || 0,
        critical: issues?.filter(i => i.severity === 'critical').length || 0,
        high: issues?.filter(i => i.severity === 'high').length || 0,
      },
    });
  } catch (error) {
    logger.error('Failed to fetch compliance status', error);
    res.status(500).json({ error: 'Failed to fetch compliance status' });
  }
});

// Get audit trail
router.get('/audit-trail', requireAuth, async (req: AuthenticatedRequest, res) => {
  try {
    const tenantId = req.tenantId!;
    const { entity_type, limit = 100 } = req.query;
    const db = getDatabase();

    let query = db
      .from('audit_logs')
      .select('*')
      .eq('tenant_id', tenantId)
      .order('created_at', { ascending: false })
      .limit(parseInt(limit as string) || 100);

    if (entity_type) {
      query = query.eq('entity_type', entity_type as string);
    }

    const { data: logs } = await query;

    // Group by date
    const byDate: Record<string, any[]> = {};
    for (const log of logs || []) {
      const date = new Date(log.created_at).toDateString();
      if (!byDate[date]) {
        byDate[date] = [];
      }
      byDate[date].push(log);
    }

    res.json({
      total_records: logs?.length || 0,
      by_date: byDate,
      recent: logs?.slice(0, 20) || [],
    });
  } catch (error) {
    logger.error('Failed to fetch audit trail', error);
    res.status(500).json({ error: 'Failed to fetch audit trail' });
  }
});

// Mark deadline as complete
router.post('/deadlines/:id/complete', requireAuth, async (req: AuthenticatedRequest, res) => {
  try {
    const tenantId = req.tenantId!;
    const { id } = req.params;
    const db = getDatabase();

    const { error } = await db
      .from('compliance_deadlines')
      .update({
        status: 'completed',
        completed_at: new Date().toISOString(),
      })
      .eq('id', id)
      .eq('tenant_id', tenantId);

    if (error) throw error;

    res.json({ message: 'Deadline marked as complete' });
  } catch (error) {
    logger.error('Failed to mark deadline complete', error);
    res.status(500).json({ error: 'Failed to mark deadline complete' });
  }
});

// Get compliance report
router.get('/report/:country', requireAuth, async (req: AuthenticatedRequest, res) => {
  try {
    const tenantId = req.tenantId!;
    const { country } = req.params;
    const db = getDatabase();

    const { data: report } = await db
      .from('compliance_reports')
      .select('*')
      .eq('tenant_id', tenantId)
      .eq('country', country)
      .order('created_at', { ascending: false })
      .limit(1)
      .single();

    if (!report) {
      return res.status(404).json({ error: 'No report found' });
    }

    res.json(report);
  } catch (error) {
    logger.error('Failed to fetch report', error);
    res.status(500).json({ error: 'Failed to fetch report' });
  }
});

export default router;
