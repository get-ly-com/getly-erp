import { NextRequest, NextResponse } from 'next/server';
import { getSupabase } from '@/lib/supabase';
import { notifySlack } from '@/lib/slack';
import crypto from 'crypto';

export const config = { runtime: 'nodejs' };

interface CheckoutRequest {
  plan: string;
  country: string;
  successUrl: string;
  cancelUrl: string;
}

/**
 * POST /api/stripe-checkout-ppp
 * Enhanced Stripe Checkout with PPP tracking, country tier lock-in
 *
 * Request body:
 * - plan (string): Plan key (starter, pro, enterprise)
 * - country (string): ISO country code
 * - successUrl (string): URL to redirect on success
 * - cancelUrl (string): URL to redirect on cancel
 *
 * Flow:
 * 1. Lock user to country tier (prevents arbitrage)
 * 2. Get PPP-adjusted pricing
 * 3. Create Stripe checkout with PPP metadata
 * 4. Store session with PPP details
 */
export default async function handler(req: NextRequest) {
  if (req.method !== 'POST') {
    return NextResponse.json({ error: 'Method not allowed' }, { status: 405 });
  }

  try {
    const body = await req.json() as CheckoutRequest;
    const { plan, country, successUrl, cancelUrl } = body;

    if (!plan || !country) {
      return NextResponse.json(
        { error: 'Missing plan or country' },
        { status: 400 }
      );
    }

    // Get Supabase + user session
    const supabase = getSupabase();
    const { data: { session }, error: sessionError } = await supabase.auth.getSession();
    if (sessionError || !session?.user) {
      return NextResponse.json(
        { error: 'User not authenticated' },
        { status: 401 }
      );
    }

    const userId = session.user.id;
    const userEmail = session.user.email || `user-${userId}@erpjoy.local`;
    const clientIp = req.headers.get('x-forwarded-for')?.split(',')[0] || req.headers.get('cf-connecting-ip') || 'unknown';

    // STEP 1: Lock user to country tier (prevents arbitrage)
    const { data: lockResult, error: lockError } = await supabase
      .rpc('lock_user_to_country_tier', {
        p_user_id: userId,
        p_country_code: country.toUpperCase(),
        p_ip_address: clientIp
      });

    if (lockError) {
      console.error('PPP tier lock error:', lockError);
      await notifySlack(`⚠️ Stripe PPP: Failed to lock user ${userId} to country ${country}: ${lockError.message}`);
      // Don't fail - continue with provided country
    }

    // STEP 2: Get PPP-adjusted pricing
    const { data: pricing, error: pricingError } = await supabase
      .rpc('get_plan_pricing_with_ppp', {
        p_user_id: userId,
        p_country_code: country.toUpperCase(),
        p_plan_key: plan.toLowerCase()
      });

    if (pricingError || !pricing) {
      const errorMsg = `Failed to get PPP pricing for ${country}/${plan}`;
      console.error(errorMsg, pricingError);
      await notifySlack(`❌ Stripe PPP: ${errorMsg}`);
      throw new Error(errorMsg);
    }

    // Don't allow checkout for free plan
    if (Number(pricing.amount) === 0) {
      return NextResponse.json(
        { error: 'Free plan does not require payment' },
        { status: 400 }
      );
    }

    // Validate PPP multiplier range [0.05, 1.0]
    const pppMultiplier = parseFloat(pricing.ppp_multiplier);
    if (isNaN(pppMultiplier) || pppMultiplier < 0.05 || pppMultiplier > 1.0) {
      await notifySlack(`⚠️ Stripe PPP: Invalid PPP multiplier ${pppMultiplier} for ${country}`);
      throw new Error('Invalid PPP multiplier');
    }

    // Calculate USD equivalent
    const localPrice = Number(pricing.amount);
    const amountUsdEquivalent = Math.round((localPrice * pppMultiplier) * 100) / 100;

    // Get Stripe secret key
    const stripeSecretKey = process.env.STRIPE_SECRET_KEY;
    if (!stripeSecretKey) {
      throw new Error('Stripe secret key not configured');
    }

    // STEP 3: Create Stripe checkout session with PPP metadata
    const stripeResponse = await fetch('https://api.stripe.com/v1/checkout/sessions', {
      method: 'POST',
      headers: {
        'Authorization': `Bearer ${stripeSecretKey}`,
        'Content-Type': 'application/x-www-form-urlencoded'
      },
      body: new URLSearchParams({
        'payment_method_types[]': 'card',
        'line_items[0][price_data][currency]': pricing.currency.toLowerCase(),
        'line_items[0][price_data][unit_amount]': String(Math.round(localPrice * 100)),
        'line_items[0][price_data][product_data][name]': `${pricing.label} Plan - ErpJoy`,
        'line_items[0][price_data][product_data][description]': `${pricing.label} plan subscription`,
        'line_items[0][quantity]': '1',
        'mode': 'subscription',
        'billing_address_collection': 'required',
        'customer_email': userEmail,
        'success_url': successUrl,
        'cancel_url': cancelUrl,
        'metadata[user_id]': userId,
        'metadata[plan]': plan,
        'metadata[country]': country.toUpperCase(),
        'metadata[currency]': pricing.currency,
        'metadata[ppp_multiplier]': String(pppMultiplier),
        'metadata[amount_charged_local]': String(localPrice),
        'metadata[amount_charged_usd]': String(amountUsdEquivalent),
        'metadata[region]': pricing.region,
        'metadata[locked_country]': pricing.country_code
      }).toString()
    });

    if (!stripeResponse.ok) {
      const error = await stripeResponse.json();
      throw new Error(`Stripe error: ${error.error?.message || 'Unknown error'}`);
    }

    const checkoutSession = await stripeResponse.json();

    // STEP 4: Store session metadata in database
    if (checkoutSession.id) {
      const { error: insertError } = await supabase
        .from('billing_sessions')
        .insert({
          stripe_session_id: checkoutSession.id,
          user_id: userId,
          plan_key: plan,
          country_code: pricing.country_code,
          currency_code: pricing.currency,
          ppp_multiplier: pppMultiplier,
          amount: localPrice,
          amount_usd_equivalent: amountUsdEquivalent,
          locked_country_code: pricing.country_code,
          created_at: new Date().toISOString()
        });

      if (insertError) {
        console.error('Failed to store billing session:', insertError);
        // Don't fail - Stripe session created successfully
      }
    }

    // Log successful checkout creation
    await supabase
      .from('billing.audit_log')
      .insert({
        user_id: userId,
        event_type: 'subscription_created',
        country_code: pricing.country_code,
        ppp_multiplier: pppMultiplier,
        amount_local: localPrice,
        amount_usd: amountUsdEquivalent,
        metadata: {
          stripe_session_id: checkoutSession.id,
          plan: plan,
          region: pricing.region
        }
      })
      .catch(err => console.error('Audit log error:', err));

    return NextResponse.json(checkoutSession);
  } catch (error: any) {
    console.error('Stripe PPP checkout error:', error);
    await notifySlack(`❌ Stripe checkout error: ${error.message}`);
    return NextResponse.json(
      { error: error.message || 'Failed to create checkout session' },
      { status: 500 }
    );
  }
}
