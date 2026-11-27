import { NextApiRequest, NextApiResponse } from 'next';

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.status(200).json({
    version: '1.0.0',
    endpoints: {
      companies: {
        create: 'POST /api/autonomous/companies/create',
        get: 'GET /api/autonomous/companies/:id',
      },
      board: {
        decisions: 'GET /api/autonomous/board/decisions?company_id=&limit=50',
        members: 'GET /api/autonomous/board/members',
        override: 'POST /api/autonomous/board/override',
      },
      equity: {
        ownership: 'GET /api/autonomous/equity/ownership/:company_id',
        networkTopology: 'GET /api/autonomous/equity/network-topology?company_id=',
        spawn: 'POST /api/autonomous/equity/spawn',
        metrics: 'GET /api/autonomous/equity/metrics?tenant_id=',
      },
      commerce: {
        negotiations: 'GET /api/autonomous/commerce/negotiations?status=active',
        settle: 'POST /api/autonomous/commerce/settle',
        metrics: 'GET /api/autonomous/commerce/metrics?company_id=',
      },
      vc: {
        fundMetrics: 'GET /api/autonomous/vc/fund-metrics?tenant_id=',
        portfolio: 'GET /api/autonomous/vc/portfolio?tenant_id=',
        scores: 'GET /api/autonomous/vc/scores?limit=100&tenant_id=',
        invest: 'POST /api/autonomous/vc/invest',
      },
      payroll: {
        summary: 'GET /api/autonomous/payroll/summary?company_id=&period=2026-11',
        process: 'POST /api/autonomous/payroll/process',
        taxFilings: 'GET /api/autonomous/payroll/tax-filings?company_id=',
        compliance: 'GET /api/autonomous/payroll/compliance?company_id=',
      },
      governance: {
        anomalies: 'GET /api/autonomous/governance/anomalies?severity=high&tenant_id=',
        scanFraud: 'POST /api/autonomous/governance/scan-fraud',
        auditTrail: 'GET /api/autonomous/governance/audit-trail?tenant_id=&limit=100',
        metrics: 'GET /api/autonomous/governance/metrics?tenant_id=',
      },
      settlement: {
        status: 'GET /api/autonomous/settlement/status?tenant_id=',
        clear: 'POST /api/autonomous/settlement/clear',
        flows: 'GET /api/autonomous/settlement/flows?tenant_id=',
        rates: 'GET /api/autonomous/settlement/rates',
        metrics: 'GET /api/autonomous/settlement/metrics?tenant_id=',
      },
      zones: {
        list: 'GET /api/autonomous/zones?tenant_id=&industry_id=',
        create: 'POST /api/autonomous/zones/create',
        operations: 'GET /api/autonomous/zones/:id/operations',
      },
      patents: {
        list: 'GET /api/autonomous/patents?company_id=',
        generate: 'POST /api/autonomous/patents/generate',
        licensing: 'GET /api/autonomous/patents/licensing?company_id=',
        metrics: 'GET /api/autonomous/patents/metrics?company_id=',
        projections: 'GET /api/autonomous/patents/projections?company_id=',
      },
    },
  });
}
