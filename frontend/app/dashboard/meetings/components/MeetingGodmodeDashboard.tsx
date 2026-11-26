'use client';

import { useEffect, useState } from 'react';
import { createClient } from '@/lib/supabase/client';
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card';
import { Badge } from '@/components/ui/badge';
import { Button } from '@/components/ui/button';
import { Alert, AlertDescription } from '@/components/ui/alert';
import { AlertTriangle, TrendingUp, Zap, Users, CheckCircle2, Clock } from 'lucide-react';

interface PrescientMeeting {
  meeting_id: string;
  title: string;
  meeting_type: string;
  prescience_confidence: number;
  severity: string;
  recommended_attendees: any[];
  estimated_impact: any;
  pre_reads_count: number;
  status: string;
}

interface MetricsData {
  meetings_this_month: number;
  decisions_proposed: number;
  decisions_executed: number;
  avg_decision_cycle_hours: number;
  effectiveness_score: number;
  estimated_monthly_charge: number;
  estimated_annual_value: number;
  roi_multiple: number;
}

export default function MeetingGodmodeDashboard({ tenantId }: { tenantId: string }) {
  const supabase = createClient();
  const [prescientMeetings, setPrescientMeetings] = useState<PrescientMeeting[]>([]);
  const [metrics, setMetrics] = useState<MetricsData | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    const fetchData = async () => {
      try {
        setLoading(true);

        // Fetch prescient meetings
        const { data: meetingsData, error: meetingsError } = await supabase
          .rpc('get_prescient_meetings', { p_tenant_id: tenantId });

        if (meetingsError) throw meetingsError;
        setPrescientMeetings(meetingsData || []);

        // Fetch metrics dashboard
        const { data: metricsData, error: metricsError } = await supabase
          .rpc('get_customer_metrics_dashboard', { p_tenant_id: tenantId });

        if (metricsError) throw metricsError;
        if (metricsData && metricsData.length > 0) {
          setMetrics(metricsData[0]);
        }
      } catch (err) {
        console.error('Error fetching data:', err);
        setError(err instanceof Error ? err.message : 'Failed to load data');
      } finally {
        setLoading(false);
      }
    };

    if (tenantId) {
      fetchData();
    }
  }, [tenantId, supabase]);

  if (loading) {
    return (
      <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4">
        {[1, 2, 3, 4].map((i) => (
          <Card key={i} className="animate-pulse">
            <CardContent className="pt-6 h-24 bg-muted rounded" />
          </Card>
        ))}
      </div>
    );
  }

  if (error) {
    return (
      <Alert variant="destructive">
        <AlertTriangle className="h-4 w-4" />
        <AlertDescription>{error}</AlertDescription>
      </Alert>
    );
  }

  return (
    <div className="space-y-6">
      {/* Key Metrics Cards */}
      <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4">
        <Card>
          <CardHeader className="pb-3">
            <CardTitle className="text-sm font-medium flex items-center gap-2">
              <Users className="h-4 w-4 text-blue-500" />
              This Month
            </CardTitle>
          </CardHeader>
          <CardContent>
            <div className="text-3xl font-bold">{metrics?.meetings_this_month || 0}</div>
            <p className="text-xs text-muted-foreground">meetings scheduled</p>
          </CardContent>
        </Card>

        <Card>
          <CardHeader className="pb-3">
            <CardTitle className="text-sm font-medium flex items-center gap-2">
              <CheckCircle2 className="h-4 w-4 text-green-500" />
              Decisions
            </CardTitle>
          </CardHeader>
          <CardContent>
            <div className="text-3xl font-bold">{metrics?.decisions_executed || 0}</div>
            <p className="text-xs text-muted-foreground">executed this month</p>
          </CardContent>
        </Card>

        <Card>
          <CardHeader className="pb-3">
            <CardTitle className="text-sm font-medium flex items-center gap-2">
              <Clock className="h-4 w-4 text-orange-500" />
              Cycle Time
            </CardTitle>
          </CardHeader>
          <CardContent>
            <div className="text-3xl font-bold">{Math.round(metrics?.avg_decision_cycle_hours || 0)}h</div>
            <p className="text-xs text-muted-foreground">avg decision cycle</p>
          </CardContent>
        </Card>

        <Card>
          <CardHeader className="pb-3">
            <CardTitle className="text-sm font-medium flex items-center gap-2">
              <TrendingUp className="h-4 w-4 text-purple-500" />
              ROI Multiple
            </CardTitle>
          </CardHeader>
          <CardContent>
            <div className="text-3xl font-bold">{metrics?.roi_multiple?.toFixed(1)}x</div>
            <p className="text-xs text-muted-foreground">estimated return</p>
          </CardContent>
        </Card>
      </div>

      {/* Revenue & Billing */}
      <Card>
        <CardHeader>
          <CardTitle>Decision-Based Billing</CardTitle>
          <CardDescription>Your meeting investment and estimated value</CardDescription>
        </CardHeader>
        <CardContent className="grid grid-cols-3 gap-4">
          <div className="border rounded-lg p-4">
            <p className="text-sm text-muted-foreground">Monthly Investment</p>
            <p className="text-2xl font-bold text-blue-600">
              ${(metrics?.estimated_monthly_charge || 0).toLocaleString(undefined, { maximumFractionDigits: 0 })}
            </p>
          </div>
          <div className="border rounded-lg p-4">
            <p className="text-sm text-muted-foreground">Annual Value</p>
            <p className="text-2xl font-bold text-green-600">
              ${(metrics?.estimated_annual_value || 0).toLocaleString(undefined, { maximumFractionDigits: 0 })}
            </p>
          </div>
          <div className="border rounded-lg p-4">
            <p className="text-sm text-muted-foreground">Effectiveness Score</p>
            <p className="text-2xl font-bold text-purple-600">
              {Math.round(metrics?.effectiveness_score || 0)}%
            </p>
          </div>
        </CardContent>
      </Card>

      {/* Prescient Meetings - AI Proposals */}
      <Card>
        <CardHeader>
          <CardTitle className="flex items-center gap-2">
            <Zap className="h-5 w-5 text-yellow-500" />
            AI-Proposed Meetings
          </CardTitle>
          <CardDescription>
            Godmode detected {prescientMeetings.length} meetings your business needs right now
          </CardDescription>
        </CardHeader>
        <CardContent className="space-y-3">
          {prescientMeetings.length === 0 ? (
            <p className="text-sm text-muted-foreground">No pending AI proposals</p>
          ) : (
            prescientMeetings.map((meeting) => (
              <div key={meeting.meeting_id} className="border rounded-lg p-4 space-y-2">
                <div className="flex items-start justify-between">
                  <div className="flex-1">
                    <h4 className="font-semibold">{meeting.title}</h4>
                    <p className="text-sm text-muted-foreground">{meeting.meeting_type}</p>
                  </div>
                  <Badge
                    variant={
                      meeting.severity === 'critical'
                        ? 'destructive'
                        : meeting.severity === 'high'
                          ? 'default'
                          : 'secondary'
                    }
                  >
                    {(meeting.prescience_confidence * 100).toFixed(0)}% confidence
                  </Badge>
                </div>

                <div className="grid grid-cols-2 gap-2 text-xs">
                  <div>
                    <span className="text-muted-foreground">Impact: </span>
                    <span className="font-semibold">
                      ${meeting.estimated_impact?.revenue_impact?.toLocaleString() || '0'}
                    </span>
                  </div>
                  <div>
                    <span className="text-muted-foreground">Pre-reads: </span>
                    <span className="font-semibold">{meeting.pre_reads_count} ready</span>
                  </div>
                </div>

                <div className="flex gap-2 pt-2">
                  <Button size="sm" variant="default">
                    Schedule Now
                  </Button>
                  <Button size="sm" variant="outline">
                    View Details
                  </Button>
                </div>
              </div>
            ))
          )}
        </CardContent>
      </Card>

      {/* Industry Playbook Status */}
      <Card>
        <CardHeader>
          <CardTitle>Your Meeting Operating System</CardTitle>
          <CardDescription>Industry-optimized meeting cadence is active</CardDescription>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="bg-green-50 border border-green-200 rounded-lg p-4">
            <div className="flex items-start gap-3">
              <CheckCircle2 className="h-5 w-5 text-green-600 mt-0.5" />
              <div>
                <p className="font-semibold text-green-900">Playbook Activated</p>
                <p className="text-sm text-green-700 mt-1">
                  Your industry playbook is running. Meetings are auto-scheduled based on operational rhythm.
                </p>
              </div>
            </div>
          </div>
          <Button variant="outline" className="w-full">
            Manage Playbook Settings
          </Button>
        </CardContent>
      </Card>
    </div>
  );
}
