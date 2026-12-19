import { NextRequest, NextResponse } from 'next/server';
import { getSupabase } from '@/lib/supabase';

export const config = { runtime: 'nodejs' };

/**
 * GET /api/pricing?country=US&plan=starter
 * Returns pricing for a specific country and plan
 *
 * Query params:
 * - country (required): ISO 3166-1 alpha-2 country code (e.g., 'US', 'AE', 'IN')
 * - plan (optional): Plan key (free, starter, pro, enterprise). If omitted, returns all plans.
 *
 * Response: { country_code, plan_key, currency, amount, ppp_multiplier, region, label }
 */
export default async function handler(req: NextRequest) {
  if (req.method !== 'GET') {
    return NextResponse.json({ error: 'Method not allowed' }, { status: 405 });
  }

  try {
    const { searchParams } = new URL(req.url);
    const country = searchParams.get('country')?.toUpperCase() || 'US';
    const plan = searchParams.get('plan')?.toLowerCase();

    const supabase = getSupabase();

    if (plan) {
      // Get pricing for specific plan
      const { data, error } = await supabase
        .rpc('get_plan_price_by_country', {
          p_country_code: country,
          p_plan_key: plan
        });

      if (error) throw error;
      return NextResponse.json(data);
    } else {
      // Get all pricing for country
      const { data, error } = await supabase
        .rpc('get_all_pricing_by_country', {
          p_country_code: country
        });

      if (error) throw error;
      return NextResponse.json(data || []);
    }
  } catch (error: any) {
    console.error('Pricing API error:', error);
    return NextResponse.json(
      { error: error.message || 'Failed to fetch pricing' },
      { status: 500 }
    );
  }
}
