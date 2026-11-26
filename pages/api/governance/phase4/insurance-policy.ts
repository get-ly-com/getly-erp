/**
 * API: Insurance Policy Management
 * POST /api/governance/phase4/insurance-policy - Create policy
 * GET /api/governance/phase4/insurance-policy/:id - Get policy
 * GET /api/governance/phase4/insurance-policy/status/:id - Get policy status with revenue
 */

import { NextApiRequest, NextApiResponse } from 'next'
import { createInsurancePolicy, setupStripeBilling } from '@/lib/governance/phase4-insurance'
import { supabase } from '@/lib/supabase'
import { verifySession } from '@/lib/auth'

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const session = await verifySession(req)
    if (!session) return res.status(401).json({ error: 'Unauthorized' })

    const { method } = req

    if (method === 'POST') {
      // Create insurance policy
      const { companyId, policyName, tier, coverageAmount, billingEmail } = req.body

      if (!companyId || !policyName || !tier || !coverageAmount) {
        return res.status(400).json({ error: 'Missing required fields' })
      }

      // Create insurance policy
      const policyResult = await createInsurancePolicy(
        session.tenant_id,
        companyId,
        policyName,
        tier,
        coverageAmount
      )

      // Setup Stripe billing if email provided
      if (billingEmail) {
        await setupStripeBilling(session.tenant_id, companyId, billingEmail)
      }

      return res.status(200).json({
        policy: policyResult,
        message: 'Policy created successfully'
      })
    } else if (method === 'GET') {
      // Get specific policy with dashboard view
      const { id } = req.query as { id: string }

      if (!id) {
        // List all policies for tenant
        const { data: policies, error } = await supabase
          .from('governance.policy_dashboard_view')
          .select('*')
          .eq('tenant_id', session.tenant_id)

        if (error) throw error
        return res.status(200).json({ policies })
      }

      // Get specific policy
      const { data: policy, error } = await supabase
        .from('governance.policy_dashboard_view')
        .select('*')
        .eq('policy_id', id)
        .eq('tenant_id', session.tenant_id)
        .single()

      if (error) throw error
      return res.status(200).json({ policy })
    }

    return res.status(405).json({ error: 'Method not allowed' })
  } catch (error: any) {
    console.error('Insurance policy error:', error)
    res.status(500).json({ error: error.message })
  }
}
