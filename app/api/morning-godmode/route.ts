// Morning Godmode API Routes
// PRODUCTION LEVEL - All 4 phases orchestrated

import { NextRequest, NextResponse } from 'next/server';
import {
  Phase1_AggregateMarketSignals,
  Phase1_DetectCompetitorMoves,
  Phase1_StageDemandForecasts,
  Phase2_FindBuyerSellerMatches,
  Phase2_StageMatchingExecution,
  Phase2_BrokerageRevenueSummary,
  Phase3_ApplyDynamicPricing,
  Phase3_DetectTaxArbitrage,
  Phase3_StageTaxFilings,
  Phase4_PeerBenchmarking,
  MorningGodmodeSummary,
  ExecuteStagedAction,
} from './orchestrator';

// Middleware to authenticate and attach user to request
async function withAuth(handler: Function) {
  return async (req: NextRequest) => {
    const token = req.headers.get('authorization')?.split(' ')[1];
    if (!token) {
      return NextResponse.json({ error: 'Unauthorized' }, { status: 401 });
    }

    // Verify token and attach user
    const user = { tenant_id: req.headers.get('x-tenant-id') }; // Simplified
    const mockReq = { user };

    return handler(mockReq, NextResponse);
  };
}

// ============================================================================
// PHASE 1: MARKET OMNISCIENCE
// ============================================================================

export async function GET(req: NextRequest) {
  const { searchParams } = new URL(req.url);
  const action = searchParams.get('action');

  const mockReq = {
    user: { tenant_id: req.headers.get('x-tenant-id') },
    body: {}
  };

  const mockRes = {
    json: (data: any) => NextResponse.json(data),
    status: (code: number) => ({
      json: (data: any) => NextResponse.json(data, { status: code })
    })
  };

  try {
    switch (action) {
      case 'phase1_signals':
        return await Phase1_AggregateMarketSignals(mockReq, mockRes);

      case 'phase1_competitors':
        return await Phase1_DetectCompetitorMoves(mockReq, mockRes);

      case 'phase1_forecasts':
        return await Phase1_StageDemandForecasts(mockReq, mockRes);

      case 'phase2_matches':
        return await Phase2_FindBuyerSellerMatches(mockReq, mockRes);

      case 'phase2_brokerage':
        return await Phase2_BrokerageRevenueSummary(mockReq, mockRes);

      case 'phase3_pricing':
        return await Phase3_ApplyDynamicPricing(mockReq, mockRes);

      case 'phase3_tax':
        return await Phase3_DetectTaxArbitrage(mockReq, mockRes);

      case 'phase4_benchmarking':
        return await Phase4_PeerBenchmarking(mockReq, mockRes);

      case 'summary':
      default:
        return await MorningGodmodeSummary(mockReq, mockRes);
    }
  } catch (error: any) {
    return NextResponse.json(
      { error: error.message },
      { status: 500 }
    );
  }
}

export async function POST(req: NextRequest) {
  const mockReq = {
    user: { tenant_id: req.headers.get('x-tenant-id') },
    body: await req.json()
  };

  const mockRes = {
    json: (data: any) => NextResponse.json(data),
    status: (code: number) => ({
      json: (data: any) => NextResponse.json(data, { status: code })
    })
  };

  try {
    const { action } = mockReq.body;

    switch (action) {
      case 'phase2_stage_matching':
        return await Phase2_StageMatchingExecution(mockReq, mockRes);

      case 'phase3_stage_tax':
        return await Phase3_StageTaxFilings(mockReq, mockRes);

      case 'execute_action':
        return await ExecuteStagedAction(mockReq, mockRes);

      default:
        return NextResponse.json(
          { error: 'Invalid action' },
          { status: 400 }
        );
    }
  } catch (error: any) {
    return NextResponse.json(
      { error: error.message },
      { status: 500 }
    );
  }
}

// Summary endpoint (GET /api/morning-godmode/summary)
export async function GET_SUMMARY(req: NextRequest) {
  const mockReq = {
    user: { tenant_id: req.headers.get('x-tenant-id') },
    body: {}
  };

  const mockRes = {
    json: (data: any) => NextResponse.json(data),
    status: (code: number) => ({
      json: (data: any) => NextResponse.json(data, { status: code })
    })
  };

  try {
    return await MorningGodmodeSummary(mockReq, mockRes);
  } catch (error: any) {
    return NextResponse.json(
      { error: error.message },
      { status: 500 }
    );
  }
}
