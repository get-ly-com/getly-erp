import { NextRequest, NextResponse } from 'next/server';
import { getSupabase } from '@/lib/supabase';
import { notifySlack } from '@/lib/slack';
import crypto from 'crypto';

export const config = { runtime: 'nodejs' };

interface UpgradePlanRequest {
  plan: string;
  apply_to_attach_modules?: boolean;
}

/**
 * POST /api/billing/upgrade-plan
 * Upgrade plan or add modules with PPP-adjusted pricing
 *
 * Request body:
 * - plan (string): Module/plan name to add
 * - apply_to_attach_modules (boolean): Whether PPP applies to this addon
 *
 * Flow:
 * 1. Get user's locked tier (prevents post-purchase switching)
 * 2. Get PPP-adjusted addon pricing
 * 3. Create Stripe invoice item in local currency
 * 4. Update subscription.attach_modules_charged
 * 5. Return charge details
 */
export default async function handler(req: NextRequest) {
  if (req.method !== 'POST') {
    return NextResponse.json({ error: 'Method not allowed' }, { status: 405 });
  }

  try {
    const body = await req.json() as UpgradePlanRequest;
    const { plan, apply_to_attach_modules } = body;

    if (!plan) {
      return NextResponse.json(
        { error: 'Missing plan' },
        { status: 400 }
      );
    }

    // Get user session
    const supabase = getSupabase();
    const { data: { session }, error: sessionError } = await supabase.auth.getSession();
    if (sessionError || !session?.user) {
      return NextResponse.json(
        { error: 'User not authenticated' },
        { status: 401 }
      );
    }

    const userId = session.user.id;

    // STEP 1: Get user's locked tier
    const { data: lockedTier, error: tierError } = await supabase
      .rpc('get_user_locked_tier', {
        p_user_id: userId
      });

    if (tierError || !lockedTier) {
      return NextResponse.json(
        { error: 'User not subscribed or locked tier not found' },
        { status: 404 }
      );
    }

    // Get user's subscription
    const { data: subscription, error: subError } = await supabase
      .from('billing.subscriptions')
      .select('*')
      .eq('user_id', userId)
      .eq('status', 'active')
      .order('created_at', { ascending: false })
      .limit(1)
      .single();

    if (subError || !subscription) {
      return NextResponse.json(
        { error: 'No active subscription found' },
        { status: 404 }
      );
    }

    // STEP 2: Get PPP-adjusted addon pricing
    const { data: pricing, error: pricingError } = await supabase
      .rpc('get_plan_pricing_with_ppp', {
        p_user_id: userId,
        p_country_code: lockedTier.locked_country_code,
        p_plan_key: plan.toLowerCase()
      });

    if (pricingError || !pricing) {
      return NextResponse.json(
        { error: `Module pricing not found for ${plan}` },
        { status: 404 }
      );
    }

    // Check if PPP applies to modules
    if (!apply_to_attach_modules && !pricing.apply_to_attach_modules) {
      return NextResponse.json(
        { error: 'PPP pricing not enabled for module upgrades in this region' },
        { status: 400 }
      );
    }

    const pppMultiplier = parseFloat(pricing.ppp_multiplier);
    if (isNaN(pppMultiplier) || pppMultiplier < 0.05 || pppMultiplier > 1.0) {
      return NextResponse.json(
        { error: 'Invalid PPP multiplier' },
        { status: 400 }
      );
    }

    const amountLocal = Number(pricing.amount);
    const amountUsd = Math.round((amountLocal * pppMultiplier) * 100) / 100;
    const amountCents = Math.round(amountLocal * 100);

    // Get Stripe keys
    const stripeSecretKey = process.env.STRIPE_SECRET_KEY;
    if (!stripeSecretKey) {
      throw new Error('Stripe secret key not configured');
    }

    // STEP 3: Create Stripe invoice item
    const idempotencyKey = crypto
      .createHash('sha256')
      .update(`${userId}:${plan}:${Date.now()}`)
      .digest('hex');

    const invoiceItemResponse = await fetch('https://api.stripe.com/v1/invoice_items', {
      method: 'POST',
      headers: {
        'Authorization': `Bearer ${stripeSecretKey}`,
        'Content-Type': 'application/x-www-form-urlencoded',
        'Idempotency-Key': idempotencyKey
      },
      body: new URLSearchParams({
        'customer': subscription.stripe_customer_id || userId,
        'amount': String(amountCents),
        'currency': pricing.currency.toLowerCase(),
        'description': `Module: ${plan}`,
        'metadata[addon_type]': 'module',
        'metadata[ppp_multiplier]': String(pppMultiplier),
        'metadata[locked_country]': lockedTier.locked_country_code,
        'metadata[user_id]': userId
      }).toString()
    });

    if (!invoiceItemResponse.ok) {
      const error = await invoiceItemResponse.json();
      throw new Error(`Stripe error: ${error.error?.message || 'Unknown error'}`);
    }

    const invoiceItem = await invoiceItemResponse.json();

    // STEP 4: Update subscription addon charges
    const newChargesTotal = (subscription.attach_modules_charged || 0) + amountLocal;
    const { error: updateError } = await supabase
      .from('billing.subscriptions')
      .update({
        attach_modules_charged: newChargesTotal
      })
      .eq('id', subscription.id);

    if (updateError) {
      console.error('Failed to update subscription charges:', updateError);
    }

    // Log addon charge
    await supabase
      .from('billing.audit_log')
      .insert({
        user_id: userId,
        subscription_id: subscription.id,
        event_type: 'addon_created',
        country_code: lockedTier.locked_country_code,
        ppp_multiplier: pppMultiplier,
        amount_local: amountLocal,
        amount_usd: amountUsd,
        metadata: {
          stripe_invoice_item_id: invoiceItem.id,
          plan: plan,
          region: pricing.region
        }
      })
      .catch(err => console.error('Audit log error:', err));

    // Store invoice item details
    await supabase
      .from('billing.invoice_items')
      .insert({
        subscription_id: subscription.id,
        stripe_invoice_item_id: invoiceItem.id,
        type: 'module',
        amount_local: amountLocal,
        amount_usd_equivalent: amountUsd,
        ppp_multiplier: pppMultiplier,
        locked_country: lockedTier.locked_country_code,
        currency_code: pricing.currency,
        description: `Module: ${plan}`
      })
      .catch(err => console.error('Failed to store invoice item:', err));

    return NextResponse.json({
      invoice_item_id: invoiceItem.id,
      amount_local: amountLocal,
      amount_usd_equivalent: amountUsd,
      ppp_multiplier: pppMultiplier,
      locked_country: lockedTier.locked_country_code,
      currency: pricing.currency,
      status: 'pending_invoice'
    });
  } catch (error: any) {
    console.error('Upgrade plan error:', error);
    await notifySlack(`❌ Upgrade plan error: ${error.message}`);
    return NextResponse.json(
      { error: error.message || 'Failed to upgrade plan' },
      { status: 500 }
    );
  }
}
