import React, { useState, useEffect } from 'react';
import { useRouter } from 'next/router';
import { useSupabase } from '@/hooks/useSupabase';
import { useAuth } from '@/context/AuthContext';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Input } from '@/components/ui/input';
import { Select } from '@/components/ui/select';
import { Badge } from '@/components/ui/badge';

interface LineageNode {
  depth: number;
  sourceSchema: string;
  sourceTable: string;
  sourceField: string;
  transformationType: string;
  confidenceScore: number;
  appliedAt: string;
}

export default function DataLineagePage() {
  const router = useRouter();
  const { tenant } = useAuth();
  const { supabase } = useSupabase();

  const [loading, setLoading] = useState(false);
  const [targetSchema, setTargetSchema] = useState('');
  const [targetTable, setTargetTable] = useState('');
  const [targetField, setTargetField] = useState('');
  const [upstreamData, setUpstreamData] = useState<LineageNode[]>([]);
  const [downstreamData, setDownstreamData] = useState<LineageNode[]>([]);
  const [circularDependencies, setCircularDependencies] = useState<any[]>([]);

  const fetchUpstreamLineage = async () => {
    if (!targetSchema || !targetTable || !targetField || !tenant) return;

    setLoading(true);
    try {
      const { data, error } = await supabase.rpc(
        'governance.get_data_lineage_upstream',
        {
          p_tenant: tenant.id,
          p_target_schema: targetSchema,
          p_target_table: targetTable,
          p_target_field: targetField,
          p_max_depth: 10
        }
      );

      if (error) throw error;
      setUpstreamData(data || []);
    } catch (error) {
      console.error('Error fetching upstream lineage:', error);
    } finally {
      setLoading(false);
    }
  };

  const fetchDownstreamLineage = async () => {
    if (!targetSchema || !targetTable || !targetField || !tenant) return;

    setLoading(true);
    try {
      const { data, error } = await supabase.rpc(
        'governance.get_data_lineage_downstream',
        {
          p_tenant: tenant.id,
          p_source_schema: targetSchema,
          p_source_table: targetTable,
          p_source_field: targetField,
          p_max_depth: 10
        }
      );

      if (error) throw error;
      setDownstreamData(data || []);
    } catch (error) {
      console.error('Error fetching downstream lineage:', error);
    } finally {
      setLoading(false);
    }
  };

  const checkCircularDependencies = async () => {
    if (!tenant) return;

    setLoading(true);
    try {
      const { data, error } = await supabase.rpc(
        'governance.detect_circular_lineage',
        {
          p_tenant: tenant.id
        }
      );

      if (error) throw error;
      setCircularDependencies(data || []);
    } catch (error) {
      console.error('Error detecting circular dependencies:', error);
    } finally {
      setLoading(false);
    }
  };

  return (
    <div className="p-6">
      <div className="mb-8">
        <h1 className="text-3xl font-bold mb-2">Data Lineage</h1>
        <p className="text-gray-600">Track data sources, transformations, and audit trails</p>
      </div>

      <div className="grid grid-cols-1 lg:grid-cols-2 gap-6">
        {/* Input Section */}
        <Card className="p-6">
          <h2 className="text-xl font-semibold mb-4">Select Field to Trace</h2>

          <div className="space-y-4">
            <div>
              <label className="block text-sm font-medium mb-2">Schema</label>
              <Input
                value={targetSchema}
                onChange={(e) => setTargetSchema(e.target.value)}
                placeholder="e.g., accounting"
              />
            </div>

            <div>
              <label className="block text-sm font-medium mb-2">Table</label>
              <Input
                value={targetTable}
                onChange={(e) => setTargetTable(e.target.value)}
                placeholder="e.g., invoices"
              />
            </div>

            <div>
              <label className="block text-sm font-medium mb-2">Field</label>
              <Input
                value={targetField}
                onChange={(e) => setTargetField(e.target.value)}
                placeholder="e.g., revenue"
              />
            </div>

            <div className="space-y-2">
              <Button
                onClick={fetchUpstreamLineage}
                disabled={loading || !targetSchema || !targetTable || !targetField}
                className="w-full"
              >
                Trace Upstream Sources
              </Button>

              <Button
                onClick={fetchDownstreamLineage}
                disabled={loading || !targetSchema || !targetTable || !targetField}
                variant="outline"
                className="w-full"
              >
                Trace Downstream Impact
              </Button>

              <Button
                onClick={checkCircularDependencies}
                disabled={loading}
                variant="outline"
                className="w-full"
              >
                Check Circular Dependencies
              </Button>
            </div>
          </div>
        </Card>

        {/* Summary Section */}
        <Card className="p-6">
          <h2 className="text-xl font-semibold mb-4">Summary</h2>

          <div className="space-y-4">
            <div>
              <p className="text-sm text-gray-600">Upstream Sources</p>
              <p className="text-2xl font-bold">{upstreamData.length}</p>
            </div>

            <div>
              <p className="text-sm text-gray-600">Downstream Uses</p>
              <p className="text-2xl font-bold">{downstreamData.length}</p>
            </div>

            <div>
              <p className="text-sm text-gray-600">Circular Dependencies Found</p>
              <p className="text-2xl font-bold text-red-600">{circularDependencies.length}</p>
            </div>
          </div>
        </Card>
      </div>

      {/* Upstream Lineage */}
      {upstreamData.length > 0 && (
        <Card className="p-6 mt-6">
          <h2 className="text-xl font-semibold mb-4">Upstream Data Flow</h2>
          <div className="space-y-3 max-h-96 overflow-y-auto">
            {upstreamData.map((node, idx) => (
              <div key={idx} className="border rounded p-3 bg-blue-50">
                <div className="flex items-center justify-between mb-2">
                  <span className="font-mono text-sm">
                    Level {node.depth}: {node.sourceSchema}.{node.sourceTable}.{node.sourceField}
                  </span>
                  <Badge>{node.transformationType}</Badge>
                </div>
                <div className="text-xs text-gray-600">
                  <p>Confidence: {(node.confidenceScore * 100).toFixed(0)}%</p>
                  <p>Applied: {new Date(node.appliedAt).toLocaleDateString()}</p>
                </div>
              </div>
            ))}
          </div>
        </Card>
      )}

      {/* Downstream Lineage */}
      {downstreamData.length > 0 && (
        <Card className="p-6 mt-6">
          <h2 className="text-xl font-semibold mb-4">Downstream Data Flow</h2>
          <div className="space-y-3 max-h-96 overflow-y-auto">
            {downstreamData.map((node, idx) => (
              <div key={idx} className="border rounded p-3 bg-green-50">
                <div className="flex items-center justify-between mb-2">
                  <span className="font-mono text-sm">
                    Level {node.depth}: {node.targetSchema}.{node.targetTable}.{node.targetField}
                  </span>
                  <Badge variant="secondary">{node.transformationType}</Badge>
                </div>
                <div className="text-xs text-gray-600">
                  <p>Confidence: {(node.confidenceScore * 100).toFixed(0)}%</p>
                  <p>Applied: {new Date(node.appliedAt).toLocaleDateString()}</p>
                </div>
              </div>
            ))}
          </div>
        </Card>
      )}

      {/* Circular Dependencies Warning */}
      {circularDependencies.length > 0 && (
        <Card className="p-6 mt-6 border-red-300 bg-red-50">
          <h2 className="text-xl font-semibold mb-4 text-red-900">Circular Dependencies Detected</h2>
          <div className="space-y-3 max-h-96 overflow-y-auto">
            {circularDependencies.map((dep, idx) => (
              <div key={idx} className="border border-red-300 rounded p-3 bg-white">
                <div className="font-mono text-sm">
                  {dep.source_schema}.{dep.source_table}.{dep.source_field}
                  <span className="mx-2 text-red-600">→</span>
                  {dep.target_schema}.{dep.target_table}.{dep.target_field}
                </div>
              </div>
            ))}
          </div>
        </Card>
      )}
    </div>
  );
}
