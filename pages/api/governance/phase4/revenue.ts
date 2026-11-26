/**
 * API: Revenue Calculation & Analytics
 * GET /api/governance/phase4/revenue/metrics/:tenantId - Get all revenue metrics
 * POST /api/governance/phase4/revenue/calculate - Calculate monthly revenue
 * GET /api/governance/phase4/revenue/report - Generate revenue report
 */

import { NextApiRequest, NextApiResponse } from 'next'
import {
  calculateMonthlyRevenue,
  generateRevenueReport,
  runMonthlyBillingAutomation
} from '@/lib/governance/phase4-insurance'
import { supabase } from '@/lib/supabase'
import { verifySession } from '@/lib/auth'

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const session = await verifySession(req)
    if (!session) return res.status(401).json({ error: 'Unauthorized' })

    const { method, query, body } = req

    if (method === 'GET') {
      const { action } = query

      if (action === 'metrics') {
        // Get all revenue metrics for tenant
        const { data: metrics, error } = await supabase
          .from('governance.revenue_by_tier_view')
          .select('*')

        if (error) throw error
        return res.status(200).json({ metrics })
      }

      if (action === 'report') {
        // Generate revenue report
        const { startMonth, endMonth } = query as { startMonth: string; endMonth: string }

        if (!startMonth || !endMonth) {
          return res.status(400).json({ error: 'Missing startMonth or endMonth' })
        }

        const report = await generateRevenueReport(
          session.tenant_id,
          new Date(startMonth),
          new Date(endMonth)
        )

        return res.status(200).json({ report })
      }

      if (action === 'summary') {
        // Get monthly revenue summary
        const { data: summary, error } = await supabase
          .from('governance.monthly_revenue_summary')
          .select('*')
          .eq('tenant_id', session.tenant_id)
          .order('month', { ascending: false })

        if (error) throw error
        return res.status(200).json({ summary })
      }

      return res.status(400).json({ error: 'Invalid action' })
    }

    if (method === 'POST') {
      const { action, companyId, policyId, billingMonth } = body

      if (action === 'calculate') {
        // Calculate revenue for specific month
        if (!companyId || !policyId || !billingMonth) {
          return res.status(400).json({ error: 'Missing required fields' })
        }

        const result = await calculateMonthlyRevenue(
          session.tenant_id,
          companyId,
          policyId,
          new Date(billingMonth)
        )

        return res.status(200).json({
          result,
          message: 'Revenue calculated successfully'
        })
      }

      if (action === 'run-monthly-billing') {
        // Run automated monthly billing for all policies
        const billingMonth = body.billingMonth || new Date()

        const results = await runMonthlyBillingAutomation(session.tenant_id, new Date(billingMonth))

        return res.status(200).json({
          results,
          message: 'Monthly billing automation completed'
        })
      }

      return res.status(400).json({ error: 'Invalid action' })
    }

    return res.status(405).json({ error: 'Method not allowed' })
  } catch (error: any) {
    console.error('Revenue API error:', error)
    res.status(500).json({ error: error.message })
  }
}
