import Stripe from 'stripe';
import axios from 'axios';

const STRIPE_SECRET_KEY = process.env.STRIPE_SECRET_KEY;
const STRIPE_WEBHOOK_SECRET = process.env.STRIPE_WEBHOOK_SECRET;

interface StripeConnectParams {
  companyId: string;
  email: string;
  companyName: string;
  country: string;
  logger: any;
}

export async function setupStripeConnect(params: StripeConnectParams): Promise<any> {
  const { companyId, email, companyName, country, logger } = params;

  if (!STRIPE_SECRET_KEY) {
    throw new Error('STRIPE_SECRET_KEY environment variable not set');
  }

  try {
    logger.info({ companyId, companyName }, 'Setting up Stripe Connect account');

    const stripe = new Stripe(STRIPE_SECRET_KEY);

    // Create connected account
    const account = await stripe.accounts.create({
      type: 'standard',
      country,
      email,
      business_profile: {
        name: companyName,
        support_email: email,
        url: `https://${companyId}.getly.app`,
      },
      metadata: {
        company_id: companyId,
        tenant_type: 'getly',
      },
    });

    logger.info({ accountId: account.id }, 'Stripe Connect account created');

    // Create webhook endpoint
    const webhookEndpoint = await stripe.webhookEndpoints.create({
      url: `${process.env.PROVISIONING_API_URL || 'http://localhost:3001'}/api/webhooks/stripe/${companyId}`,
      enabled_events: [
        'charge.succeeded',
        'charge.failed',
        'customer.created',
        'customer.deleted',
        'payment_intent.succeeded',
        'payment_intent.payment_failed',
        'invoice.payment_succeeded',
        'invoice.payment_failed',
      ],
      connect: false,
    });

    logger.info({ webhookId: webhookEndpoint.id }, 'Webhook endpoint created');

    // Set up account onboarding link (Express dashboard)
    const accountLink = await stripe.accountLinks.create({
      account: account.id,
      type: 'account_onboarding',
      return_url: `${process.env.DASHBOARD_URL || 'http://localhost:3000'}/settings/stripe/return`,
      refresh_url: `${process.env.DASHBOARD_URL || 'http://localhost:3000'}/settings/stripe/refresh`,
    });

    logger.info({ accountLinkUrl: accountLink.url }, 'Account onboarding link created');

    return {
      accountId: account.id,
      webhookId: webhookEndpoint.id,
      onboardingUrl: accountLink.url,
      status: account.charges_enabled ? 'ready' : 'pending_onboarding',
    };
  } catch (error) {
    logger.error({ error }, 'Failed to setup Stripe Connect');
    throw error;
  }
}

export async function configureStripePayments(
  companyId: string,
  stripeAccountId: string,
  logger: any
): Promise<void> {
  if (!STRIPE_SECRET_KEY) {
    throw new Error('STRIPE_SECRET_KEY environment variable not set');
  }

  try {
    logger.info({ stripeAccountId }, 'Configuring Stripe payments');

    const stripe = new Stripe(STRIPE_SECRET_KEY);

    // Update account settings
    await stripe.accounts.update(stripeAccountId, {
      settings: {
        payments: {
          statement_descriptor: 'GETLY',
        } as any,
        payouts: {
          debit_negative_balances: true,
          statement_descriptor: 'GETLY PAYOUT',
        } as any,
      } as any,
    } as any);

    logger.info('Stripe payments configured');
  } catch (error) {
    logger.error({ error }, 'Failed to configure Stripe payments');
    throw error;
  }
}

export async function setupStripeWebhook(
  companyId: string,
  logger: any
): Promise<{ secret: string; endpoint: string }> {
  if (!STRIPE_SECRET_KEY) {
    throw new Error('STRIPE_SECRET_KEY environment variable not set');
  }

  try {
    logger.info({ companyId }, 'Setting up Stripe webhook');

    const stripe = new Stripe(STRIPE_SECRET_KEY);

    const endpoint = await stripe.webhookEndpoints.create({
      url: `${process.env.PROVISIONING_API_URL || 'http://localhost:3001'}/api/webhooks/stripe/${companyId}`,
      enabled_events: [
        'charge.succeeded' as any,
        'charge.failed' as any,
        'customer.created' as any,
        'payment_intent.succeeded' as any,
      ],
    });

    logger.info({ endpointId: endpoint.id }, 'Webhook endpoint created');

    return {
      secret: endpoint.secret || '',
      endpoint: endpoint.url,
    };
  } catch (error) {
    logger.error({ error }, 'Failed to setup Stripe webhook');
    throw error;
  }
}

export async function validateStripeWebhook(
  signature: string,
  body: string
): Promise<{ valid: boolean; event?: any; error?: string }> {
  if (!STRIPE_WEBHOOK_SECRET) {
    return { valid: false, error: 'Webhook secret not configured' };
  }

  try {
    const stripe = new Stripe(STRIPE_SECRET_KEY || '');
    const event = stripe.webhooks.constructEvent(body, signature, STRIPE_WEBHOOK_SECRET);
    return { valid: true, event };
  } catch (error) {
    const errorMessage = error instanceof Error ? error.message : 'Unknown error';
    return { valid: false, error: errorMessage };
  }
}

export async function getStripeAccountStatus(
  stripeAccountId: string,
  logger: any
): Promise<{ charges_enabled: boolean; payouts_enabled: boolean; requirements: any }> {
  if (!STRIPE_SECRET_KEY) {
    throw new Error('STRIPE_SECRET_KEY environment variable not set');
  }

  try {
    const stripe = new Stripe(STRIPE_SECRET_KEY);
    const account = await stripe.accounts.retrieve(stripeAccountId);

    return {
      charges_enabled: account.charges_enabled || false,
      payouts_enabled: account.payouts_enabled || false,
      requirements: account.requirements,
    };
  } catch (error) {
    logger.error({ error }, 'Failed to get Stripe account status');
    throw error;
  }
}

export async function createCustomerForCompany(
  stripeAccountId: string,
  companyData: { email: string; name: string; metadata?: Record<string, string> },
  logger: any
): Promise<any> {
  if (!STRIPE_SECRET_KEY) {
    throw new Error('STRIPE_SECRET_KEY environment variable not set');
  }

  try {
    logger.info({ companyEmail: companyData.email }, 'Creating Stripe customer');

    const stripe = new Stripe(STRIPE_SECRET_KEY);

    const customer = await stripe.customers.create(
      {
        email: companyData.email,
        name: companyData.name,
        metadata: companyData.metadata || {},
      },
      {
        stripeAccount: stripeAccountId,
      }
    );

    logger.info({ customerId: customer.id }, 'Stripe customer created');
    return customer;
  } catch (error) {
    logger.error({ error }, 'Failed to create Stripe customer');
    throw error;
  }
}
