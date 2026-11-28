import React, { useState, useEffect } from 'react';
import { useSupabase } from '@/hooks/useSupabase';
import { useAuth } from '@/context/AuthContext';
import { Button } from '@/components/ui/button';
import { Card } from '@/components/ui/card';
import { Input } from '@/components/ui/input';
import { Select } from '@/components/ui/select';
import { Badge } from '@/components/ui/badge';

interface MasterDataEntity {
  id: string;
  code: string;
  name: string;
  entityType: string;
  originalSource: string;
  qualityScore: number;
  versionNumber: number;
  createdAt: string;
  updatedAt: string;
}

export default function MasterDataPage() {
  const { tenant } = useAuth();
  const { supabase } = useSupabase();

  const [loading, setLoading] = useState(true);
  const [entities, setEntities] = useState<MasterDataEntity[]>([]);
  const [selectedEntity, setSelectedEntity] = useState<MasterDataEntity | null>(null);
  const [history, setHistory] = useState<any[]>([]);
  const [entityType, setEntityType] = useState('customer');
  const [searchCode, setSearchCode] = useState('');
  const [showHistory, setShowHistory] = useState(false);

  const entityTypes = ['customer', 'vendor', 'item', 'gl_account', 'employee', 'location', 'warehouse'];
  const sourceTypes = ['real_business', 'imported_legacy', 'demo', 'ai_estimate'];

  useEffect(() => {
    if (tenant) {
      fetchMasterData();
    }
  }, [tenant, entityType]);

  const fetchMasterData = async () => {
    if (!tenant) return;

    setLoading(true);
    try {
      const { data, error } = await supabase
        .from('governance.master_data_entities')
        .select('*')
        .eq('tenant_id', tenant.id)
        .eq('entity_type', entityType)
        .eq('is_latest', true)
        .order('created_at', { ascending: false });

      if (error) throw error;
      setEntities(data || []);
    } catch (error) {
      console.error('Error fetching master data:', error);
    } finally {
      setLoading(false);
    }
  };

  const fetchHistory = async (entityId: string) => {
    if (!tenant) return;

    try {
      const { data, error } = await supabase.rpc(
        'governance.get_master_data_history',
        { p_entity_id: entityId }
      );

      if (error) throw error;
      setHistory(data || []);
      setShowHistory(true);
    } catch (error) {
      console.error('Error fetching history:', error);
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

  const filteredEntities = entities.filter(e =>
    !searchCode || e.code.toLowerCase().includes(searchCode.toLowerCase())
  );

  return (
    <div className="p-6">
      <div className="mb-8">
        <h1 className="text-3xl font-bold mb-2">Master Data Management</h1>
        <p className="text-gray-600">Unified view of customers, vendors, items, and accounts</p>
      </div>

      {/* Filter Section */}
      <Card className="p-6 mb-6">
        <div className="grid grid-cols-1 md:grid-cols-3 gap-4">
          <div>
            <label className="block text-sm font-medium mb-2">Entity Type</label>
            <Select
              value={entityType}
              onChange={(e) => setEntityType(e.target.value)}
            >
              {entityTypes.map(type => (
                <option key={type} value={type}>
                  {type.replace(/_/g, ' ').toUpperCase()}
                </option>
              ))}
            </Select>
          </div>

          <div>
            <label className="block text-sm font-medium mb-2">Search by Code</label>
            <Input
              value={searchCode}
              onChange={(e) => setSearchCode(e.target.value)}
              placeholder="Enter entity code..."
            />
          </div>

          <div className="flex items-end">
            <Button onClick={fetchMasterData} disabled={loading} className="w-full">
              Refresh
            </Button>
          </div>
        </div>
      </Card>

      {/* Master Data Table */}
      <Card className="p-6">
        <h2 className="text-lg font-semibold mb-4">{entityType.toUpperCase()} Records</h2>

        {filteredEntities.length === 0 ? (
          <p className="text-gray-600 text-center py-8">No records found</p>
        ) : (
          <div className="overflow-x-auto">
            <table className="w-full text-sm">
              <thead className="bg-gray-50">
                <tr>
                  <th className="px-4 py-2 text-left font-semibold">Code</th>
                  <th className="px-4 py-2 text-left font-semibold">Name</th>
                  <th className="px-4 py-2 text-center font-semibold">Source</th>
                  <th className="px-4 py-2 text-center font-semibold">Quality</th>
                  <th className="px-4 py-2 text-center font-semibold">Version</th>
                  <th className="px-4 py-2 text-center font-semibold">Updated</th>
                  <th className="px-4 py-2 text-center font-semibold">Actions</th>
                </tr>
              </thead>
              <tbody>
                {filteredEntities.map((entity) => (
                  <tr key={entity.id} className="border-t hover:bg-gray-50">
                    <td className="px-4 py-3 font-mono">{entity.code}</td>
                    <td className="px-4 py-3">{entity.name}</td>
                    <td className="px-4 py-3 text-center">
                      <Badge className={getSourceBadgeColor(entity.originalSource)}>
                        {entity.originalSource.replace(/_/g, ' ')}
                      </Badge>
                    </td>
                    <td className="px-4 py-3 text-center font-semibold">
                      {entity.qualityScore ? `${entity.qualityScore.toFixed(1)}%` : 'N/A'}
                    </td>
                    <td className="px-4 py-3 text-center">{entity.versionNumber}</td>
                    <td className="px-4 py-3 text-center text-xs text-gray-600">
                      {new Date(entity.updatedAt).toLocaleDateString()}
                    </td>
                    <td className="px-4 py-3 text-center">
                      <Button
                        variant="ghost"
                        size="sm"
                        onClick={() => {
                          setSelectedEntity(entity);
                          fetchHistory(entity.id);
                        }}
                      >
                        History
                      </Button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      {/* History Modal */}
      {showHistory && selectedEntity && (
        <Card className="p-6 mt-6">
          <div className="flex items-center justify-between mb-4">
            <h2 className="text-lg font-semibold">
              Version History: {selectedEntity.name}
            </h2>
            <Button
              variant="ghost"
              onClick={() => setShowHistory(false)}
            >
              Close
            </Button>
          </div>

          <div className="space-y-3 max-h-96 overflow-y-auto">
            {history.map((entry, idx) => (
              <div key={idx} className="border rounded p-3 bg-blue-50">
                <div className="flex items-center justify-between mb-2">
                  <span className="font-semibold">Version {entry.version}</span>
                  <span className="text-xs text-gray-600">
                    {new Date(entry.changed_at).toLocaleDateString()}
                  </span>
                </div>
                <div className="text-sm mb-2">
                  <p><strong>Code:</strong> {entry.code}</p>
                  <p><strong>Name:</strong> {entry.name}</p>
                </div>
                {entry.change_reason && (
                  <p className="text-sm text-gray-700">
                    <strong>Reason:</strong> {entry.change_reason}
                  </p>
                )}
              </div>
            ))}
          </div>
        </Card>
      )}
    </div>
  );
}
