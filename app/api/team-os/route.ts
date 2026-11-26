// Team OS API Routes: Production-Ready REST Endpoints
// All CRUD operations, RPC calls, and autonomous execution

import { createServerClient } from "@supabase/ssr";
import { cookies } from "next/headers";
import { NextRequest, NextResponse } from "next/server";

// Initialize Supabase client
async function getSupabaseClient() {
  const cookieStore = await cookies();
  return createServerClient(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!,
    {
      cookies: {
        getAll() {
          return cookieStore.getAll();
        },
        setAll(cookiesToSet) {
          try {
            cookiesToSet.forEach(({ name, value, options }) =>
              cookieStore.set(name, value, options)
            );
          } catch {
            // Handle cookie setting errors
          }
        },
      },
    }
  );
}

// ============================================================================
// POST /api/team-os/tasks/assign
// Autonomous task assignment
// ============================================================================
export async function POST(request: NextRequest) {
  const { action, ...payload } = await request.json();
  const supabase = await getSupabaseClient();

  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }

  try {
    switch (action) {
      case "assign_task": {
        const { task_id } = payload;

        // Call RPC
        const { data, error } = await supabase.rpc(
          "assign_task_autonomous",
          {
            p_task_id: task_id,
            p_tenant_id: user.id,
          }
        );

        if (error) throw error;

        return NextResponse.json(data, { status: 200 });
      }

      case "predict_org_needs": {
        const { forecast_months = 3 } = payload;

        const { data, error } = await supabase.rpc("predict_org_needs", {
          p_tenant_id: user.id,
          p_forecast_months: forecast_months,
        });

        if (error) throw error;

        return NextResponse.json(data, { status: 200 });
      }

      case "generate_org_chart": {
        const { data, error } = await supabase.rpc(
          "generate_optimal_org_chart",
          {
            p_tenant_id: user.id,
          }
        );

        if (error) throw error;

        return NextResponse.json(data, { status: 200 });
      }

      case "calculate_performance_score": {
        const { person_id } = payload;

        const { data, error } = await supabase.rpc(
          "calculate_real_time_performance_score",
          {
            p_person_id: person_id,
            p_tenant_id: user.id,
          }
        );

        if (error) throw error;

        return NextResponse.json(data, { status: 200 });
      }

      case "match_freelancers": {
        const { project_id } = payload;

        const { data, error } = await supabase.rpc(
          "match_freelancer_to_project",
          {
            p_project_id: project_id,
          }
        );

        if (error) throw error;

        return NextResponse.json(data, { status: 200 });
      }

      case "calculate_revenue_split": {
        const { project_id, country_code, amount } = payload;

        const { data, error } = await supabase.rpc(
          "calculate_revenue_split_per_country",
          {
            p_project_id: project_id,
            p_country_code: country_code,
            p_amount: amount,
          }
        );

        if (error) throw error;

        return NextResponse.json(data, { status: 200 });
      }

      case "predict_conflicts": {
        const { data, error } = await supabase.rpc("predict_team_conflict", {
          p_tenant_id: user.id,
        });

        if (error) throw error;

        return NextResponse.json(data, { status: 200 });
      }

      case "generate_benchmarking_snapshot": {
        const { snapshot_type = "daily" } = payload;

        const { data, error } = await supabase.rpc(
          "generate_benchmarking_snapshot",
          {
            p_snapshot_type: snapshot_type,
          }
        );

        if (error) throw error;

        return NextResponse.json(data, { status: 200 });
      }

      case "train_ai_copilot_batch": {
        const { batch_id } = payload;

        const { data, error } = await supabase.rpc(
          "train_ai_copiolt_batch",
          {
            p_batch_id: batch_id,
          }
        );

        if (error) throw error;

        return NextResponse.json(data, { status: 200 });
      }

      case "get_benchmarking_data": {
        const { metric } = payload;

        const { data, error } = await supabase.rpc(
          "get_benchmarking_data",
          {
            p_tenant_id: user.id,
            p_metric: metric,
          }
        );

        if (error) throw error;

        return NextResponse.json(data, { status: 200 });
      }

      default:
        return NextResponse.json(
          { error: "Unknown action" },
          { status: 400 }
        );
    }
  } catch (error) {
    console.error("Team OS API Error:", error);
    return NextResponse.json(
      { error: "Internal server error" },
      { status: 500 }
    );
  }
}

// ============================================================================
// GET /api/team-os/members
// List team members with performance scores
// ============================================================================
export async function GET(request: NextRequest) {
  const supabase = await getSupabaseClient();
  const { searchParams } = new URL(request.url);

  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }

  try {
    const filter = searchParams.get("filter");
    const orderBy = searchParams.get("orderBy") || "performance_score";
    const order = searchParams.get("order") || "desc";

    let query = supabase
      .from("team_member_profiles")
      .select("*")
      .eq("tenant_id", user.id);

    if (filter) {
      query = query.or(`department.ilike.%${filter}%,first_name.ilike.%${filter}%`);
    }

    const { data, error } = await query.order(orderBy, { ascending: order === "asc" });

    if (error) throw error;

    return NextResponse.json(data, { status: 200 });
  } catch (error) {
    console.error("Error fetching team members:", error);
    return NextResponse.json(
      { error: "Internal server error" },
      { status: 500 }
    );
  }
}

// ============================================================================
// GET /api/team-os/org-charts
// Get current org chart
// ============================================================================
export async function getOrgChart(request: NextRequest) {
  const supabase = await getSupabaseClient();

  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }

  try {
    const { data, error } = await supabase
      .from("team_org_charts")
      .select("*")
      .eq("tenant_id", user.id)
      .eq("is_active", true)
      .single();

    if (error) throw error;

    return NextResponse.json(data, { status: 200 });
  } catch (error) {
    console.error("Error fetching org chart:", error);
    return NextResponse.json(
      { error: "Internal server error" },
      { status: 500 }
    );
  }
}

// ============================================================================
// GET /api/team-os/performance
// Get real-time performance dashboard
// ============================================================================
export async function getPerformanceDashboard(request: NextRequest) {
  const supabase = await getSupabaseClient();

  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }

  try {
    // Get top performers
    const { data: topPerformers, error: error1 } = await supabase
      .from("team_member_profiles")
      .select("*")
      .eq("tenant_id", user.id)
      .order("performance_score", { ascending: false })
      .limit(10);

    // Get conflicts
    const { data: conflicts, error: error2 } = await supabase
      .from("team_conflict_detection")
      .select("*")
      .eq("tenant_id", user.id)
      .eq("status", "alert");

    // Get hiring forecast
    const { data: hiringForecast, error: error3 } = await supabase
      .from("team_hiring_forecast")
      .select("*")
      .eq("tenant_id", user.id)
      .order("forecast_month", { ascending: false })
      .limit(1);

    if (error1 || error2 || error3)
      throw error1 || error2 || error3;

    return NextResponse.json(
      {
        topPerformers,
        conflicts,
        hiringForecast,
      },
      { status: 200 }
    );
  } catch (error) {
    console.error("Error fetching performance dashboard:", error);
    return NextResponse.json(
      { error: "Internal server error" },
      { status: 500 }
    );
  }
}

// ============================================================================
// GET /api/team-os/marketplace
// Get inter-company marketplace projects
// ============================================================================
export async function getMarketplaceProjects(request: NextRequest) {
  const supabase = await getSupabaseClient();

  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }

  try {
    const { data, error } = await supabase
      .from("team_inter_company_projects")
      .select("*")
      .or(`requesting_company_id.eq.${user.id},providing_company_id.eq.${user.id}`)
      .order("created_at", { ascending: false });

    if (error) throw error;

    return NextResponse.json(data, { status: 200 });
  } catch (error) {
    console.error("Error fetching marketplace projects:", error);
    return NextResponse.json(
      { error: "Internal server error" },
      { status: 500 }
    );
  }
}

// ============================================================================
// GET /api/team-os/benchmarking
// Get benchmarking data for tenant
// ============================================================================
export async function getBenchmarkingData(request: NextRequest) {
  const supabase = await getSupabaseClient();
  const { searchParams } = new URL(request.url);

  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }

  try {
    const metric = searchParams.get("metric") || "performance";

    // Check if user has active benchmarking subscription
    const { data: subscription, error: subError } = await supabase
      .from("team_benchmarking_subscriptions")
      .select("*")
      .eq("tenant_id", user.id)
      .eq("status", "active")
      .single();

    if (subError) {
      return NextResponse.json(
        { error: "No active benchmarking subscription" },
        { status: 403 }
      );
    }

    // Get benchmarking snapshots (anonymized)
    const { data: snapshots, error: snapError } = await supabase
      .from("team_benchmarking_snapshots")
      .select("*")
      .order("snapshot_date", { ascending: false })
      .limit(100);

    if (snapError) throw snapError;

    return NextResponse.json(
      {
        subscription_tier: subscription.tier,
        snapshots,
      },
      { status: 200 }
    );
  } catch (error) {
    console.error("Error fetching benchmarking data:", error);
    return NextResponse.json(
      { error: "Internal server error" },
      { status: 500 }
    );
  }
}

// ============================================================================
// POST /api/team-os/create-task
// Create new autonomous task
// ============================================================================
export async function createTask(request: NextRequest) {
  const supabase = await getSupabaseClient();

  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }

  try {
    const { title, description, required_skills, estimated_hours, priority, due_date, requester_person_id } = await request.json();

    const { data, error } = await supabase
      .from("team_autonomous_tasks")
      .insert({
        tenant_id: user.id,
        title,
        description,
        required_skills,
        estimated_hours,
        priority,
        due_date,
        requester_person_id,
        status: "open",
      })
      .select()
      .single();

    if (error) throw error;

    // Trigger autonomous assignment
    await supabase.rpc("assign_task_autonomous", {
      p_task_id: data.id,
      p_tenant_id: user.id,
    });

    return NextResponse.json(data, { status: 201 });
  } catch (error) {
    console.error("Error creating task:", error);
    return NextResponse.json(
      { error: "Internal server error" },
      { status: 500 }
    );
  }
}

// ============================================================================
// POST /api/team-os/create-inter-company-project
// Create inter-company marketplace project
// ============================================================================
export async function createInterCompanyProject(request: NextRequest) {
  const supabase = await getSupabaseClient();

  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  }

  try {
    const {
      title,
      description,
      required_skills,
      estimated_hours,
      estimated_budget,
      hourly_rate,
      currency,
      start_date,
      end_date,
      country_code,
    } = await request.json();

    const { data, error } = await supabase
      .from("team_inter_company_projects")
      .insert({
        requesting_company_id: user.id,
        title,
        description,
        required_skills,
        estimated_hours,
        estimated_budget,
        hourly_rate,
        currency,
        start_date,
        end_date,
        country_code,
        platform_fee_percent: 15,
        providing_company_revenue_percent: 85,
        status: "posted",
      })
      .select()
      .single();

    if (error) throw error;

    // Trigger freelancer matching
    await supabase.rpc("match_freelancer_to_project", {
      p_project_id: data.id,
    });

    return NextResponse.json(data, { status: 201 });
  } catch (error) {
    console.error("Error creating inter-company project:", error);
    return NextResponse.json(
      { error: "Internal server error" },
      { status: 500 }
    );
  }
}
