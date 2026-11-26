import express from 'express';
import { AuthRequest } from '../middleware/auth';
import { createLogger } from '../lib/logger';
import { query, queryOne } from '../lib/db';
import { getPlaybooksForIndustry, recordPlaybookView, recordPlaybookUpvote, recordImplementation } from '../lib/playbook-engine';

const router = express.Router();
const logger = createLogger('playbooks-router');

/**
 * GET /api/v1/playbooks
 * List all public playbooks (optionally filtered by industry)
 */
router.get('/', async (req: AuthRequest, res: express.Response) => {
  try {
    const industryCode = req.query.industry as string;
    const countryCode = req.query.country as string;
    const category = req.query.category as string;
    const page = parseInt(req.query.page as string) || 1;
    const limit = Math.min(parseInt(req.query.limit as string) || 20, 100);
    const offset = (page - 1) * limit;

    let whereClause = 'WHERE 1=1';
    const params: any[] = [];
    let paramCount = 1;

    if (industryCode) {
      whereClause += ` AND industry_code = $${paramCount++}`;
      params.push(industryCode);
    }

    if (countryCode) {
      whereClause += ` AND country_code = $${paramCount++}`;
      params.push(countryCode);
    }

    if (category) {
      whereClause += ` AND playbook_category = $${paramCount++}`;
      params.push(category);
    }

    // Get total count
    const countResult = await query(
      `SELECT COUNT(*) as count FROM playbooks ${whereClause}`,
      params
    );

    const total = (countResult[0] as any).count;

    // Get paginated results
    const playbooks = await query(
      `SELECT id, title, description, industry_code, country_code, playbook_category as category,
              success_metric, success_threshold, confidence_score, success_rate,
              saas_count_using, view_count, upvote_count, implementation_count, created_at
       FROM playbooks
       ${whereClause}
       ORDER BY upvote_count DESC, success_rate DESC
       LIMIT $${paramCount} OFFSET $${paramCount + 1}`,
      [...params, limit, offset]
    );

    res.json({
      total,
      page,
      limit,
      count: playbooks.length,
      playbooks
    });
  } catch (error) {
    logger.error('Failed to list playbooks', error);
    res.status(500).json({ error: 'Failed to list playbooks' });
  }
});

/**
 * GET /api/v1/playbooks/:playbookId
 * Get detailed information about a specific playbook
 */
router.get('/:playbookId', async (req: AuthRequest, res: express.Response) => {
  try {
    const { playbookId } = req.params;

    const playbook = await queryOne(
      `SELECT id, title, description, industry_code, country_code, playbook_category as category,
              success_metric, success_threshold, confidence_score, success_rate, steps, resources_needed,
              estimated_time_hours, saas_count_using, view_count, upvote_count, implementation_count,
              created_at, updated_at
       FROM playbooks
       WHERE id = $1`,
      [playbookId]
    );

    if (!playbook) {
      res.status(404).json({ error: 'Playbook not found' });
      return;
    }

    // Record view
    await recordPlaybookView(playbookId);

    // Parse JSON fields
    const response: any = {
      ...playbook,
      steps: (playbook as any).steps ? JSON.parse((playbook as any).steps) : [],
      resources_needed: (playbook as any).resources_needed ? JSON.parse((playbook as any).resources_needed) : []
    };

    res.json(response);
  } catch (error) {
    logger.error('Failed to get playbook', error);
    res.status(500).json({ error: 'Failed to get playbook' });
  }
});

/**
 * POST /api/v1/playbooks/:playbookId/upvote
 * Upvote a playbook
 */
router.post('/:playbookId/upvote', async (req: AuthRequest, res: express.Response) => {
  try {
    const { playbookId } = req.params;

    // Check if playbook exists
    const playbook = await queryOne(
      `SELECT id FROM playbooks WHERE id = $1`,
      [playbookId]
    );

    if (!playbook) {
      res.status(404).json({ error: 'Playbook not found' });
      return;
    }

    await recordPlaybookUpvote(playbookId);

    res.json({
      success: true,
      message: 'Playbook upvoted successfully'
    });
  } catch (error) {
    logger.error('Failed to upvote playbook', error);
    res.status(500).json({ error: 'Failed to upvote playbook' });
  }
});

/**
 * POST /api/v1/playbooks/:playbookId/implement
 * Start implementing a playbook
 */
router.post('/:playbookId/implement', async (req: AuthRequest, res: express.Response) => {
  try {
    if (!req.tenantId || !req.saasId) {
      res.status(401).json({ error: 'Invalid API key' });
      return;
    }

    const { playbookId } = req.params;

    // Check if playbook exists
    const playbook = await queryOne(
      `SELECT id FROM playbooks WHERE id = $1`,
      [playbookId]
    );

    if (!playbook) {
      res.status(404).json({ error: 'Playbook not found' });
      return;
    }

    // Check if already implementing
    const existing = await queryOne(
      `SELECT id FROM playbook_implementations
       WHERE playbook_id = $1 AND tenant_id = $2 AND saas_id = $3 AND status IN ('planning', 'executing')`,
      [playbookId, req.tenantId, req.saasId]
    );

    if (existing) {
      res.status(409).json({ error: 'You are already implementing this playbook' });
      return;
    }

    const implementationId = await recordImplementation(playbookId, req.tenantId, req.saasId);

    res.json({
      success: true,
      message: 'Started implementing playbook',
      implementation_id: implementationId
    });
  } catch (error) {
    logger.error('Failed to implement playbook', error);
    res.status(500).json({ error: 'Failed to implement playbook' });
  }
});

/**
 * GET /api/v1/playbooks/:playbookId/implementations
 * Get statistics about how many SaaS are implementing this playbook
 */
router.get('/:playbookId/implementations', async (req: AuthRequest, res: express.Response) => {
  try {
    const { playbookId } = req.params;

    const stats = await query(
      `SELECT
        status,
        COUNT(*) as count,
        ROUND(AVG(progress_percent), 1) as avg_progress,
        COUNT(CASE WHEN success = true THEN 1 END) as successful_implementations,
        ROUND(AVG(improvement_percent), 1) as avg_improvement_percent
       FROM playbook_implementations
       WHERE playbook_id = $1
       GROUP BY status`,
      [playbookId]
    );

    res.json({
      playbook_id: playbookId,
      implementation_stats: stats
    });
  } catch (error) {
    logger.error('Failed to get implementation stats', error);
    res.status(500).json({ error: 'Failed to get implementation stats' });
  }
});

/**
 * PUT /api/v1/playbooks/:playbookId/implementations/:implementationId
 * Update implementation progress
 */
router.put('/:playbookId/implementations/:implementationId', async (req: AuthRequest, res: express.Response) => {
  try {
    if (!req.tenantId) {
      res.status(401).json({ error: 'Invalid API key' });
      return;
    }

    const { playbookId, implementationId } = req.params;
    const { status, progress_percent, success, improvement_percent, notes } = req.body;

    // Validate inputs
    const validStatuses = ['planning', 'executing', 'completed', 'paused'];
    if (status && !validStatuses.includes(status)) {
      res.status(400).json({ error: 'Invalid status' });
      return;
    }

    if (progress_percent !== undefined && (progress_percent < 0 || progress_percent > 100)) {
      res.status(400).json({ error: 'Progress percent must be between 0 and 100' });
      return;
    }

    // Check authorization
    const impl = await queryOne(
      `SELECT tenant_id FROM playbook_implementations WHERE id = $1 AND playbook_id = $2`,
      [implementationId, playbookId]
    );

    if (!impl) {
      res.status(404).json({ error: 'Implementation not found' });
      return;
    }

    if ((impl as any).tenant_id !== req.tenantId) {
      res.status(403).json({ error: 'Unauthorized' });
      return;
    }

    // Update implementation
    const updates: string[] = [];
    const params: any[] = [];
    let paramCount = 1;

    if (status) {
      updates.push(`status = $${paramCount++}`);
      params.push(status);
    }

    if (progress_percent !== undefined) {
      updates.push(`progress_percent = $${paramCount++}`);
      params.push(progress_percent);
    }

    if (success !== undefined) {
      updates.push(`success = $${paramCount++}`);
      params.push(success);
    }

    if (improvement_percent !== undefined) {
      updates.push(`improvement_percent = $${paramCount++}`);
      params.push(improvement_percent);
    }

    if (notes) {
      updates.push(`notes = $${paramCount++}`);
      params.push(notes);
    }

    updates.push(`updated_at = NOW()`);

    if (updates.length > 1) { // More than just updated_at
      params.push(implementationId);

      await query(
        `UPDATE playbook_implementations SET ${updates.join(', ')} WHERE id = $${paramCount}`,
        params
      );
    }

    res.json({
      success: true,
      message: 'Implementation updated successfully'
    });
  } catch (error) {
    logger.error('Failed to update implementation', error);
    res.status(500).json({ error: 'Failed to update implementation' });
  }
});

export default router;
