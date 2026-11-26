/**
 * API: Compliance Tokens & Certificates
 * POST /api/governance/phase4/tokens/issue - Issue new token
 * GET /api/governance/phase4/tokens/:id - Get token details
 * POST /api/governance/phase4/tokens/verify - Verify token
 * POST /api/governance/phase4/tokens/sell - Create token sale
 */

import { NextApiRequest, NextApiResponse } from 'next'
import {
  issueComplianceCertificate,
  verifyComplianceToken,
  createTokenSale
} from '@/lib/governance/phase4-insurance'
import { supabase } from '@/lib/supabase'
import { verifySession } from '@/lib/auth'

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const session = await verifySession(req)
    if (!session) return res.status(401).json({ error: 'Unauthorized' })

    const { method, query, body } = req

    if (method === 'POST') {
      const { action } = body

      if (action === 'issue') {
        // Issue compliance certificate
        const { companyId, certificateType, validityDays, canBeSold, salePrice } = body

        if (!companyId) {
          return res.status(400).json({ error: 'companyId required' })
        }

        const token = await issueComplianceCertificate(
          session.tenant_id,
          companyId,
          certificateType || 'compliance_certificate',
          validityDays || 365,
          canBeSold !== false,
          salePrice || 1000
        )

        return res.status(200).json({
          token,
          message: 'Token issued successfully'
        })
      }

      if (action === 'verify') {
        // Verify token
        const { tokenValue, verificationType } = body

        if (!tokenValue) {
          return res.status(400).json({ error: 'tokenValue required' })
        }

        const verification = await verifyComplianceToken(tokenValue, verificationType || 'compliance_check')

        return res.status(200).json({
          verification,
          message: 'Token verified'
        })
      }

      if (action === 'sell') {
        // Create token sale
        const { tokenId, buyerTenantId, buyerCompanyId, quantity, useCase } = body

        if (!tokenId || !buyerCompanyId || !quantity) {
          return res.status(400).json({ error: 'Missing required fields' })
        }

        const sale = await createTokenSale(
          session.tenant_id,
          tokenId,
          buyerTenantId || session.tenant_id,
          buyerCompanyId,
          quantity,
          useCase || 'general'
        )

        return res.status(200).json({
          sale,
          message: 'Token sale created'
        })
      }

      return res.status(400).json({ error: 'Invalid action' })
    }

    if (method === 'GET') {
      const { id } = query

      if (!id) {
        // List all tokens for company
        const { companyId } = query as { companyId?: string }

        let query_obj = supabase.from('governance.compliance_tokens').select('*').eq('tenant_id', session.tenant_id)

        if (companyId) {
          query_obj = query_obj.eq('company_id', companyId)
        }

        const { data: tokens, error } = await query_obj

        if (error) throw error
        return res.status(200).json({ tokens })
      }

      // Get specific token
      const { data: token, error } = await supabase
        .from('governance.compliance_tokens')
        .select('*')
        .eq('id', id as string)
        .eq('tenant_id', session.tenant_id)
        .single()

      if (error) throw error
      return res.status(200).json({ token })
    }

    return res.status(405).json({ error: 'Method not allowed' })
  } catch (error: any) {
    console.error('Tokens API error:', error)
    res.status(500).json({ error: error.message })
  }
}
