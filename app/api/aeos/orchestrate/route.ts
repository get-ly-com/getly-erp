/**
 * AEOS Master Orchestration API
 * POST /api/aeos/orchestrate
 * Triggers all 7 phases in parallel with real-time results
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

    // Get authenticated user
    const {
      data: { session },
    } = await supabase.auth.getSession();

    if (!session) {
      return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
    }

    // Initialize orchestration engine
    const engine = new AEOSOrchestrationEngine({
      supabaseUrl: process.env.NEXT_PUBLIC_SUPABASE_URL!,
      supabaseKey: process.env.SUPABASE_SERVICE_ROLE_KEY!,
      maxConcurrentJobs: 20,
      confidenceThreshold: 75,
      revenueSharePercent: 20,
    });

    // Run all 7 phases
    const result = await engine.orchestrateAllPhasesParallel();

    // Log orchestration event
    await supabase.from("aeos_orchestration_logs").insert({
      tenant_id: session.user.id,
      result: result,
      created_at: new Date().toISOString(),
    });

    return NextResponse.json(
      {
        success: true,
        message: "All 7 AEOS phases executed successfully",
        result,
        timestamp: new Date().toISOString(),
      },
      { status: 200 }
    );
  } catch (error) {
    console.error("Orchestration error:", error);
    return NextResponse.json(
      {
        error: "Orchestration failed",
        details: error instanceof Error ? error.message : String(error),
      },
      { status: 500 }
    );
  }
}
