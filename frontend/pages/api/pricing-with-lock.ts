import { NextRequest, NextResponse } from 'next/server';
import { getSupabase } from '@/lib/supabase';

export const config = { runtime: 'nodejs' };

/**
 * GET /api/pricing-with-lock?country=US&plan=starter&userId=xxx
 * Returns pricing for a country and plan, respecting user's locked tier (if any)
 *
 * Query params:
 * - country (required): ISO 3166-1 alpha-2 country code (e.g., 'US', 'AE', 'IN')
 * - plan (required): Plan key (free, starter, pro, enterprise)
 * - userId (required): User ID to check for locked tier
 *
 * Response: { country_code, plan_key, currency, amount, ppp_multiplier, region, label, is_locked, apply_to_attach_modules, apply_to_transaction_upgrades }
 */
export default async function handler(req: NextRequest) {
  if (req.method !== 'GET') {
    return NextResponse.json({ error: 'Method not allowed' }, { status: 405 });
  }

  try {
    const { searchParams } = new URL(req.url);
    const country = searchParams.get('country')?.toUpperCase() || 'US';
    const plan = searchParams.get('plan')?.toLowerCase() || 'starter';
    const userId = searchParams.get('userId');

    if (!userId) {
      return NextResponse.json(
        { error: 'userId is required' },
        { status: 400 }
      );
    }

    const supabase = getSupabase();

    // Get pricing with PPP lock-in check
    const { data, error } = await supabase
      .rpc('get_plan_pricing_with_ppp', {
        p_user_id: userId,
        p_country_code: country,
        p_plan_key: plan
      });

    if (error) throw error;
    return NextResponse.json(data);
  } catch (error: any) {
    console.error('Pricing-with-lock API error:', error);
    return NextResponse.json(
      { error: error.message || 'Failed to fetch pricing' },
      { status: 500 }
    );
  }
}
