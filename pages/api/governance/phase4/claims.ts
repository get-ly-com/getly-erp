/**
 * API: Insurance Claims Management
 * POST /api/governance/phase4/claims - Submit claim
 * GET /api/governance/phase4/claims/:id - Get claim details
 * POST /api/governance/phase4/claims/:id/review - Review claim
 */

import { NextApiRequest, NextApiResponse } from 'next'
import { submitInsuranceClaim, reviewInsuranceClaim } from '@/lib/governance/phase4-insurance'
import { supabase } from '@/lib/supabase'
import { verifySession } from '@/lib/auth'

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const session = await verifySession(req)
    if (!session) return res.status(401).json({ error: 'Unauthorized' })

    const { method, query, body } = req

    if (method === 'POST') {
      const { id, action } = query

      if (!action || action === 'submit') {
        // Submit insurance claim
        const {
          companyId,
          policyId,
          claimType,
          claimedAmount,
          description,
          evidenceUrl,
          documents
        } = body

        if (!companyId || !policyId || !claimType || !claimedAmount || !description) {
          return res.status(400).json({ error: 'Missing required fields' })
        }

        const claim = await submitInsuranceClaim(
          session.tenant_id,
          companyId,
          policyId,
          claimType,
          claimedAmount,
          description,
          evidenceUrl,
          documents
        )

        return res.status(200).json({
          claim,
          message: 'Claim submitted successfully'
        })
      }

      if (action === 'review' && id) {
        // Review claim (admin only)
        const { approved, approvedAmount, reviewNotes, denialReason } = body

        const reviewResult = await reviewInsuranceClaim(
          id as string,
          approved,
          approvedAmount,
          reviewNotes,
          denialReason
        )

        return res.status(200).json({
          result: reviewResult,
          message: 'Claim reviewed'
        })
      }

      return res.status(400).json({ error: 'Invalid action' })
    }

    if (method === 'GET') {
      const { id, companyId, status } = query

      if (!id) {
        // List claims for company
        let query_obj = supabase
          .from('governance.insurance_claims')
          .select('*')
          .eq('tenant_id', session.tenant_id)

        if (companyId) {
          query_obj = query_obj.eq('company_id', companyId as string)
        }

        if (status) {
          query_obj = query_obj.eq('status', status as string)
        }

        const { data: claims, error } = await query_obj.order('submitted_at', { ascending: false })

        if (error) throw error
        return res.status(200).json({ claims })
      }

      // Get specific claim
      const { data: claim, error } = await supabase
        .from('governance.insurance_claims')
        .select('*')
        .eq('id', id as string)
        .eq('tenant_id', session.tenant_id)
        .single()

      if (error) throw error
      return res.status(200).json({ claim })
    }

    return res.status(405).json({ error: 'Method not allowed' })
  } catch (error: any) {
    console.error('Claims API error:', error)
    res.status(500).json({ error: error.message })
  }
}
