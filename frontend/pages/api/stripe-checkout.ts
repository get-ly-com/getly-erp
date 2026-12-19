import { NextRequest, NextResponse } from 'next/server';
import { getSupabase } from '@/lib/supabase';

export const config = { runtime: 'nodejs' };

interface CheckoutRequest {
  plan: string;
  country: string;
  successUrl: string;
  cancelUrl: string;
}

/**
 * POST /api/stripe-checkout
 * Creates a Stripe Checkout session with dynamic pricing based on country
 *
 * Request body:
 * - plan (string): Plan key (starter, pro, enterprise)
 * - country (string): ISO country code
 * - successUrl (string): URL to redirect on success
 * - cancelUrl (string): URL to redirect on cancel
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

    // Get pricing for this country and plan
    const supabase = getSupabase();
    const { data: pricing, error: pricingError } = await supabase
      .rpc('get_plan_price_by_country', {
        p_country_code: country.toUpperCase(),
        p_plan_key: plan.toLowerCase()
      });

    if (pricingError || !pricing) {
      throw new Error(`Failed to get pricing: ${pricingError?.message || 'No pricing found'}`);
    }

    // Don't allow checkout for free plan
    if (Number(pricing.amount) === 0) {
      return NextResponse.json(
        { error: 'Free plan does not require payment' },
        { status: 400 }
      );
    }

    // Get Stripe secret key from environment
    const stripeSecretKey = process.env.STRIPE_SECRET_KEY;
    if (!stripeSecretKey) {
      throw new Error('Stripe secret key not configured');
    }

    // Get user session
    const { data: { session }, error: sessionError } = await supabase.auth.getSession();
    if (sessionError || !session?.user) {
      return NextResponse.json(
        { error: 'User not authenticated' },
        { status: 401 }
      );
    }

    const userId = session.user.id;
    const userEmail = session.user.email || `user-${userId}@erpjoy.local`;

    // Call Stripe API to create checkout session
    const stripeResponse = await fetch('https://api.stripe.com/v1/checkout/sessions', {
      method: 'POST',
      headers: {
        'Authorization': `Bearer ${stripeSecretKey}`,
        'Content-Type': 'application/x-www-form-urlencoded'
      },
      body: new URLSearchParams({
        'payment_method_types[]': 'card',
        'line_items[0][price_data][currency]': pricing.currency.toLowerCase(),
        'line_items[0][price_data][unit_amount]': String(Math.round(Number(pricing.amount) * 100)),
        'line_items[0][price_data][product_data][name]': `${pricing.label} Plan - ErpJoy`,
        'line_items[0][price_data][product_data][description]': `${pricing.label} plan subscription for ${pricing.label === 'Free' ? '1 trade' : 'unlimited trades'}`,
        'line_items[0][quantity]': '1',
        'mode': 'subscription',
        'billing_address_collection': 'required',
        'customer_email': userEmail,
        'success_url': successUrl,
        'cancel_url': cancelUrl,
        'subscription_data[items][0][billing_cycle_anchor]': String(Math.floor(Date.now() / 1000)),
        'metadata[user_id]': userId,
        'metadata[plan]': plan,
        'metadata[country]': country.toUpperCase(),
        'metadata[currency]': pricing.currency,
        'metadata[ppp_multiplier]': pricing.ppp_multiplier
      }).toString()
    });

    if (!stripeResponse.ok) {
      const error = await stripeResponse.json();
      throw new Error(`Stripe error: ${error.error?.message || 'Unknown error'}`);
    }

    const checkoutSession = await stripeResponse.json();

    // Store the subscription metadata in database
    if (checkoutSession.id) {
      await supabase
        .from('billing_sessions')
        .insert({
          stripe_session_id: checkoutSession.id,
          user_id: userId,
          plan_key: plan,
          country_code: country.toUpperCase(),
          currency_code: pricing.currency,
          ppp_multiplier: parseFloat(pricing.ppp_multiplier),
          amount: parseFloat(pricing.amount),
          created_at: new Date().toISOString()
        })
        .throwOnError();
    }

    return NextResponse.json(checkoutSession);
  } catch (error: any) {
    console.error('Stripe checkout error:', error);
    return NextResponse.json(
      { error: error.message || 'Failed to create checkout session' },
      { status: 500 }
    );
  }
}
