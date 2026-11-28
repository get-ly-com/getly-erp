import React, { useState, useEffect } from 'react';
import { useSupabase } from '@/hooks/useSupabase';
import { useAuth } from '@/context/AuthContext';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Badge } from '@/components/ui/badge';
import { Checkbox } from '@/components/ui/checkbox';

interface DataFlag {
  id: string;
  schemaName: string;
  tableName: string;
  recordId: string;
  sourceType: string;
  confidenceScore: number;
  requiresHumanReview: boolean;
  reviewStatus: string;
  createdAt: string;
}

interface DataSummary {
  totalRecords: number;
  realBusinessRecords: number;
  importedLegacyRecords: number;
  demoRecords: number;
  aiEstimateRecords: number;
  aiEstimatesPendingReview: number;
  avgEstimateConfidence: number;
}

export default function DataFlagsPage() {
  const { tenant } = useAuth();
  const { supabase } = useSupabase();

  const [loading, setLoading] = useState(true);
  const [summary, setSummary] = useState<DataSummary | null>(null);
  const [recordsNeedingReview, setRecordsNeedingReview] = useState<DataFlag[]>([]);
  const [allFlags, setAllFlags] = useState<DataFlag[]>([]);
  const [filterType, setFilterType] = useState('ai_estimate');
  const [selectedForReview, setSelectedForReview] = useState<Set<string>>(new Set());

  useEffect(() => {
    if (tenant) {
      fetchDataSummary();
      fetchRecordsNeedingReview();
      fetchAllFlags();
    }
  }, [tenant, filterType]);

  const fetchDataSummary = async () => {
    if (!tenant) return;

    try {
      const { data, error } = await supabase.rpc(
        'governance.get_data_summary',
        { p_tenant: tenant.id }
      );

      if (error) throw error;
      setSummary(data?.[0] || null);
    } catch (error) {
      console.error('Error fetching summary:', error);
    }
  };

  const fetchRecordsNeedingReview = async () => {
    if (!tenant) return;

    try {
      const { data, error } = await supabase.rpc(
        'governance.get_records_needing_review',
        { p_tenant: tenant.id }
      );

      if (error) throw error;
      setRecordsNeedingReview(data || []);
    } catch (error) {
      console.error('Error fetching records needing review:', error);
    }
  };

  const fetchAllFlags = async () => {
    if (!tenant) return;

    setLoading(true);
    try {
      const { data, error } = await supabase
        .from('governance.data_source_flags')
        .select('*')
        .eq('tenant_id', tenant.id)
        .eq('source_type', filterType)
        .order('confidence_score', { ascending: true })
        .limit(100);

      if (error) throw error;
      setAllFlags(data || []);
    } catch (error) {
      console.error('Error fetching flags:', error);
    } finally {
      setLoading(false);
    }
  };

  const reviewFlag = async (flagId: string, status: string, comments?: string) => {
    if (!tenant) return;

    try {
      const { error } = await supabase.rpc(
        'governance.review_ai_estimate',
        {
          p_flag_id: flagId,
          p_reviewed_by: tenant.id,
          p_review_status: status,
          p_review_comments: comments
        }
      );

      if (error) throw error;
      fetchRecordsNeedingReview();
      fetchAllFlags();
    } catch (error) {
      console.error('Error reviewing flag:', error);
    }
  };

  const confirmAsHumanVerified = async (flagId: string) => {
    if (!tenant) return;

    try {
      const { error } = await supabase.rpc(
        'governance.confirm_data_as_human_verified',
        {
          p_flag_id: flagId,
          p_confirmed_by: tenant.id
        }
      );

      if (error) throw error;
      fetchRecordsNeedingReview();
      fetchAllFlags();
    } catch (error) {
      console.error('Error confirming data:', error);
    }
  };

  const getSourceBadgeColor = (source: string) => {
    switch (source) {
      case 'real_business':
        return 'bg-green-100 text-green-800';
      case 'imported_legacy':
        return 'bg-blue-100 text-blue-800';
      case 'demo':
        return 'bg-purple-100 text-purple-800';
      case 'ai_estimate':
        return 'bg-orange-100 text-orange-800';
      default:
        return 'bg-gray-100 text-gray-800';
    }
  };

  const getConfidenceColor = (confidence: number) => {
    if (confidence >= 0.9) return 'text-green-600';
    if (confidence >= 0.75) return 'text-yellow-600';
    if (confidence >= 0.5) return 'text-orange-600';
    return 'text-red-600';
  };

  return (
    <div className="p-6">
      <div className="mb-8">
        <h1 className="text-3xl font-bold mb-2">Data Quality & Source Flags</h1>
        <p className="text-gray-600">Track AI estimates, imported data, and human confirmations</p>
      </div>

      {/* Summary Cards */}
      {summary && (
        <div className="grid grid-cols-2 md:grid-cols-4 gap-4 mb-6">
          <Card className="p-4">
            <p className="text-sm text-gray-600">Total Records</p>
            <p className="text-2xl font-bold">{summary.totalRecords.toLocaleString()}</p>
          </Card>
          <Card className="p-4 border-green-300 bg-green-50">
            <p className="text-sm text-green-800">Real Business Data</p>
            <p className="text-2xl font-bold text-green-700">{summary.realBusinessRecords.toLocaleString()}</p>
          </Card>
          <Card className="p-4 border-blue-300 bg-blue-50">
            <p className="text-sm text-blue-800">Imported Legacy</p>
            <p className="text-2xl font-bold text-blue-700">{summary.importedLegacyRecords.toLocaleString()}</p>
          </Card>
          <Card className="p-4 border-orange-300 bg-orange-50">
            <p className="text-sm text-orange-800">AI Estimates</p>
            <p className="text-2xl font-bold text-orange-700">{summary.aiEstimateRecords.toLocaleString()}</p>
            <p className="text-xs text-orange-700 mt-1">
              {summary.aiEstimatesPendingReview} pending review
            </p>
          </Card>
        </div>
      )}

      {/* Critical Alert */}
      {summary && summary.aiEstimatesPendingReview > 0 && (
        <Card className="p-4 mb-6 border-red-300 bg-red-50">
          <div className="flex items-center gap-2">
            <span className="text-red-600 text-xl font-bold">!</span>
            <span className="text-red-900">
              <strong>{summary.aiEstimatesPendingReview} AI estimates</strong> require human review
            </span>
          </div>
        </Card>
      )}

      {/* Records Needing Review */}
      {recordsNeedingReview.length > 0 && (
        <Card className="p-6 mb-6">
          <h2 className="text-lg font-semibold mb-4 text-red-900">
            AI Estimates Pending Review ({recordsNeedingReview.length})
          </h2>
          <div className="space-y-3 max-h-96 overflow-y-auto">
            {recordsNeedingReview.map((record) => (
              <div key={record.id} className="border border-red-200 rounded p-4 bg-red-50">
                <div className="flex items-start justify-between mb-2">
                  <div>
                    <p className="font-mono text-sm">
                      {record.schemaName}.{record.tableName}#{record.recordId}
                    </p>
                    <p className="text-sm text-gray-600">
                      Created: {new Date(record.createdAt).toLocaleDateString()}
                    </p>
                  </div>
                  <span className={`text-lg font-bold ${getConfidenceColor(record.confidenceScore)}`}>
                    {(record.confidenceScore * 100).toFixed(0)}% confidence
                  </span>
                </div>
                <div className="flex gap-2">
                  <Button
                    onClick={() => reviewFlag(record.id, 'approved')}
                    size="sm"
                    className="bg-green-600"
                  >
                    Approve
                  </Button>
                  <Button
                    onClick={() => reviewFlag(record.id, 'rejected')}
                    variant="destructive"
                    size="sm"
                  >
                    Reject
                  </Button>
                  <Button
                    onClick={() => confirmAsHumanVerified(record.id)}
                    variant="outline"
                    size="sm"
                  >
                    Confirm
                  </Button>
                </div>
              </div>
            ))}
          </div>
        </Card>
      )}

      {/* All Flags */}
      <Card className="p-6">
        <div className="flex items-center justify-between mb-4">
          <h2 className="text-lg font-semibold">Data Source Flags</h2>
          <select
            value={filterType}
            onChange={(e) => setFilterType(e.target.value)}
            className="px-3 py-2 border rounded"
          >
            <option value="real_business">Real Business</option>
            <option value="imported_legacy">Imported Legacy</option>
            <option value="demo">Demo</option>
            <option value="ai_estimate">AI Estimates</option>
          </select>
        </div>

        {allFlags.length === 0 ? (
          <p className="text-gray-600 text-center py-8">No records found</p>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead className="bg-gray-50">
                <tr>
                  <th className="px-4 py-2 text-left font-semibold">Record</th>
                  <th className="px-4 py-2 text-center font-semibold">Source Type</th>
                  <th className="px-4 py-2 text-center font-semibold">Confidence</th>
                  <th className="px-4 py-2 text-center font-semibold">Status</th>
                  <th className="px-4 py-2 text-center font-semibold">Created</th>
                </tr>
              </thead>
              <tbody>
                {allFlags.map((flag) => (
                  <tr key={flag.id} className="border-t hover:bg-gray-50">
                    <td className="px-4 py-3 font-mono text-xs">
                      {flag.schemaName}.{flag.tableName}#{flag.recordId.substring(0, 8)}
                    </td>
                    <td className="px-4 py-3 text-center">
                      <Badge className={getSourceBadgeColor(flag.sourceType)}>
                        {flag.sourceType.replace(/_/g, ' ')}
                      </Badge>
                    </td>
                    <td className="px-4 py-3 text-center">
                      {flag.sourceType === 'ai_estimate' ? (
                        <span className={`font-bold ${getConfidenceColor(flag.confidenceScore)}`}>
                          {(flag.confidenceScore * 100).toFixed(0)}%
                        </span>
                      ) : (
                        '—'
                      )}
                    </td>
                    <td className="px-4 py-3 text-center">
                      {flag.requiresHumanReview ? (
                        <Badge className="bg-red-100 text-red-800">Review Needed</Badge>
                      ) : (
                        <Badge className="bg-green-100 text-green-800">
                          {flag.reviewStatus || 'Flagged'}
                        </Badge>
                      )}
                    </td>
                    <td className="px-4 py-3 text-center text-xs text-gray-600">
                      {new Date(flag.createdAt).toLocaleDateString()}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>
    </div>
  );
}
