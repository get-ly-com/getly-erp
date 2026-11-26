/**
 * API: Compliance Pattern Analysis
 * POST /api/compliance/analyze-pattern - Analyze transaction pattern against network
 * Request: { transactionId, country, industry, transactionData }
 * Response: { patternId, patternMatch, confidenceScore, taxImpact, complianceRisk, action }
 */

import { NextApiRequest, NextApiResponse } from 'next'
import { supabase } from '@/lib/supabase'
import { verifySession } from '@/lib/auth'

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const session = await verifySession(req)
    if (!session) return res.status(401).json({ error: 'Unauthorized' })

    if (req.method !== 'POST') {
      return res.status(405).json({ error: 'Method not allowed' })
    }

    const { transactionId, country, industry, transactionData } = req.body

    if (!transactionId || !country || !industry) {
      return res.status(400).json({
        error: 'Missing required fields: transactionId, country, industry'
      })
    }

    // Call the RPC to analyze the pattern
    const { data: patterns, error } = await supabase.rpc(
      'analyze_transaction_pattern',
      {
        p_tenant: session.tenant_id,
        p_transaction_id: transactionId,
        p_country: country,
        p_industry: industry,
        p_transaction_data: transactionData || {}
      },
      { count: 'exact' }
    )

    if (error) {
      console.error('Pattern analysis error:', error)
      return res.status(500).json({ error: error.message })
    }

    if (!patterns || patterns.length === 0) {
      return res.status(404).json({
        error: 'No matching patterns found'
      })
    }

    const result = patterns[0]

    // Log this analysis for future learning
    await supabase
      .from('compliance_network.audit_feedback_logs')
      .insert({
        tenant_id: session.tenant_id,
        company_id: session.company_id,
        transaction_id: transactionId,
        audit_outcome: 'pending_resolution',
        confidence_score: result.confidence_score,
        learning_applied: `Pattern matched: ${result.pattern_match}`
      })
      .select()

    return res.status(200).json({
      success: true,
      analysis: {
        patternId: result.pattern_id,
        patternMatch: result.pattern_match,
        confidenceScore: result.confidence_score,
        jurisdictionRoute: result.jurisdiction_route,
        taxImpact: result.tax_impact,
        complianceRisk: result.compliance_risk,
        recommendedAction: result.recommended_action,
        similarCases: result.similar_cases
      }
    })
  } catch (error: any) {
    console.error('Compliance analyze-pattern error:', error)
    res.status(500).json({ error: error.message || 'Internal server error' })
  }
}
