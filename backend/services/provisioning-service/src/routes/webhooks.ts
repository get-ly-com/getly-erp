import { Router, Response, Request } from 'express';
import { validateStripeWebhook } from '../stripe';
import { createChildLogger } from '../lib/logger';
import { createClient } from '@supabase/supabase-js';

const router = Router();

const SUPABASE_URL = process.env.SUPABASE_URL;
const SUPABASE_SERVICE_KEY = process.env.SUPABASE_SERVICE_KEY;

/**
 * POST /webhooks/stripe/:companyId
 * Handle Stripe webhook events
 */
router.post('/stripe/:companyId', async (req: Request, res: Response) => {
  const { companyId } = req.params;
  const signature = req.headers['stripe-signature'] as string;
  const rawBody = JSON.stringify(req.body);

  const childLogger = createChildLogger({
    companyId,
    operation: 'webhook:stripe',
  });

  try {
    if (!signature) {
      res.status(400).json({
        error: 'Bad Request',
        message: 'Missing stripe-signature header',
      });
      return;
    }

    const validation = await Promise.resolve(validateStripeWebhook(signature, rawBody));

    if (!validation.valid) {
      childLogger.warn({ error: validation.error }, 'Invalid Stripe signature');
      res.status(401).json({
        error: 'Unauthorized',
        message: 'Invalid signature',
      });
      return;
    }

    const event = validation.event;
    childLogger.info({ eventType: event.type }, 'Stripe webhook received');

    // Handle different event types
    switch (event.type) {
      case 'charge.succeeded':
        await handleChargeSucceeded(event.data.object, companyId, childLogger);
        break;

      case 'charge.failed':
        await handleChargeFailed(event.data.object, companyId, childLogger);
        break;

      case 'customer.created':
        await handleCustomerCreated(event.data.object, companyId, childLogger);
        break;

      case 'payment_intent.succeeded':
        await handlePaymentIntentSucceeded(event.data.object, companyId, childLogger);
        break;

      case 'invoice.payment_succeeded':
        await handleInvoicePaymentSucceeded(event.data.object, companyId, childLogger);
        break;

      default:
        childLogger.debug({ eventType: event.type }, 'Unhandled event type');
    }

    res.json({ received: true });
  } catch (error) {
    const errorMessage = error instanceof Error ? error.message : 'Unknown error';
    childLogger.error({ error: errorMessage }, 'Webhook processing failed');
    res.status(500).json({
      error: 'Internal Server Error',
      message: errorMessage,
    });
  }
});

/**
 * POST /webhooks/vercel/:tenantId
 * Handle Vercel deployment webhooks
 */
router.post('/vercel/:tenantId', async (req: Request, res: Response) => {
  const { tenantId } = req.params;

  const childLogger = createChildLogger({
    tenantId,
    operation: 'webhook:vercel',
  });

  try {
    const event = req.body;
    childLogger.info({ eventType: event.type }, 'Vercel webhook received');

    // Handle different deployment states
    if (event.type === 'deployment.created') {
      await handleVercelDeploymentCreated(event, tenantId, childLogger);
    } else if (event.type === 'deployment.succeeded') {
      await handleVercelDeploymentSucceeded(event, tenantId, childLogger);
    } else if (event.type === 'deployment.failed') {
      await handleVercelDeploymentFailed(event, tenantId, childLogger);
    }

    res.json({ received: true });
  } catch (error) {
    const errorMessage = error instanceof Error ? error.message : 'Unknown error';
    childLogger.error({ error: errorMessage }, 'Webhook processing failed');
    res.status(500).json({
      error: 'Internal Server Error',
      message: errorMessage,
    });
  }
});

/**
 * POST /webhooks/railway/:tenantId
 * Handle Railway deployment webhooks
 */
router.post('/railway/:tenantId', async (req: Request, res: Response) => {
  const { tenantId } = req.params;

  const childLogger = createChildLogger({
    tenantId,
    operation: 'webhook:railway',
  });

  try {
    const event = req.body;
    childLogger.info({ eventType: event.type }, 'Railway webhook received');

    // Handle different deployment states
    if (event.type === 'deployment.succeeded') {
      await handleRailwayDeploymentSucceeded(event, tenantId, childLogger);
    } else if (event.type === 'deployment.failed') {
      await handleRailwayDeploymentFailed(event, tenantId, childLogger);
    }

    res.json({ received: true });
  } catch (error) {
    const errorMessage = error instanceof Error ? error.message : 'Unknown error';
    childLogger.error({ error: errorMessage }, 'Webhook processing failed');
    res.status(500).json({
      error: 'Internal Server Error',
      message: errorMessage,
    });
  }
});

// Helper functions

async function handleChargeSucceeded(charge: any, companyId: string, logger: any): Promise<void> {
  logger.info({ chargeId: charge.id, amount: charge.amount }, 'Processing successful charge');
  // TODO: Update payment records in database
}

async function handleChargeFailed(charge: any, companyId: string, logger: any): Promise<void> {
  logger.warn({ chargeId: charge.id, reason: charge.failure_message }, 'Processing failed charge');
  // TODO: Update payment records and notify user
}

async function handleCustomerCreated(customer: any, companyId: string, logger: any): Promise<void> {
  logger.info({ customerId: customer.id }, 'Processing new customer');
  // TODO: Store customer reference
}

async function handlePaymentIntentSucceeded(
  paymentIntent: any,
  companyId: string,
  logger: any
): Promise<void> {
  logger.info({ paymentIntentId: paymentIntent.id }, 'Payment intent succeeded');
  // TODO: Update subscription status
}

async function handleInvoicePaymentSucceeded(
  invoice: any,
  companyId: string,
  logger: any
): Promise<void> {
  logger.info({ invoiceId: invoice.id, amount: invoice.amount_paid }, 'Invoice paid');
  // TODO: Update invoice and subscription records
}

async function handleVercelDeploymentCreated(event: any, tenantId: string, logger: any): Promise<void> {
  logger.info({ deploymentId: event.id }, 'Vercel deployment started');
  // TODO: Update deployment status in database
}

async function handleVercelDeploymentSucceeded(event: any, tenantId: string, logger: any): Promise<void> {
  logger.info({ deploymentId: event.id, url: event.url }, 'Vercel deployment succeeded');

  if (!SUPABASE_URL || !SUPABASE_SERVICE_KEY) {
    logger.error('Supabase credentials not configured');
    return;
  }

  try {
    const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY);

    // Update deployment info
    await supabase
      .from('deployments')
      .upsert({
        tenant_id: tenantId,
        platform: 'vercel',
        deployment_id: event.id,
        status: 'ready',
        url: event.url,
        updated_at: new Date().toISOString(),
      })
      .eq('platform', 'vercel')
      .eq('tenant_id', tenantId);

    logger.info('Deployment record updated');
  } catch (error) {
    logger.error({ error }, 'Failed to update deployment record');
  }
}

async function handleVercelDeploymentFailed(event: any, tenantId: string, logger: any): Promise<void> {
  logger.warn({ deploymentId: event.id, error: event.error }, 'Vercel deployment failed');
  // TODO: Update deployment status and notify user
}

async function handleRailwayDeploymentSucceeded(event: any, tenantId: string, logger: any): Promise<void> {
  logger.info({ deploymentId: event.id, url: event.url }, 'Railway deployment succeeded');

  if (!SUPABASE_URL || !SUPABASE_SERVICE_KEY) {
    logger.error('Supabase credentials not configured');
    return;
  }

  try {
    const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY);

    // Update deployment info
    await supabase
      .from('deployments')
      .upsert({
        tenant_id: tenantId,
        platform: 'railway',
        deployment_id: event.id,
        status: 'ready',
        url: event.url,
        updated_at: new Date().toISOString(),
      })
      .eq('platform', 'railway')
      .eq('tenant_id', tenantId);

    logger.info('Deployment record updated');
  } catch (error) {
    logger.error({ error }, 'Failed to update deployment record');
  }
}

async function handleRailwayDeploymentFailed(event: any, tenantId: string, logger: any): Promise<void> {
  logger.warn({ deploymentId: event.id, error: event.error }, 'Railway deployment failed');
  // TODO: Update deployment status and notify user
}

export default router;
