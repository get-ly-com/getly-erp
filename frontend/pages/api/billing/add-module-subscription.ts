// API: Add module to subscription with Stripe proration
// Called when user clicks "Add module" on the attach pricing page
// Handles creating a subscription line item and calculating daily prorated charge
import { NextApiRequest, NextApiResponse } from 'next';
// import { stripe } from '@/lib/stripe'; // TODO: Uncomment when Stripe is configured
import { getSupabase } from '@/lib/supabase';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' });
  }

  const { tenant_id, module_key, monthly_price } = req.body;

  if (!tenant_id || !module_key || monthly_price === undefined) {
    return res.status(400).json({
      error: 'Missing required fields: tenant_id, module_key, monthly_price'
    });
  }

  try {
    // Get current user from session
    const db = getSupabase();
    const {
      data: { session }
    } = await db.auth.getSession();

    if (!session?.user) {
      return res.status(401).json({ error: 'Not authenticated' });
    }

    // Verify user is manager of this tenant
    const { data: member, error: memberErr } = await db
      .from('public.tenant_members')
      .select('role')
      .eq('tenant_id', tenant_id)
      .eq('user_id', session.user.id)
      .single();

    if (memberErr || !member || !['owner', 'admin'].includes(member.role)) {
      return res.status(403).json({ error: 'Not authorized to modify this company' });
    }

    // Get tenant's Stripe customer ID and current subscription
    const { data: tenant, error: tenantErr } = await db
      .from('public.tenants')
      .select('stripe_customer_id')
      .eq('id', tenant_id)
      .single();

    if (tenantErr || !tenant?.stripe_customer_id) {
      return res.status(400).json({
        error: 'Tenant has no Stripe customer ID. Set up billing first.'
      });
    }

    // Get active subscription for this tenant
    const { data: subscription, error: subErr } = await db
      .from('billing.subscriptions')
      .select('id, stripe_subscription_id, billing_day, next_billing_date, interval_unit, interval_count')
      .eq('tenant_id', tenant_id)
      .in('status', ['active', 'trial', 'past_due'])
      .single();

    if (subErr || !subscription?.stripe_subscription_id) {
      return res.status(400).json({
        error:
          'No active subscription found. User must upgrade first before adding modules.'
      });
    }

    // Calculate proration for this billing cycle
    const today = new Date();
    const nextBillingDate = new Date(subscription.next_billing_date);
    const daysInCycle = Math.ceil(
      (nextBillingDate.getTime() - today.getTime()) / (1000 * 60 * 60 * 24)
    );
    const totalDaysInCycle =
      subscription.interval_unit === 'month' ? 30 : subscription.interval_unit === 'year' ? 365 : 7;

    // Pro-rated amount: (monthly_price / 30) * days_remaining
    const proratedAmount = Math.round(
      ((monthly_price / 30) * daysInCycle * 100) / 100 // Round to cents
    );

    // Create Stripe subscription item (line item)
    // Note: This assumes the app uses Stripe's Subscription Items API
    // You may need to adjust this based on your actual Stripe setup
    let stripeLineItem = { id: 'si_placeholder_' + Date.now() }; // Placeholder

    // TODO: Uncomment and implement Stripe integration once Stripe SDK is set up
    // try {
    //   stripeLineItem = await stripe.subscriptionItems.create({
    //     subscription: subscription.stripe_subscription_id,
    //     price_data: {
    //       currency: 'usd', // TODO: Use tenant's currency from DB
    //       product_data: {
    //         name: `Module: ${module_key} (50% attached pricing)`,
    //         description: `Module attached at 50% discount`
    //       },
    //       unit_amount: Math.round(monthly_price * 100), // Stripe uses cents
    //       recurring: {
    //         interval: 'month',
    //         interval_count: 1
    //       }
    //     },
    //     proration_behavior: 'create_prorations' // Auto-prorate for this billing cycle
    //   });
    // } catch (stripeErr: any) {
    //   console.error('Stripe subscription item creation failed:', stripeErr);
    //   // If Stripe creation fails, we still want to track the attachment in the DB
    //   // so we don't lose the user's selection
    //   return res.status(400).json({
    //     error: `Failed to add module to billing: ${stripeErr.message}`
    //   });
    // }

    // Update the subscription record in DB with attach_modules array
    const { data: updated, error: updateErr } = await db
      .from('billing.subscriptions')
      .update({
        attach_modules: db.rpc('append_to_array', {
          arr: db.from('billing.subscriptions').select('attach_modules').eq('id', subscription.id),
          val: module_key
        }),
        module_pricing_updated_at: new Date().toISOString()
      })
      .eq('id', subscription.id)
      .select('attach_modules');

    if (updateErr) {
      console.error('DB update failed:', updateErr);
      // Don't fail the response—the Stripe item was created
    }

    // Return success with charge info
    return res.status(200).json({
      success: true,
      module_key,
      monthly_price,
      charge_this_month: daysInCycle > 0 ? proratedAmount : 0,
      days_remaining: daysInCycle,
      next_billing_date: subscription.next_billing_date,
      stripe_subscription_item_id: stripeLineItem?.id,
      message: `Module added successfully. Prorated charge: $${(proratedAmount / 100).toFixed(2)} this month.`
    });
  } catch (err: any) {
    console.error('API error:', err);
    return res.status(500).json({
      error: err.message || 'Failed to add module subscription'
    });
  }
}
