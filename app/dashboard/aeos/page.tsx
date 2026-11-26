/**
 * AEOS Master Dashboard Page
 * /dashboard/aeos
 * Real-time autonomous economy orchestration interface
 */

import { createRouteHandlerClient } from "@supabase/auth-helpers-nextjs";
import { cookies } from "next/headers";
import { redirect } from "next/navigation";
import { AEOSDashboard } from "@/frontend/components/aeos/AEOSDashboard";

export const metadata = {
  title: "AEOS Master Dashboard | Getly ERP",
  description: "Autonomous Economy Operating System - All 7 phases orchestrated in real-time",
};

export default async function AEOSPage() {
  const cookieStore = cookies();
  const supabase = createRouteHandlerClient({ cookies: () => cookieStore });

  // Check authentication
  const {
    data: { session },
  } = await supabase.auth.getSession();

  if (!session) {
    redirect("/auth/login");
  }

  // Check if user has AEOS access (platform admin)
  const { data: profile } = await supabase
    .from("profiles")
    .select("role")
    .eq("id", session.user.id)
    .single();

  if (profile?.role !== "admin" && profile?.role !== "platform_admin") {
    redirect("/dashboard");
  }

  return (
    <div className="w-full min-h-screen bg-gradient-to-br from-slate-900 via-slate-800 to-slate-900">
      <AEOSDashboard />
    </div>
  );
}
