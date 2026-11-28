import React, { useState, useEffect } from 'react';
import { useSupabase } from '@/hooks/useSupabase';
import { useAuth } from '@/context/AuthContext';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Badge } from '@/components/ui/badge';
import { Progress } from '@/components/ui/progress';

interface QualityMetric {
  metricId: string;
  objectType: 'table' | 'field';
  objectName: string;
  overallScore: number;
  completenessScore: number;
  accuracyScore: number;
  consistencyScore: number;
  timelinessScore: number;
  hasAlerts: boolean;
  lastScoredAt: string;
}

export default function DataQualityPage() {
  const { tenant } = useAuth();
  const { supabase } = useSupabase();

  const [loading, setLoading] = useState(true);
  const [qualityData, setQualityData] = useState<QualityMetric[]>([]);
  const [lowQualityFields, setLowQualityFields] = useState<any[]>([]);
  const [threshold, setThreshold] = useState(90);

  useEffect(() => {
    if (tenant) {
      fetchQualityData();
    }
  }, [tenant]);

  const fetchQualityData = async () => {
    if (!tenant) return;

    setLoading(true);
    try {
      const { data, error } = await supabase.rpc(
        'governance.get_quality_summary',
        { p_tenant: tenant.id }
      );

      if (error) throw error;
      setQualityData(data || []);
    } catch (error) {
      console.error('Error fetching quality data:', error);
    } finally {
      setLoading(false);
    }
  };

  const fetchLowQualityFields = async () => {
    if (!tenant) return;

    setLoading(true);
    try {
      const { data, error } = await supabase.rpc(
        'governance.get_low_quality_fields',
        { p_tenant: tenant.id, p_threshold: threshold }
      );

      if (error) throw error;
      setLowQualityFields(data || []);
    } catch (error) {
      console.error('Error fetching low quality fields:', error);
    } finally {
      setLoading(false);
    }
  };

  const scoreQuality = async (schema: string, table: string) => {
    if (!tenant) return;

    try {
      const { data, error } = await supabase.rpc(
        'governance.score_table_quality',
        {
          p_tenant: tenant.id,
          p_schema_name: schema,
          p_table_name: table,
          p_scored_by: tenant.id
        }
      );

      if (error) throw error;
      fetchQualityData();
    } catch (error) {
      console.error('Error scoring quality:', error);
    }
  };

  const getScoreColor = (score: number) => {
    if (score >= 95) return 'text-green-600';
    if (score >= 90) return 'text-yellow-600';
    if (score >= 80) return 'text-orange-600';
    return 'text-red-600';
  };

  const getScoreBadgeColor = (score: number) => {
    if (score >= 95) return 'bg-green-100 text-green-800';
    if (score >= 90) return 'bg-yellow-100 text-yellow-800';
    if (score >= 80) return 'bg-orange-100 text-orange-800';
    return 'bg-red-100 text-red-800';
  };

  return (
    <div className="p-6">
      <div className="mb-8">
        <h1 className="text-3xl font-bold mb-2">Data Quality Dashboard</h1>
        <p className="text-gray-600">Monitor completeness, accuracy, consistency, and timeliness</p>
      </div>

      {/* Quality Summary Cards */}
      <div className="grid grid-cols-2 md:grid-cols-4 gap-4 mb-6">
        {[
          { label: 'Tables', value: qualityData.filter(q => q.objectType === 'table').length },
          { label: 'Fields', value: qualityData.filter(q => q.objectType === 'field').length },
          { label: 'With Alerts', value: qualityData.filter(q => q.hasAlerts).length },
          { label: 'Low Quality', value: lowQualityFields.length }
        ].map((stat) => (
          <Card key={stat.label} className="p-4">
            <p className="text-sm text-gray-600">{stat.label}</p>
            <p className="text-2xl font-bold">{stat.value}</p>
          </Card>
        ))}
      </div>

      {/* Filter Section */}
      <Card className="p-6 mb-6">
        <h2 className="text-lg font-semibold mb-4">Find Low Quality Data</h2>
        <div className="flex gap-4">
          <div className="flex-1">
            <label className="block text-sm font-medium mb-2">Score Threshold</label>
            <input
              type="range"
              min="0"
              max="100"
              value={threshold}
              onChange={(e) => setThreshold(parseInt(e.target.value))}
              className="w-full"
            />
            <span className="text-sm text-gray-600">Show fields below {threshold}%</span>
          </div>
          <div className="flex items-end">
            <Button onClick={fetchLowQualityFields} disabled={loading}>
              Search
            </Button>
          </div>
        </div>
      </Card>

      {/* Quality Metrics Table */}
      <Card className="p-6 mb-6">
        <h2 className="text-lg font-semibold mb-4">All Quality Metrics</h2>
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead className="bg-gray-50">
              <tr>
                <th className="px-4 py-2 text-left font-semibold">Object</th>
                <th className="px-4 py-2 text-left font-semibold">Type</th>
                <th className="px-4 py-2 text-center font-semibold">Overall</th>
                <th className="px-4 py-2 text-center font-semibold">Completeness</th>
                <th className="px-4 py-2 text-center font-semibold">Accuracy</th>
                <th className="px-4 py-2 text-center font-semibold">Consistency</th>
                <th className="px-4 py-2 text-center font-semibold">Timeliness</th>
                <th className="px-4 py-2 text-center font-semibold">Status</th>
              </tr>
            </thead>
            <tbody>
              {qualityData.map((metric) => (
                <tr key={metric.metricId} className="border-t hover:bg-gray-50">
                  <td className="px-4 py-3">{metric.objectName}</td>
                  <td className="px-4 py-3">{metric.objectType}</td>
                  <td className={`px-4 py-3 text-center font-semibold ${getScoreColor(metric.overallScore)}`}>
                    {metric.overallScore.toFixed(1)}%
                  </td>
                  <td className="px-4 py-3 text-center">{metric.completenessScore.toFixed(1)}%</td>
                  <td className="px-4 py-3 text-center">{metric.accuracyScore.toFixed(1)}%</td>
                  <td className="px-4 py-3 text-center">{metric.consistencyScore.toFixed(1)}%</td>
                  <td className="px-4 py-3 text-center">{metric.timelinessScore.toFixed(1)}%</td>
                  <td className="px-4 py-3 text-center">
                    {metric.hasAlerts ? (
                      <Badge className="bg-red-100 text-red-800">Alert</Badge>
                    ) : (
                      <Badge className="bg-green-100 text-green-800">OK</Badge>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </Card>

      {/* Low Quality Fields */}
      {lowQualityFields.length > 0 && (
        <Card className="p-6">
          <h2 className="text-lg font-semibold mb-4">Low Quality Fields (Below {threshold}%)</h2>
          <div className="space-y-4 max-h-96 overflow-y-auto">
            {lowQualityFields.map((field) => (
              <div key={field.metric_id} className="border rounded p-4">
                <div className="flex items-center justify-between mb-2">
                  <span className="font-mono font-medium">
                    {field.table_name}.{field.field_name}
                  </span>
                  <span className={`text-lg font-bold ${getScoreColor(field.overall_score)}`}>
                    {field.overall_score.toFixed(1)}%
                  </span>
                </div>
                <div className="mb-3">
                  <Progress value={field.overall_score} />
                </div>
                <div className="text-xs text-gray-600">
                  <p>Open Issues: {field.issue_count}</p>
                  <p>Last Scored: {new Date(field.last_scored_at).toLocaleDateString()}</p>
                </div>
              </div>
            ))}
          </div>
        </Card>
      )}
    </div>
  );
}
