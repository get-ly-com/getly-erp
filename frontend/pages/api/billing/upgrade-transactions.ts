import { NextRequest, NextResponse } from 'next/server';
import { getSupabase } from '@/lib/supabase';
import { notifySlack } from '@/lib/slack';
import crypto from 'crypto';

export const config = { runtime: 'nodejs' };

interface UpgradeTransactionsRequest {
  quantity: number;
  apply_to_transaction_upgrades?: boolean;
}

const TRANSACTION_UNIT_PRICE_LOCAL = 0.001; // $0.001 per transaction in US tier
const MAX_TRANSACTION_QUANTITY = 100000;

/**
 * POST /api/billing/upgrade-transactions
 * Buy additional transaction packs with PPP-adjusted pricing
 *
 * Request body:
 * - quantity (number): Number of transactions to add (1-100,000)
 * - apply_to_transaction_upgrades (boolean): Whether PPP applies
 *
 * Flow:
 * 1. Get user's locked tier
 * 2. Calculate PPP-adjusted transaction price
 * 3. Create Stripe invoice item
 * 4. Update subscription.transaction_upgrade_charged
 * 5. Return charge details
 */
export default async function handler(req: NextRequest) {
  if (req.method !== 'POST') {
    return NextResponse.json({ error: 'Method not allowed' }, { status: 405 });
  }

  try {
    const body = await req.json() as UpgradeTransactionsRequest;
    const { quantity, apply_to_transaction_upgrades } = body;

    if (!quantity || typeof quantity !== 'number') {
      return NextResponse.json(
        { error: 'Missing or invalid quantity' },
        { status: 400 }
      );
    }

    if (quantity <= 0 || quantity > MAX_TRANSACTION_QUANTITY) {
      return NextResponse.json(
        { error: `Quantity must be between 1 and ${MAX_TRANSACTION_QUANTITY}` },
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

    // Check if PPP applies to transaction upgrades
    const { data: pricingTier, error: tierPricingError } = await supabase
      .from('sysadmin.pricing_tiers')
      .select('apply_to_transaction_upgrades, local_currency, local_price, ppp_multiplier')
      .eq('country_code', lockedTier.locked_country_code)
      .eq('plan_key', 'starter')
      .limit(1)
      .single();

    if (tierPricingError || !pricingTier) {
      return NextResponse.json(
        { error: 'Pricing tier not found' },
        { status: 404 }
      );
    }

    if (!apply_to_transaction_upgrades && !pricingTier.apply_to_transaction_upgrades) {
      return NextResponse.json(
        { error: 'Transaction upgrades not enabled for this region' },
        { status: 400 }
      );
    }

    const pppMultiplier = parseFloat(pricingTier.ppp_multiplier as string);
    if (isNaN(pppMultiplier) || pppMultiplier < 0.05 || pppMultiplier > 1.0) {
      return NextResponse.json(
        { error: 'Invalid PPP multiplier' },
        { status: 400 }
      );
    }

    // STEP 2: Calculate PPP-adjusted transaction price
    // Base: $0.001 per transaction in US tier (1.0x multiplier)
    const amountLocalPerTransaction = TRANSACTION_UNIT_PRICE_LOCAL * pppMultiplier;
    const amountLocal = Math.round((amountLocalPerTransaction * quantity) * 100) / 100;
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
      .update(`${userId}:transactions:${quantity}:${Date.now()}`)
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
        'currency': pricingTier.local_currency.toLowerCase(),
        'description': `Transaction pack: +${quantity.toLocaleString()} transactions`,
        'metadata[addon_type]': 'transaction',
        'metadata[quantity]': String(quantity),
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

    // STEP 4: Update subscription transaction charges
    const newChargesTotal = (subscription.transaction_upgrade_charged || 0) + amountLocal;
    const { error: updateError } = await supabase
      .from('billing.subscriptions')
      .update({
        transaction_upgrade_charged: newChargesTotal
      })
      .eq('id', subscription.id);

    if (updateError) {
      console.error('Failed to update subscription transaction charges:', updateError);
    }

    // Log transaction upgrade
    await supabase
      .from('billing.audit_log')
      .insert({
        user_id: userId,
        subscription_id: subscription.id,
        event_type: 'transaction_upgrade',
        country_code: lockedTier.locked_country_code,
        ppp_multiplier: pppMultiplier,
        amount_local: amountLocal,
        amount_usd: amountUsd,
        metadata: {
          stripe_invoice_item_id: invoiceItem.id,
          quantity: quantity,
          region: lockedTier.locked_region
        }
      })
      .catch(err => console.error('Audit log error:', err));

    // Store invoice item details
    await supabase
      .from('billing.invoice_items')
      .insert({
        subscription_id: subscription.id,
        stripe_invoice_item_id: invoiceItem.id,
        type: 'transaction',
        amount_local: amountLocal,
        amount_usd_equivalent: amountUsd,
        ppp_multiplier: pppMultiplier,
        locked_country: lockedTier.locked_country_code,
        currency_code: pricingTier.local_currency,
        description: `Transaction pack: +${quantity.toLocaleString()} transactions`,
        metadata: { quantity }
      })
      .catch(err => console.error('Failed to store invoice item:', err));

    return NextResponse.json({
      invoice_item_id: invoiceItem.id,
      quantity: quantity,
      amount_local: amountLocal,
      amount_usd_equivalent: amountUsd,
      amount_per_transaction_local: amountLocalPerTransaction,
      ppp_multiplier: pppMultiplier,
      locked_country: lockedTier.locked_country_code,
      currency: pricingTier.local_currency,
      status: 'pending_invoice'
    });
  } catch (error: any) {
    console.error('Upgrade transactions error:', error);
    await notifySlack(`❌ Upgrade transactions error: ${error.message}`);
    return NextResponse.json(
      { error: error.message || 'Failed to upgrade transactions' },
      { status: 500 }
    );
  }
}
