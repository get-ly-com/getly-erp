// APE Autopilot API Endpoints
// All project autopilot endpoints: dashboard, decisions, pricing, risk forecasting
// Applied: 2026-11-26

import { createClient } from '@supabase/supabase-js'
import { NextApiRequest, NextApiResponse } from 'next'

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
)

type ApiResponse<T = any> = {
  success: boolean
  data?: T
  error?: string
  timestamp: string
}

// ============================================================================
// GET /api/projects/autopilot/dashboard
// Returns all APE-enabled projects with pending decisions & risk metrics
// ============================================================================

export async function getAutopilotDashboard(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' })
  }

  try {
    const { tenant_id, limit = 10 } = req.query

    if (!tenant_id || typeof tenant_id !== 'string') {
      return res.status(400).json({ error: 'tenant_id required' })
    }

    const { data, error } = await supabase.rpc('get_ape_dashboard', {
      p_tenant_id: tenant_id,
      p_limit: parseInt(limit as string)
    })

    if (error) throw error

    return res.status(200).json({
      success: true,
      data,
      timestamp: new Date().toISOString()
    } as ApiResponse)
  } catch (error) {
    console.error('APE Dashboard error:', error)
    return res.status(500).json({
      success: false,
      error: error instanceof Error ? error.message : 'Failed to fetch dashboard'
    })
  }
}

// ============================================================================
// POST /api/projects/autopilot/recommendation
// Generate AI recommendation for a project
// ============================================================================

export async function generateRecommendation(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' })
  }

  try {
    const { tenant_id, project_id } = req.body

    if (!tenant_id || !project_id) {
      return res.status(400).json({ error: 'tenant_id and project_id required' })
    }

    const { data, error } = await supabase.rpc('generate_ai_recommendation', {
      p_tenant_id: tenant_id,
      p_project_id: project_id
    })

    if (error) throw error

    return res.status(200).json({
      success: true,
      data,
      timestamp: new Date().toISOString()
    } as ApiResponse)
  } catch (error) {
    console.error('Recommendation generation error:', error)
    return res.status(500).json({
      success: false,
      error: error instanceof Error ? error.message : 'Failed to generate recommendation'
    })
  }
}

// ============================================================================
// POST /api/projects/autopilot/decision/create
// Create APE decision (auto-approves if confidence > threshold)
// ============================================================================

export async function createDecision(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' })
  }

  try {
    const { tenant_id, project_id, decision_type, recommendation, confidence } = req.body

    if (!tenant_id || !project_id || !decision_type || !recommendation || confidence === undefined) {
      return res.status(400).json({ error: 'Missing required parameters' })
    }

    const { data, error } = await supabase.rpc('create_ape_decision', {
      p_tenant_id: tenant_id,
      p_project_id: project_id,
      p_decision_type: decision_type,
      p_recommendation: recommendation,
      p_confidence: confidence
    })

    if (error) throw error

    return res.status(201).json({
      success: true,
      data,
      timestamp: new Date().toISOString()
    } as ApiResponse)
  } catch (error) {
    console.error('Decision creation error:', error)
    return res.status(500).json({
      success: false,
      error: error instanceof Error ? error.message : 'Failed to create decision'
    })
  }
}

// ============================================================================
// POST /api/projects/autopilot/decision/:id/execute
// Execute a pending APE decision
// ============================================================================

export async function executeDecision(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' })
  }

  try {
    const { id } = req.query

    if (!id || typeof id !== 'string') {
      return res.status(400).json({ error: 'decision_id required' })
    }

    const { data, error } = await supabase.rpc('execute_ape_decision', {
      p_decision_id: parseInt(id)
    })

    if (error) throw error

    return res.status(200).json({
      success: true,
      data,
      timestamp: new Date().toISOString()
    } as ApiResponse)
  } catch (error) {
    console.error('Decision execution error:', error)
    return res.status(500).json({
      success: false,
      error: error instanceof Error ? error.message : 'Failed to execute decision'
    })
  }
}

// ============================================================================
// GET /api/projects/autopilot/risk/forecast
// Real-time risk forecast for a project
// ============================================================================

export async function forecastRisk(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' })
  }

  try {
    const { tenant_id, project_id } = req.query

    if (!tenant_id || !project_id) {
      return res.status(400).json({ error: 'tenant_id and project_id required' })
    }

    const { data, error } = await supabase.rpc('forecast_project_risk', {
      p_tenant_id: tenant_id as string,
      p_project_id: parseInt(project_id as string)
    })

    if (error) throw error

    return res.status(200).json({
      success: true,
      data,
      timestamp: new Date().toISOString()
    } as ApiResponse)
  } catch (error) {
    console.error('Risk forecast error:', error)
    return res.status(500).json({
      success: false,
      error: error instanceof Error ? error.message : 'Failed to forecast risk'
    })
  }
}

// ============================================================================
// GET /api/projects/autopilot/benchmark
// Get project benchmark analysis vs. industry peers
// ============================================================================

export async function getBenchmarkAnalysis(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' })
  }

  try {
    const { tenant_id, project_id } = req.query

    if (!tenant_id || !project_id) {
      return res.status(400).json({ error: 'tenant_id and project_id required' })
    }

    const { data, error } = await supabase.rpc('get_project_benchmark_analysis', {
      p_tenant_id: tenant_id as string,
      p_project_id: parseInt(project_id as string)
    })

    if (error) throw error

    return res.status(200).json({
      success: true,
      data,
      timestamp: new Date().toISOString()
    } as ApiResponse)
  } catch (error) {
    console.error('Benchmark analysis error:', error)
    return res.status(500).json({
      success: false,
      error: error instanceof Error ? error.message : 'Failed to get benchmark'
    })
  }
}

// ============================================================================
// POST /api/projects/autopilot/pricing/calculate
// Calculate outcome-based pricing for a project
// ============================================================================

export async function calculateOutcomePricing(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' })
  }

  try {
    const { tenant_id, project_id } = req.body

    if (!tenant_id || !project_id) {
      return res.status(400).json({ error: 'tenant_id and project_id required' })
    }

    const { data, error } = await supabase.rpc('calculate_outcome_pricing', {
      p_tenant_id: tenant_id,
      p_project_id: project_id
    })

    if (error) throw error

    return res.status(200).json({
      success: true,
      data,
      timestamp: new Date().toISOString()
    } as ApiResponse)
  } catch (error) {
    console.error('Outcome pricing error:', error)
    return res.status(500).json({
      success: false,
      error: error instanceof Error ? error.message : 'Failed to calculate pricing'
    })
  }
}

// ============================================================================
// GET /api/projects/autopilot/pricing/proposal
// Get outcome pricing proposal (pre-sales)
// ============================================================================

export async function getOutcomePricingProposal(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') {
    return res.status(405).json({ error: 'Method not allowed' })
  }

  try {
    const { industry_id, country_id, estimated_budget } = req.query

    if (!industry_id || !country_id || !estimated_budget) {
      return res.status(400).json({ error: 'industry_id, country_id, and estimated_budget required' })
    }

    const { data, error } = await supabase.rpc('get_outcome_pricing_proposal', {
      p_industry_id: parseInt(industry_id as string),
      p_country_id: parseInt(country_id as string),
      p_estimated_budget: parseFloat(estimated_budget as string)
    })

    if (error) throw error

    return res.status(200).json({
      success: true,
      data,
      timestamp: new Date().toISOString()
    } as ApiResponse)
  } catch (error) {
    console.error('Pricing proposal error:', error)
    return res.status(500).json({
      success: false,
      error: error instanceof Error ? error.message : 'Failed to generate proposal'
    })
  }
}

// ============================================================================
// POST /api/projects/autopilot/orchestration/trigger
// Trigger cross-module integration (HR, Supply Chain)
// ============================================================================

export async function triggerOrchestration(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' })
  }

  try {
    const { tenant_id, project_id, decision_type, recommendation } = req.body

    if (!tenant_id || !project_id || !decision_type || !recommendation) {
      return res.status(400).json({ error: 'Missing required parameters' })
    }

    const { data, error } = await supabase.rpc('trigger_module_orchestration', {
      p_tenant_id: tenant_id,
      p_project_id: project_id,
      p_decision_type: decision_type,
      p_recommendation: recommendation
    })

    if (error) throw error

    return res.status(200).json({
      success: true,
      data,
      timestamp: new Date().toISOString()
    } as ApiResponse)
  } catch (error) {
    console.error('Orchestration trigger error:', error)
    return res.status(500).json({
      success: false,
      error: error instanceof Error ? error.message : 'Failed to trigger orchestration'
    })
  }
}

// ============================================================================
// POST /api/projects/autopilot/loop/run
// Run APE autopilot loop for all projects in tenant
// ============================================================================

export async function runAutopilotLoop(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' })
  }

  try {
    const { tenant_id } = req.body

    if (!tenant_id) {
      return res.status(400).json({ error: 'tenant_id required' })
    }

    const { data, error } = await supabase.rpc('run_ape_autopilot_loop', {
      p_tenant_id: tenant_id
    })

    if (error) throw error

    return res.status(200).json({
      success: true,
      data: {
        decisions_made: (data || []).length,
        details: data
      },
      timestamp: new Date().toISOString()
    } as ApiResponse)
  } catch (error) {
    console.error('Autopilot loop error:', error)
    return res.status(500).json({
      success: false,
      error: error instanceof Error ? error.message : 'Failed to run autopilot loop'
    })
  }
}

// ============================================================================
// POST /api/projects/autopilot/industry/enable
// Enable APE for all projects in an industry
// ============================================================================

export async function enableApeForIndustry(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'POST') {
    return res.status(405).json({ error: 'Method not allowed' })
  }

  try {
    const { tenant_id, industry_id, confidence_threshold = 0.90 } = req.body

    if (!tenant_id || !industry_id) {
      return res.status(400).json({ error: 'tenant_id and industry_id required' })
    }

    const { data, error } = await supabase.rpc('enable_ape_for_industry', {
      p_tenant_id: tenant_id,
      p_industry_id: industry_id,
      p_confidence_threshold: confidence_threshold
    })

    if (error) throw error

    return res.status(200).json({
      success: true,
      data,
      timestamp: new Date().toISOString()
    } as ApiResponse)
  } catch (error) {
    console.error('Enable APE for industry error:', error)
    return res.status(500).json({
      success: false,
      error: error instanceof Error ? error.message : 'Failed to enable APE'
    })
  }
}

// ============================================================================
// Generic Handler - Routes to appropriate function
// ============================================================================

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  const { endpoint } = req.query

  switch (endpoint?.[0]) {
    case 'dashboard':
      return getAutopilotDashboard(req, res)
    case 'recommendation':
      return generateRecommendation(req, res)
    case 'decision':
      if (endpoint[1] === 'create') return createDecision(req, res)
      if (endpoint[2] === 'execute') return executeDecision(req, res)
      break
    case 'risk':
      if (endpoint[1] === 'forecast') return forecastRisk(req, res)
      break
    case 'benchmark':
      return getBenchmarkAnalysis(req, res)
    case 'pricing':
      if (endpoint[1] === 'calculate') return calculateOutcomePricing(req, res)
      if (endpoint[1] === 'proposal') return getOutcomePricingProposal(req, res)
      break
    case 'orchestration':
      if (endpoint[1] === 'trigger') return triggerOrchestration(req, res)
      break
    case 'loop':
      if (endpoint[1] === 'run') return runAutopilotLoop(req, res)
      break
    case 'industry':
      if (endpoint[1] === 'enable') return enableApeForIndustry(req, res)
      break
  }

  return res.status(404).json({ error: 'Endpoint not found' })
}
