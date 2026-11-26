import { Router, Request, Response } from 'express';
import crypto from 'crypto';
import { logger } from '../lib/logger';
import { asyncHandler, createError, ErrorCodes } from '../lib/errors';
import { supabaseAdmin } from '../lib/supabase';
import axios from 'axios';

const router = Router();

// Webhook signature verification
function verifyWebhookSignature(payload: string, signature: string): boolean {
  const secret = process.env.WEBHOOK_SECRET || 'dev-secret';
  const hash = crypto.createHmac('sha256', secret).update(payload).digest('hex');
  return hash === signature;
}

// Receive provisioning webhook
router.post(
  '/provisioning',
  asyncHandler(async (req: Request, res: Response) => {
    const signature = req.headers['x-webhook-signature'] as string;
    const payload = JSON.stringify(req.body);

    // Verify signature
    if (!verifyWebhookSignature(payload, signature)) {
      logger.warn('Invalid webhook signature received');
      throw createError(401, ErrorCodes.UNAUTHORIZED, 'Invalid webhook signature');
    }

    const { saasId, status, url, error: provisionError, metadata } = req.body;

    if (!saasId || !status) {
      throw createError(400, ErrorCodes.VALIDATION_ERROR, 'Missing required fields: saasId, status');
    }

    try {
      // Update SaaS instance
      const updateData: any = {
        status,
        updated_at: new Date().toISOString(),
      };

      if (url) {
        updateData.url = url;
      }

      if (provisionError) {
        updateData.error_message = provisionError;
      }

      if (metadata) {
        updateData.metadata = metadata;
      }

      const { data: instance, error: updateError } = await supabaseAdmin
        .from('saas_instances')
        .update(updateData)
        .eq('id', saasId)
        .select()
        .single();

      if (updateError) {
        logger.error(`Failed to update SaaS instance ${saasId}:`, updateError);
        throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to update instance');
      }

      logger.info(`SaaS instance ${saasId} updated: ${status}`, {
        url,
        error: provisionError,
      });

      // Store webhook event
      const { data: saasData } = await supabaseAdmin
        .from('saas_instances')
        .select('developer_id')
        .eq('id', saasId)
        .single();

      if (saasData) {
        await supabaseAdmin.from('webhook_events').insert({
          developer_id: saasData.developer_id,
          event_type: `provisioning.${status}`,
          data: {
            saasId,
            status,
            url,
            error: provisionError,
          },
        });

        // Trigger developer webhook if configured
        await triggerDeveloperWebhook(saasData.developer_id, {
          event: `saas.${status}`,
          saasId,
          url,
          error: provisionError,
          timestamp: new Date().toISOString(),
        });
      }

      res.json({
        success: true,
        message: 'Webhook processed successfully',
        saasId,
        status,
      });
    } catch (err: any) {
      if (err.statusCode) throw err;

      logger.error(`Error processing provisioning webhook: ${err.message}`, err);
      throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to process webhook');
    }
  })
);

// Receive billing webhook (from subscription service)
router.post(
  '/billing',
  asyncHandler(async (req: Request, res: Response) => {
    const signature = req.headers['x-webhook-signature'] as string;
    const payload = JSON.stringify(req.body);

    if (!verifyWebhookSignature(payload, signature)) {
      logger.warn('Invalid billing webhook signature');
      throw createError(401, ErrorCodes.UNAUTHORIZED, 'Invalid webhook signature');
    }

    const { saasId, developerId, amount, type, description } = req.body;

    if (!saasId || !developerId || !amount || !type) {
      throw createError(400, ErrorCodes.VALIDATION_ERROR, 'Missing required billing webhook fields');
    }

    try {
      // Create revenue entry
      const revenueSharePercentage = 30; // Default 30% share

      const { error: insertError } = await supabaseAdmin.from('revenue_entries').insert({
        developer_id: developerId,
        saas_id: saasId,
        amount,
        revenue_share_percentage: revenueSharePercentage,
        payout_amount: amount * (revenueSharePercentage / 100),
        transaction_type: type,
        status: 'pending',
        period_start: new Date().toISOString().split('T')[0],
        period_end: new Date(Date.now() + 30 * 24 * 60 * 60 * 1000).toISOString().split('T')[0],
      });

      if (insertError) {
        logger.error(`Failed to create revenue entry: ${insertError.message}`);
        throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to record revenue');
      }

      logger.info(`Revenue recorded for ${saasId}: $${amount}`, {
        type,
        developerId,
      });

      // Emit webhook to developer
      await supabaseAdmin.from('webhook_events').insert({
        developer_id: developerId,
        event_type: 'revenue.recorded',
        data: {
          saasId,
          amount,
          type,
          description,
        },
      });

      res.json({
        success: true,
        message: 'Billing webhook processed',
        saasId,
        amount,
      });
    } catch (err: any) {
      if (err.statusCode) throw err;

      logger.error(`Error processing billing webhook: ${err.message}`, err);
      throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to process billing webhook');
    }
  })
);

// Health check for webhook endpoint
router.get('/health', (req: Request, res: Response) => {
  res.json({ status: 'ok', service: 'webhooks' });
});

// Helper function to trigger developer webhook
async function triggerDeveloperWebhook(developerId: string, event: any) {
  try {
    // Get developer webhook URL from settings (if configured)
    const { data: settings } = await supabaseAdmin
      .from('developer_webhook_settings')
      .select('webhook_url, is_enabled')
      .eq('developer_id', developerId)
      .eq('is_enabled', true)
      .single();

    if (!settings || !settings.webhook_url) {
      return; // No webhook configured
    }

    const signature = crypto
      .createHmac('sha256', process.env.WEBHOOK_SECRET || 'dev-secret')
      .update(JSON.stringify(event))
      .digest('hex');

    await axios.post(settings.webhook_url, event, {
      headers: {
        'X-Webhook-Signature': signature,
        'X-Webhook-Event': event.event,
        'Content-Type': 'application/json',
      },
      timeout: 10000,
    });

    logger.info(`Developer webhook sent to ${settings.webhook_url}`);
  } catch (err) {
    logger.warn(`Failed to trigger developer webhook for ${developerId}:`, err);
    // Don't throw - webhook delivery failures shouldn't block processing
  }
}

export default router;
