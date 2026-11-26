import React, { useState, useEffect, useCallback } from 'react';
import { useTenant } from '@/lib/hooks/useTenant';
import { supabase } from '@/lib/supabase';
import ModelCard from '@/components/documents/ModelCard';
import CreateModelModal from '@/components/documents/CreateModelModal';

export default function ExtractionModels() {
  const { tenant } = useTenant();
  const [models, setModels] = useState([]);
  const [isLoading, setIsLoading] = useState(false);
  const [showCreateModal, setShowCreateModal] = useState(false);

  // Fetch models
  const fetchModels = useCallback(async () => {
    if (!tenant) return;
    setIsLoading(true);
    try {
      const { data, error } = await supabase
        .from('documents.extraction_models')
        .select('*')
        .eq('tenant_id', tenant.id)
        .order('created_at', { ascending: false });

      if (error) throw error;
      setModels(data || []);
    } catch (error) {
      console.error('Failed to fetch models:', error);
    } finally {
      setIsLoading(false);
    }
  }, [tenant]);

  // Create new model
  const handleCreateModel = async (modelData: any) => {
    if (!tenant) return;

    try {
      const { error } = await supabase
        .from('documents.extraction_models')
        .insert({
          tenant_id: tenant.id,
          created_by: (await supabase.auth.getUser()).data.user?.id,
          ...modelData,
        });

      if (error) throw error;
      setShowCreateModal(false);
      await fetchModels();
    } catch (error) {
      console.error('Failed to create model:', error);
    }
  };

  // Update model
  const handleUpdateModel = async (modelId: string, updates: any) => {
    try {
      const { error } = await supabase
        .from('documents.extraction_models')
        .update(updates)
        .eq('id', modelId);

      if (error) throw error;
      await fetchModels();
    } catch (error) {
      console.error('Failed to update model:', error);
    }
  };

  // Delete model
  const handleDeleteModel = async (modelId: string) => {
    if (!confirm('Are you sure you want to delete this model?')) return;

    try {
      const { error } = await supabase
        .from('documents.extraction_models')
        .delete()
        .eq('id', modelId);

      if (error) throw error;
      await fetchModels();
    } catch (error) {
      console.error('Failed to delete model:', error);
    }
  };

  useEffect(() => {
    fetchModels();
  }, [fetchModels]);

  return (
    <div className="min-h-screen bg-gray-50 p-6">
      <div className="max-w-7xl mx-auto">
        {/* Header */}
        <div className="flex justify-between items-start mb-8">
          <div>
            <h1 className="text-3xl font-bold text-gray-900">Extraction Models</h1>
            <p className="text-gray-600 mt-2">Manage AI models for different document types</p>
          </div>
          <button
            onClick={() => setShowCreateModal(true)}
            className="bg-blue-600 hover:bg-blue-700 text-white px-4 py-2 rounded-lg font-medium"
          >
            + New Model
          </button>
        </div>

        {/* Models Grid */}
        <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-6">
          {isLoading ? (
            <div className="col-span-full text-center py-12">
              <div className="animate-spin rounded-full h-12 w-12 border-b-2 border-blue-500 mx-auto"></div>
            </div>
          ) : models.length === 0 ? (
            <div className="col-span-full text-center py-12 bg-white rounded-lg">
              <p className="text-gray-600">No extraction models yet. Create one to get started.</p>
            </div>
          ) : (
            models.map(model => (
              <ModelCard
                key={model.id}
                model={model}
                onUpdate={handleUpdateModel}
                onDelete={handleDeleteModel}
              />
            ))
          )}
        </div>

        {/* Create Modal */}
        {showCreateModal && (
          <CreateModelModal
            onClose={() => setShowCreateModal(false)}
            onCreate={handleCreateModel}
          />
        )}
      </div>
    </div>
  );
}
