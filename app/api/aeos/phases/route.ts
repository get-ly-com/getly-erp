/**
 * AEOS Individual Phase APIs
 * Allows triggering each phase independently or in combination
 */

import { createRouteHandlerClient } from "@supabase/auth-helpers-nextjs";
import { cookies } from "next/headers";
import { NextRequest, NextResponse } from "next/server";
import { AEOSOrchestrationEngine } from "@/lib/aeos/orchestration-engine";

export const runtime = "nodejs";

export async function POST(req: NextRequest) {
  try {
    const cookieStore = cookies();
    const supabase = createRouteHandlerClient({ cookies: () => cookieStore });

    const {
      data: { session },
    } = await supabase.auth.getSession();

    if (!session) {
      return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
    }

    const { phase } = await req.json();

    const engine = new AEOSOrchestrationEngine({
      supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL!,
      supabaseKey: process.env.SUPABASE_SERVICE_ROLE_KEY!,
      maxConcurrentJobs: 20,
      confidenceThreshold: 75,
      revenueSharePercent: 20,
    });

    let result;

    switch (phase) {
      case 1:
        result = await engine.phase1_discoverDeals();
        break;
      case 2:
        result = await engine.phase2_arbitrageMarketplace();
        break;
      case 3:
        result = await engine.phase3_predictiveJVCreation();
        break;
      case 4:
        result = await engine.phase4_supplyChainRouting();
        break;
      case 5:
        result = await engine.phase5_talentMarketplaceMatching();
        break;
      case 6:
        result = await engine.phase6_complianceArbitrage();
        break;
      case 7:
        result = await engine.phase7_growthHacking();
        break;
      default:
        return NextResponse.json(
          { error: "Invalid phase number. Must be 1-7." },
          { status: 400 }
        );
    }

    return NextResponse.json(
      {
        success: true,
        phase,
        result,
        timestamp: new Date().toISOString(),
      },
      { status: 200 }
    );
  } catch (error) {
    console.error("Phase execution error:", error);
    return NextResponse.json(
      {
        error: "Phase execution failed",
        details: error instanceof Error ? error.message : String(error),
      },
      { status: 500 }
    );
  }
}

// GET endpoint to retrieve phase statistics
export async function GET(req: NextRequest) {
  try {
    const cookieStore = cookies();
    const supabase = createRouteHandlerClient({ cookies: () => cookieStore });

    const {
      data: { session },
    } = await supabase.auth.getSession();

    if (!session) {
      return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
    }

    // Get statistics for all phases
    const { data: stats } = await supabase
      .from("aeos_autonomous_execution_ledger")
      .select("action_type, count(*)")
      .groupBy("action_type");

    const { data: revenue } = await supabase
      .from("aeos_revenue_attribution")
      .select("getly_take")
      .eq("status", "completed");

    const totalRevenue =
      revenue?.reduce((sum, r) => sum + (r.getly_take || 0), 0) || 0;

    return NextResponse.json(
      {
        success: true,
        statistics: stats,
        totalRevenue,
        timestamp: new Date().toISOString(),
      },
      { status: 200 }
    );
  } catch (error) {
    console.error("Statistics retrieval error:", error);
    return NextResponse.json(
      {
        error: "Statistics retrieval failed",
        details: error instanceof Error ? error.message : String(error),
      },
      { status: 500 }
    );
  }
}
