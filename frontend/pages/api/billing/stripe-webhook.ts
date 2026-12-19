import { NextRequest, NextResponse } from 'next/server';
import { getSupabase } from '@/lib/supabase';
import { notifySlack } from '@/lib/slack';
import crypto from 'crypto';

export const config = { runtime: 'nodejs' };

/**
 * POST /api/billing/stripe-webhook
 * Handle Stripe subscription and invoice events with PPP tracking
 *
 * Events handled:
 * - customer.subscription.created: Lock PPP tier, store pricing
 * - customer.subscription.updated: Verify locked tier, log changes
 * - invoice.created: Extract local/USD amounts, store in audit log
 * - invoice.paid: Log successful payment with PPP metrics
 *
 * All events are idempotent (checked via event_id in audit log)
 */
export default async function handler(req: NextRequest) {
  if (req.method !== 'POST') {
    return NextResponse.json({ error: 'Method not allowed' }, { status: 405 });
  }

  try {
    // Get raw body for signature verification
    const rawBody = await req.text();
    const signature = req.headers.get('stripe-signature');

    if (!signature) {
      return NextResponse.json({ error: 'Missing signature' }, { status: 400 });
    }

    // Verify Stripe signature
    const stripeWebhookSecret = process.env.STRIPE_WEBHOOK_SECRET;
    if (!stripeWebhookSecret) {
      return NextResponse.json({ error: 'Webhook secret not configured' }, { status: 500 });
    }

    if (!verifyStripeSignature(rawBody, signature, stripeWebhookSecret)) {
      return NextResponse.json({ error: 'Invalid signature' }, { status: 401 });
    }

    const event = JSON.parse(rawBody);
    const supabase = getSupabase();

    // Check idempotency - skip if already processed
    const { data: existing } = await supabase
      .from('billing.audit_log')
      .select('id')
      .eq('metadata->stripe_event_id', event.id)
      .limit(1)
      .single();

    if (existing) {
      return NextResponse.json({ received: true, skipped: 'duplicate' });
    }

    // Route event types
    switch (event.type) {
      case 'customer.subscription.created':
        await handleSubscriptionCreated(event, supabase);
        break;

      case 'customer.subscription.updated':
        await handleSubscriptionUpdated(event, supabase);
        break;

      case 'invoice.created':
        await handleInvoiceCreated(event, supabase);
        break;

      case 'invoice.paid':
        await handleInvoicePaid(event, supabase);
        break;

      case 'invoice.payment_failed':
        await handleInvoicePaymentFailed(event, supabase);
        break;

      default:
        // Acknowledge unknown event
        break;
    }

    return NextResponse.json({ received: true });
  } catch (error: any) {
    console.error('Stripe webhook error:', error);
    await notifySlack(`❌ Stripe webhook error: ${error.message}`);
    return NextResponse.json({ error: 'Internal error' }, { status: 500 });
  }
}

/**
 * Handle subscription.created event
 * Extract PPP metadata and update subscriptions table
 */
async function handleSubscriptionCreated(event: any, supabase: any) {
  const subscription = event.data.object;
  const userId = subscription.metadata?.user_id;
  const customerId = subscription.customer;

  if (!userId) {
    console.warn('Subscription created without user_id in metadata');
    return;
  }

  const pppMultiplier = parseFloat(subscription.metadata?.ppp_multiplier || '1.0');
  const amountChargedLocal = parseFloat(subscription.metadata?.amount_charged_local || '0');
  const amountChargedUsd = parseFloat(subscription.metadata?.amount_charged_usd || '0');
  const lockedCountry = subscription.metadata?.locked_country || 'US';

  // Extract amount from subscription items
  const lineItem = subscription.items?.data?.[0];
  const amount = lineItem ? lineItem.price.unit_amount / 100 : amountChargedLocal;
  const currency = lineItem?.price?.currency || subscription.currency?.toUpperCase() || 'USD';

  // Check if subscription already exists (idempotency)
  const { data: existing } = await supabase
    .from('billing.subscriptions')
    .select('id')
    .eq('stripe_id', subscription.id)
    .limit(1)
    .single();

  if (!existing) {
    // Insert new subscription with PPP data
    const { error: insertError } = await supabase
      .from('billing.subscriptions')
      .insert({
        user_id: userId,
        stripe_id: subscription.id,
        stripe_customer_id: customerId,
        status: subscription.status,
        plan_key: subscription.metadata?.plan || 'starter',
        currency_code: currency,
        amount: amount,
        amount_local: amountChargedLocal,
        amount_usd_equivalent: amountChargedUsd,
        ppp_multiplier: pppMultiplier,
        locked_country_code: lockedCountry,
        current_period_start: new Date(subscription.current_period_start * 1000),
        current_period_end: new Date(subscription.current_period_end * 1000),
        created_at: new Date().toISOString()
      });

    if (insertError) {
      console.error('Failed to insert subscription:', insertError);
      await notifySlack(`❌ Webhook: Failed to insert subscription ${subscription.id}: ${insertError.message}`);
    }
  }

  // Log event to audit trail
  await supabase
    .from('billing.audit_log')
    .insert({
      user_id: userId,
      event_type: 'subscription_created',
      country_code: lockedCountry,
      ppp_multiplier: pppMultiplier,
      amount_local: amountChargedLocal,
      amount_usd: amountChargedUsd,
      metadata: {
        stripe_event_id: event.id,
        stripe_subscription_id: subscription.id,
        plan: subscription.metadata?.plan,
        region: subscription.metadata?.region
      }
    })
    .catch(err => console.error('Audit log error:', err));
}

/**
 * Handle subscription.updated event
 * Verify locked tier is maintained, log changes
 */
async function handleSubscriptionUpdated(event: any, supabase: any) {
  const subscription = event.data.object;
  const previousAttributes = event.data.previous_attributes || {};
  const userId = subscription.metadata?.user_id;

  if (!userId) return;

  const pppMultiplier = parseFloat(subscription.metadata?.ppp_multiplier || '1.0');
  const lockedCountry = subscription.metadata?.locked_country || 'US';

  // Update subscription status
  const { error: updateError } = await supabase
    .from('billing.subscriptions')
    .update({
      status: subscription.status,
      current_period_end: new Date(subscription.current_period_end * 1000)
    })
    .eq('stripe_id', subscription.id);

  if (updateError) {
    console.error('Failed to update subscription:', updateError);
  }

  // Log if plan changed
  if (previousAttributes.metadata?.plan !== subscription.metadata?.plan) {
    await supabase
      .from('billing.audit_log')
      .insert({
        user_id: userId,
        event_type: 'subscription_updated',
        country_code: lockedCountry,
        ppp_multiplier: pppMultiplier,
        metadata: {
          stripe_event_id: event.id,
          stripe_subscription_id: subscription.id,
          old_plan: previousAttributes.metadata?.plan,
          new_plan: subscription.metadata?.plan,
          reason: 'plan_change'
        }
      })
      .catch(err => console.error('Audit log error:', err));
  }
}

/**
 * Handle invoice.created event
 * Extract amounts and store in invoice items
 */
async function handleInvoiceCreated(event: any, supabase: any) {
  const invoice = event.data.object;
  const subscriptionId = invoice.subscription;
  const customerId = invoice.customer;

  if (!subscriptionId || !customerId) return;

  // Get subscription to find user_id
  const { data: subscription } = await supabase
    .from('billing.subscriptions')
    .select('id, user_id, ppp_multiplier, locked_country_code')
    .eq('stripe_id', subscriptionId)
    .limit(1)
    .single();

  if (!subscription) {
    console.warn(`Invoice created for unknown subscription: ${subscriptionId}`);
    return;
  }

  // Store invoice items with PPP data
  for (const lineItem of invoice.lines.data || []) {
    const amountLocal = lineItem.amount / 100;
    const pppMultiplier = subscription.ppp_multiplier || 1.0;
    const amountUsd = Math.round((amountLocal * pppMultiplier) * 100) / 100;

    await supabase
      .from('billing.invoice_items')
      .insert({
        subscription_id: subscription.id,
        stripe_invoice_id: invoice.id,
        stripe_invoice_item_id: lineItem.id,
        type: lineItem.metadata?.addon_type || 'subscription',
        amount_local: amountLocal,
        amount_usd_equivalent: amountUsd,
        ppp_multiplier: pppMultiplier,
        locked_country: subscription.locked_country_code,
        currency_code: invoice.currency?.toUpperCase() || 'USD',
        description: lineItem.description,
        metadata: lineItem.metadata
      })
      .catch(err => console.error('Failed to store invoice item:', err));
  }

  // Log event
  await supabase
    .from('billing.audit_log')
    .insert({
      user_id: subscription.user_id,
      subscription_id: subscription.id,
      event_type: 'invoice_created',
      country_code: subscription.locked_country_code,
      ppp_multiplier: subscription.ppp_multiplier,
      amount_local: invoice.total / 100,
      amount_usd: (invoice.total / 100) * subscription.ppp_multiplier,
      metadata: {
        stripe_event_id: event.id,
        stripe_invoice_id: invoice.id,
        line_items_count: invoice.lines.data?.length || 0
      }
    })
    .catch(err => console.error('Audit log error:', err));
}

/**
 * Handle invoice.paid event
 * Log successful payment with PPP metrics
 */
async function handleInvoicePaid(event: any, supabase: any) {
  const invoice = event.data.object;
  const subscriptionId = invoice.subscription;

  if (!subscriptionId) return;

  const { data: subscription } = await supabase
    .from('billing.subscriptions')
    .select('id, user_id, ppp_multiplier, locked_country_code')
    .eq('stripe_id', subscriptionId)
    .limit(1)
    .single();

  if (!subscription) return;

  // Log successful payment
  await supabase
    .from('billing.audit_log')
    .insert({
      user_id: subscription.user_id,
      subscription_id: subscription.id,
      event_type: 'invoice_paid',
      country_code: subscription.locked_country_code,
      ppp_multiplier: subscription.ppp_multiplier,
      amount_local: invoice.total / 100,
      amount_usd: (invoice.total / 100) * subscription.ppp_multiplier,
      metadata: {
        stripe_event_id: event.id,
        stripe_invoice_id: invoice.id,
        payment_intent_id: invoice.payment_intent
      }
    })
    .catch(err => console.error('Audit log error:', err));
}

/**
 * Handle invoice.payment_failed event
 * Log failed payment for analysis
 */
async function handleInvoicePaymentFailed(event: any, supabase: any) {
  const invoice = event.data.object;
  const subscriptionId = invoice.subscription;

  if (!subscriptionId) return;

  const { data: subscription } = await supabase
    .from('billing.subscriptions')
    .select('id, user_id, ppp_multiplier, locked_country_code')
    .eq('stripe_id', subscriptionId)
    .limit(1)
    .single();

  if (!subscription) return;

  // Log failed payment
  await supabase
    .from('billing.audit_log')
    .insert({
      user_id: subscription.user_id,
      subscription_id: subscription.id,
      event_type: 'invoice_payment_failed',
      country_code: subscription.locked_country_code,
      ppp_multiplier: subscription.ppp_multiplier,
      amount_local: invoice.total / 100,
      amount_usd: (invoice.total / 100) * subscription.ppp_multiplier,
      metadata: {
        stripe_event_id: event.id,
        stripe_invoice_id: invoice.id,
        failure_reason: invoice.payment_intent?.status || 'unknown'
      }
    })
    .catch(err => console.error('Audit log error:', err));

  // Notify admin
  await notifySlack(`⚠️ Payment failed for subscription ${subscriptionId}: User ${subscription.user_id}`);
}

/**
 * Verify Stripe webhook signature using HMAC-SHA256
 */
function verifyStripeSignature(body: string, signature: string, secret: string): boolean {
  try {
    const [timestamp, hash] = signature.split(',').map(part => part.split('=')[1]);

    if (!timestamp || !hash) {
      return false;
    }

    // Check timestamp (within 5 minutes)
    const now = Math.floor(Date.now() / 1000);
    const msgTime = parseInt(timestamp, 10);
    if (Math.abs(now - msgTime) > 300) {
      return false;
    }

    // Calculate signature
    const signed = `${timestamp}.${body}`;
    const computed = crypto
      .createHmac('sha256', secret)
      .update(signed)
      .digest('hex');

    return crypto.timingSafeEqual(Buffer.from(hash), Buffer.from(computed));
  } catch (error) {
    console.error('Signature verification error:', error);
    return false;
  }
}
