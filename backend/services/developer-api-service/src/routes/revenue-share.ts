import { Router, Request, Response } from 'express';
import { logger } from '../lib/logger';
import { asyncHandler, createError, ErrorCodes } from '../lib/errors';
import { supabaseAdmin, getRevenueForDeveloper } from '../lib/supabase';

const router = Router();

interface RevenueEntry {
  id: string;
  amount: number;
  revenue_share_percentage: number;
  payout_amount: number;
  transaction_type: string;
  status: string;
  period_start: string;
  period_end: string;
  created_at: string;
  processed_at: string | null;
}

// Revenue share dashboard
router.get(
  '/dashboard',
  asyncHandler(async (req: Request, res: Response) => {
    const developerId = req.developerId!;

    try {
      const { data: revenue, error } = await supabaseAdmin
        .from('revenue_entries')
        .select('*')
        .eq('developer_id', developerId)
        .order('created_at', { ascending: false })
        .limit(1000);

      if (error) {
        throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to fetch revenue data');
      }

      const entries = (revenue || []) as RevenueEntry[];

      // Calculate metrics
      const totalRevenue = entries.reduce((sum, e) => sum + (e.amount || 0), 0);
      const totalPayout = entries.reduce((sum, e) => sum + (e.payout_amount || 0), 0);
      const pendingRevenue = entries
        .filter((e) => e.status === 'pending')
        .reduce((sum, e) => sum + (e.payout_amount || 0), 0);

      const paidRevenue = entries
        .filter((e) => e.status === 'paid')
        .reduce((sum, e) => sum + (e.payout_amount || 0), 0);

      // Breakdown by transaction type
      const breakdown = entries.reduce(
        (acc, e) => {
          if (!acc[e.transaction_type]) {
            acc[e.transaction_type] = 0;
          }
          acc[e.transaction_type] += e.payout_amount || 0;
          return acc;
        },
        {} as Record<string, number>
      );

      // Monthly breakdown
      const monthlyData: Record<string, any> = {};
      entries.forEach((e) => {
        const month = e.period_start.substring(0, 7); // YYYY-MM
        if (!monthlyData[month]) {
          monthlyData[month] = { revenue: 0, payout: 0, count: 0 };
        }
        monthlyData[month].revenue += e.amount || 0;
        monthlyData[month].payout += e.payout_amount || 0;
        monthlyData[month].count += 1;
      });

      res.json({
        totalRevenue,
        totalPayout,
        pendingRevenue,
        paidRevenue,
        averageSharePercentage:
          entries.length > 0
            ? entries.reduce((sum, e) => sum + (e.revenue_share_percentage || 0), 0) / entries.length
            : 0,
        breakdown,
        monthlyData,
        transactionCount: entries.length,
      });
    } catch (err) {
      logger.error(`Error fetching revenue dashboard for developer ${developerId}:`, err);
      throw err;
    }
  })
);

// Monthly revenue data
router.get(
  '/monthly/:month',
  asyncHandler(async (req: Request, res: Response) => {
    const developerId = req.developerId!;
    const { month } = req.params; // YYYY-MM format

    // Validate month format
    if (!/^\d{4}-\d{2}$/.test(month)) {
      throw createError(400, ErrorCodes.VALIDATION_ERROR, 'Invalid month format. Use YYYY-MM');
    }

    try {
      const monthStart = `${month}-01`;
      const [year, monthNum] = month.split('-').map(Number);
      const nextMonth = monthNum === 12 ? `${year + 1}-01` : `${year}-${String(monthNum + 1).padStart(2, '0')}`;
      const monthEnd = `${nextMonth}-01`;

      const { data: revenue, error } = await supabaseAdmin
        .from('revenue_entries')
        .select('*')
        .eq('developer_id', developerId)
        .gte('period_start', monthStart)
        .lt('period_start', monthEnd)
        .order('created_at', { ascending: false });

      if (error) {
        throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to fetch monthly revenue data');
      }

      const entries = (revenue || []) as RevenueEntry[];

      // Calculate monthly metrics
      const totalRevenue = entries.reduce((sum, e) => sum + (e.amount || 0), 0);
      const totalPayout = entries.reduce((sum, e) => sum + (e.payout_amount || 0), 0);

      const byType = entries.reduce(
        (acc, e) => {
          if (!acc[e.transaction_type]) {
            acc[e.transaction_type] = { revenue: 0, payout: 0, count: 0 };
          }
          acc[e.transaction_type].revenue += e.amount || 0;
          acc[e.transaction_type].payout += e.payout_amount || 0;
          acc[e.transaction_type].count += 1;
          return acc;
        },
        {} as Record<string, any>
      );

      const byStatus = entries.reduce(
        (acc, e) => {
          if (!acc[e.status]) {
            acc[e.status] = { revenue: 0, payout: 0, count: 0 };
          }
          acc[e.status].revenue += e.amount || 0;
          acc[e.status].payout += e.payout_amount || 0;
          acc[e.status].count += 1;
          return acc;
        },
        {} as Record<string, any>
      );

      res.json({
        month,
        totalRevenue,
        totalPayout,
        transactionCount: entries.length,
        byType,
        byStatus,
        entries,
      });
    } catch (err) {
      logger.error(`Error fetching monthly revenue for ${month}:`, err);
      throw err;
    }
  })
);

// Payout history
router.get(
  '/payout-history',
  asyncHandler(async (req: Request, res: Response) => {
    const developerId = req.developerId!;
    const { limit = 50, offset = 0 } = req.query;

    try {
      const { data: payouts, error } = await supabaseAdmin
        .from('payouts')
        .select('*')
        .eq('developer_id', developerId)
        .eq('status', 'paid')
        .order('paid_at', { ascending: false })
        .range(Number(offset), Number(offset) + Number(limit) - 1);

      if (error) {
        throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to fetch payout history');
      }

      // Get total payout amount
      const { data: totalData, error: totalError } = await supabaseAdmin
        .from('payouts')
        .select('amount', { count: 'exact' })
        .eq('developer_id', developerId)
        .eq('status', 'paid');

      if (totalError) {
        throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to fetch payout totals');
      }

      const totalAmount =
        (totalData || []).reduce((sum: number, p: any) => sum + (p.amount || 0), 0) || 0;

      res.json({
        total: totalAmount,
        payoutCount: totalData?.length || 0,
        limit,
        offset,
        items: payouts || [],
      });
    } catch (err) {
      logger.error(`Error fetching payout history for developer ${developerId}:`, err);
      throw err;
    }
  })
);

// Revenue share settings (read-only for now)
router.get(
  '/settings',
  asyncHandler(async (req: Request, res: Response) => {
    const developerId = req.developerId!;

    try {
      const { data: settings, error } = await supabaseAdmin
        .from('revenue_share_settings')
        .select('*')
        .eq('developer_id', developerId)
        .single();

      if (error || !settings) {
        // Return default settings
        return res.json({
          sharePercentage: 30,
          minimumPayoutThreshold: 100,
          payoutFrequency: 'monthly',
          payoutMethod: 'stripe',
          nextPayoutDate: new Date(Date.now() + 30 * 24 * 60 * 60 * 1000).toISOString(),
        });
      }

      res.json(settings);
    } catch (err) {
      logger.error(`Error fetching revenue share settings for developer ${developerId}:`, err);
      throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to fetch revenue share settings');
    }
  })
);

// Detailed transaction breakdown by SaaS
router.get(
  '/saas/:saasId',
  asyncHandler(async (req: Request, res: Response) => {
    const developerId = req.developerId!;
    const { saasId } = req.params;

    try {
      const { data: revenue, error } = await supabaseAdmin
        .from('revenue_entries')
        .select('*')
        .eq('developer_id', developerId)
        .eq('saas_id', saasId)
        .order('created_at', { ascending: false });

      if (error) {
        throw createError(500, ErrorCodes.INTERNAL_ERROR, 'Failed to fetch revenue data');
      }

      const entries = (revenue || []) as RevenueEntry[];

      const totalRevenue = entries.reduce((sum, e) => sum + (e.amount || 0), 0);
      const totalPayout = entries.reduce((sum, e) => sum + (e.payout_amount || 0), 0);

      res.json({
        saasId,
        totalRevenue,
        totalPayout,
        transactionCount: entries.length,
        entries,
      });
    } catch (err) {
      logger.error(`Error fetching revenue for SaaS ${saasId}:`, err);
      throw err;
    }
  })
);

export default router;
