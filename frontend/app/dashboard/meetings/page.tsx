import { createClient } from '@/lib/supabase/server';
import { redirect } from 'next/navigation';
import MeetingGodmodeDashboard from '@/app/dashboard/meetings/components/MeetingGodmodeDashboard';
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card';
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs';

export const metadata = {
  title: 'Meetings - Godmode Intelligence',
  description: 'AI-powered meeting orchestration, decision automation, and revenue optimization',
};

export default async function MeetingsPage() {
  const supabase = createClient();

  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    redirect('/login');
  }

  // Get tenant info
  const { data: tenantData } = await supabase
    .from('tenants')
    .select('id, company_name')
    .eq('id', user.user_metadata?.tenant_id)
    .single();

  if (!tenantData) {
    redirect('/login');
  }

  return (
    <div className="space-y-8">
      <div>
        <h1 className="text-4xl font-bold tracking-tight">Meeting Godmode</h1>
        <p className="text-muted-foreground mt-2">
          AI predicts needed meetings. Decisions execute automatically. Revenue scales per decision velocity.
        </p>
      </div>

      <Tabs defaultValue="dashboard" className="w-full">
        <TabsList className="grid w-full grid-cols-4">
          <TabsTrigger value="dashboard">Dashboard</TabsTrigger>
          <TabsTrigger value="schedule">Schedule</TabsTrigger>
          <TabsTrigger value="decisions">Decisions</TabsTrigger>
          <TabsTrigger value="analytics">Analytics</TabsTrigger>
        </TabsList>

        <TabsContent value="dashboard" className="space-y-6">
          <MeetingGodmodeDashboard tenantId={tenantData.id} />
        </TabsContent>

        <TabsContent value="schedule" className="space-y-6">
          <Card>
            <CardHeader>
              <CardTitle>Meeting Schedule</CardTitle>
              <CardDescription>
                Your industry-optimized meeting cadence, prescient proposals, and calendar
              </CardDescription>
            </CardHeader>
            <CardContent>
              <div className="text-center py-12">
                <p className="text-muted-foreground">Meeting scheduler component loading...</p>
              </div>
            </CardContent>
          </Card>
        </TabsContent>

        <TabsContent value="decisions" className="space-y-6">
          <Card>
            <CardHeader>
              <CardTitle>Meeting Decisions & Execution</CardTitle>
              <CardDescription>
                Track decisions proposed, approved, executed, and their outcomes
              </CardDescription>
            </CardHeader>
            <CardContent>
              <div className="text-center py-12">
                <p className="text-muted-foreground">Decision tracker component loading...</p>
              </div>
            </CardContent>
          </Card>
        </TabsContent>

        <TabsContent value="analytics" className="space-y-6">
          <Card>
            <CardHeader>
              <CardTitle>Decision Velocity & Revenue Analytics</CardTitle>
              <CardDescription>
                ROI per meeting, decision cycle time, billing, and expansion opportunities
              </CardDescription>
            </CardHeader>
            <CardContent>
              <div className="text-center py-12">
                <p className="text-muted-foreground">Analytics dashboard component loading...</p>
              </div>
            </CardContent>
          </Card>
        </TabsContent>
      </Tabs>
    </div>
  );
}
