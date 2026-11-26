'use client';

import { useEffect, useState } from 'react';
import { createClient } from '@/lib/supabase/client';
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card';
import { Button } from '@/components/ui/button';
import { Badge } from '@/components/ui/badge';
import { Alert, AlertDescription } from '@/components/ui/alert';
import { CheckCircle2, AlertTriangle, Loader2, ChevronRight } from 'lucide-react';

interface Decision {
  id: string;
  meeting_id: string;
  decision_title: string;
  decision_description: string;
  approval_status: 'pending' | 'approved' | 'rejected' | 'escalated';
  chosen_scenario_id: string;
  financial_impact_predicted: number;
  implementation_timeline_days: number;
  created_at: string;
}

interface ExecutionStatus {
  execution_id: string;
  target_module: string;
  action_type: string;
  status: 'pending' | 'in_progress' | 'completed' | 'failed';
  error_message?: string;
}

export default function DecisionExecutor({ tenantId }: { tenantId: string }) {
  const supabase = createClient();
  const [decisions, setDecisions] = useState<Decision[]>([]);
  const [executionStatuses, setExecutionStatuses] = useState<Record<string, ExecutionStatus[]>>({});
  const [loading, setLoading] = useState(true);
  const [approving, setApproving] = useState<string | null>(null);
  const [executing, setExecuting] = useState<string | null>(null);

  useEffect(() => {
    const fetchDecisions = async () => {
      try {
        const { data, error } = await supabase
          .from('meeting_decisions')
          .select('*')
          .eq('tenant_id', tenantId)
          .order('created_at', { ascending: false })
          .limit(10);

        if (error) throw error;
        setDecisions(data || []);

        // Fetch execution statuses for each decision
        if (data && data.length > 0) {
          const statuses: Record<string, ExecutionStatus[]> = {};
          for (const decision of data) {
            const { data: execData } = await supabase
              .from('meeting_executions')
              .select('*')
              .eq('decision_id', decision.id);
            statuses[decision.id] = execData || [];
          }
          setExecutionStatuses(statuses);
        }
      } catch (err) {
        console.error('Error fetching decisions:', err);
      } finally {
        setLoading(false);
      }
    };

    if (tenantId) {
      fetchDecisions();
    }
  }, [tenantId, supabase]);

  const handleApproveDecision = async (decisionId: string) => {
    try {
      setApproving(decisionId);
      const { data: userData } = await supabase.auth.getUser();

      if (!userData.user?.id) throw new Error('No user ID');

      const { error } = await supabase.rpc('approve_decision', {
        p_decision_id: decisionId,
        p_approved_by: userData.user.id,
        p_approval_notes: 'Approved via dashboard',
      });

      if (error) throw error;

      // Refresh decisions
      const { data } = await supabase
        .from('meeting_decisions')
        .select('*')
        .eq('id', decisionId)
        .single();

      setDecisions((prev) => prev.map((d) => (d.id === decisionId ? data : d)));
    } catch (err) {
      console.error('Error approving decision:', err);
    } finally {
      setApproving(null);
    }
  };

  const handleExecuteDecision = async (decisionId: string) => {
    try {
      setExecuting(decisionId);
      const { data: userData } = await supabase.auth.getUser();

      if (!userData.user?.id) throw new Error('No user ID');

      const { data, error } = await supabase.rpc('execute_decision', {
        p_decision_id: decisionId,
        p_executed_by: userData.user.id,
      });

      if (error) throw error;

      // Update execution statuses
      setExecutionStatuses((prev) => ({
        ...prev,
        [decisionId]: data || [],
      }));
    } catch (err) {
      console.error('Error executing decision:', err);
    } finally {
      setExecuting(null);
    }
  };

  if (loading) {
    return <div className="text-center py-8">Loading decisions...</div>;
  }

  return (
    <div className="space-y-4">
      <div className="flex items-center justify-between">
        <h3 className="text-lg font-semibold">Decisions Pending Action</h3>
        <Badge variant="secondary">{decisions.length} decisions</Badge>
      </div>

      {decisions.length === 0 ? (
        <Card>
          <CardContent className="pt-6">
            <p className="text-center text-muted-foreground">No pending decisions</p>
          </CardContent>
        </Card>
      ) : (
        decisions.map((decision) => (
          <Card key={decision.id}>
            <CardHeader>
              <div className="flex items-start justify-between">
                <div className="flex-1">
                  <CardTitle className="text-base">{decision.decision_title}</CardTitle>
                  <CardDescription className="mt-1">{decision.decision_description}</CardDescription>
                </div>
                <Badge
                  variant={
                    decision.approval_status === 'approved'
                      ? 'default'
                      : decision.approval_status === 'rejected'
                        ? 'destructive'
                        : 'secondary'
                  }
                >
                  {decision.approval_status}
                </Badge>
              </div>
            </CardHeader>

            <CardContent className="space-y-4">
              {/* Financial Impact */}
              <div className="grid grid-cols-2 gap-4">
                <div className="border rounded-lg p-3">
                  <p className="text-sm text-muted-foreground">Financial Impact</p>
                  <p className="text-lg font-semibold">
                    ${decision.financial_impact_predicted?.toLocaleString() || '0'}
                  </p>
                </div>
                <div className="border rounded-lg p-3">
                  <p className="text-sm text-muted-foreground">Timeline</p>
                  <p className="text-lg font-semibold">{decision.implementation_timeline_days} days</p>
                </div>
              </div>

              {/* Execution Status */}
              {executionStatuses[decision.id]?.length > 0 && (
                <div className="space-y-2">
                  <p className="text-sm font-semibold">Execution Status</p>
                  {executionStatuses[decision.id].map((exec) => (
                    <div key={exec.execution_id} className="flex items-center justify-between p-2 bg-muted rounded">
                      <div className="flex items-center gap-2">
                        {exec.status === 'completed' && (
                          <CheckCircle2 className="h-4 w-4 text-green-600" />
                        )}
                        {exec.status === 'failed' && (
                          <AlertTriangle className="h-4 w-4 text-red-600" />
                        )}
                        {exec.status === 'in_progress' && (
                          <Loader2 className="h-4 w-4 text-blue-600 animate-spin" />
                        )}
                        <span className="text-sm">
                          {exec.target_module}: {exec.action_type}
                        </span>
                      </div>
                      <Badge variant="outline" className="text-xs">
                        {exec.status}
                      </Badge>
                    </div>
                  ))}
                </div>
              )}

              {/* Action Buttons */}
              <div className="flex gap-2 pt-2">
                {decision.approval_status === 'pending' && (
                  <Button
                    onClick={() => handleApproveDecision(decision.id)}
                    disabled={approving === decision.id}
                    className="flex-1"
                  >
                    {approving === decision.id ? (
                      <>
                        <Loader2 className="h-4 w-4 mr-2 animate-spin" />
                        Approving...
                      </>
                    ) : (
                      <>
                        <CheckCircle2 className="h-4 w-4 mr-2" />
                        Approve
                      </>
                    )}
                  </Button>
                )}

                {decision.approval_status === 'approved' && (
                  <Button
                    onClick={() => handleExecuteDecision(decision.id)}
                    disabled={executing === decision.id}
                    variant="default"
                    className="flex-1"
                  >
                    {executing === decision.id ? (
                      <>
                        <Loader2 className="h-4 w-4 mr-2 animate-spin" />
                        Executing...
                      </>
                    ) : (
                      <>
                        Execute Across All Modules
                        <ChevronRight className="h-4 w-4 ml-2" />
                      </>
                    )}
                  </Button>
                )}

                <Button variant="outline" className="flex-1">
                  View Details
                </Button>
              </div>
            </CardContent>
          </Card>
        ))
      )}
    </div>
  );
}
