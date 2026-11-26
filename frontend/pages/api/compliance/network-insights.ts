/**
 * API: Network Intelligence Insights
 * GET /api/compliance/network-insights - Get patterns from similar companies
 * GET /api/compliance/network-insights?type=predictions - Get 90-day predictions
 * GET /api/compliance/network-insights?type=statistics - Get network statistics
 */

import { NextApiRequest, NextApiResponse } from 'next'
import { supabase } from '@/lib/supabase'
import { verifySession } from '@/lib/auth'

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const session = await verifySession(req)
    if (!session) return res.status(401).json({ error: 'Unauthorized' })

    if (req.method !== 'GET') {
      return res.status(405).json({ error: 'Method not allowed' })
    }

    const { type = 'patterns', country, industry, limit = '10' } = req.query as Record<string, string>

    // Type 1: Get Network Insights for Company
    if (type === 'patterns') {
      const { data: insights, error } = await supabase.rpc(
        'get_network_insights',
        {
          p_tenant: session.tenant_id,
          p_company_id: session.company_id,
          p_limit: parseInt(limit)
        },
        { count: 'exact' }
      )

      if (error) {
        console.error('Network insights error:', error)
        return res.status(500).json({ error: error.message })
      }

      return res.status(200).json({
        success: true,
        type: 'patterns',
        insights: insights || [],
        description: 'Top performing patterns from similar companies in your network'
      })
    }

    // Type 2: Get Predictive Alerts
    if (type === 'predictions') {
      if (!country) {
        return res.status(400).json({ error: 'Country required for predictions' })
      }

      const days = req.query.days ? parseInt(req.query.days as string) : 90

      const { data: predictions, error } = await supabase.rpc(
        'predict_regulatory_change',
        {
          p_tenant: session.tenant_id,
          p_country: country,
          p_days_ahead: days
        },
        { count: 'exact' }
      )

      if (error) {
        console.error('Prediction error:', error)
        return res.status(500).json({ error: error.message })
      }

      return res.status(200).json({
        success: true,
        type: 'predictions',
        country,
        days,
        predictions: predictions || [],
        description: `90-day regulatory forecast for ${country}`
      })
    }

    // Type 3: Get Audit Success Rates
    if (type === 'success_rate') {
      if (!country || !industry) {
        return res.status(400).json({
          error: 'Country and industry required for success rates'
        })
      }

      const { data: rates, error } = await supabase.rpc(
        'get_audit_success_rate',
        {
          p_tenant: session.tenant_id,
          p_country: country,
          p_industry: industry
        },
        { count: 'exact' }
      )

      if (error) {
        console.error('Success rate error:', error)
        return res.status(500).json({ error: error.message })
      }

      const result = rates && rates.length > 0 ? rates[0] : null

      return res.status(200).json({
        success: true,
        type: 'success_rate',
        country,
        industry,
        successMetrics: result || {
          country,
          industry,
          success_rate: 0,
          total_audits: 0,
          passed_audits: 0,
          failed_audits: 0,
          pending_audits: 0
        }
      })
    }

    // Type 4: Get Network Statistics
    if (type === 'statistics') {
      const { data: stats, error } = await supabase.rpc(
        'get_network_statistics',
        {
          p_tenant: session.tenant_id
        },
        { count: 'exact' }
      )

      if (error) {
        console.error('Statistics error:', error)
        return res.status(500).json({ error: error.message })
      }

      const result = stats && stats.length > 0 ? stats[0] : null

      return res.status(200).json({
        success: true,
        type: 'statistics',
        statistics: result || {
          total_patterns: 0,
          total_audit_logs: 0,
          average_success_rate: 0,
          countries_covered: 0,
          industries_covered: 0,
          model_version: 'v1.0',
          last_training: new Date()
        }
      })
    }

    // Type 5: Get Top Patterns for Company
    if (type === 'top_patterns') {
      if (!country || !industry) {
        return res.status(400).json({
          error: 'Country and industry required for top patterns'
        })
      }

      const { data: topPatterns, error } = await supabase.rpc(
        'get_top_patterns_for_company',
        {
          p_tenant: session.tenant_id,
          p_country: country,
          p_industry: industry,
          p_limit: parseInt(limit)
        },
        { count: 'exact' }
      )

      if (error) {
        console.error('Top patterns error:', error)
        return res.status(500).json({ error: error.message })
      }

      return res.status(200).json({
        success: true,
        type: 'top_patterns',
        country,
        industry,
        patterns: topPatterns || []
      })
    }

    return res.status(400).json({
      error: 'Invalid type. Use: patterns, predictions, success_rate, statistics, or top_patterns'
    })
  } catch (error: any) {
    console.error('Network insights error:', error)
    res.status(500).json({ error: error.message || 'Internal server error' })
  }
}
