import React, { useState, useEffect } from 'react';
import { supabase } from '@/lib/supabase';

interface ProcessingQueueStatusProps {
  tenantId?: string;
}

export default function ProcessingQueueStatus({ tenantId }: ProcessingQueueStatusProps) {
  const [queue, setQueue] = useState([]);
  const [isLoading, setIsLoading] = useState(true);

  useEffect(() => {
    if (!tenantId) return;

    async function fetchQueue() {
      try {
        const { data, error } = await supabase
          .from('documents.processing_queue')
          .select('*, uploads:upload_id(file_name, document_type)')
          .eq('tenant_id', tenantId)
          .order('created_at', { ascending: false });

        if (error) throw error;
        setQueue(data || []);
      } catch (error) {
        console.error('Failed to fetch queue:', error);
      } finally {
        setIsLoading(false);
      }
    }

    fetchQueue();
    const interval = setInterval(fetchQueue, 3000);
    return () => clearInterval(interval);
  }, [tenantId]);

  const getStageIcon = (stage: string) => {
    const icons: Record<string, string> = {
      ocr: '🔍',
      classification: '📂',
      extraction: '📊',
      validation: '✓',
      routing: '🚀',
      complete: '✅',
    };
    return icons[stage] || '⏳';
  };

  const getStatusColor = (status: string) => {
    const colors: Record<string, string> = {
      pending: 'bg-gray-100 text-gray-800',
      in_progress: 'bg-blue-100 text-blue-800',
      completed: 'bg-green-100 text-green-800',
      failed: 'bg-red-100 text-red-800',
      retry: 'bg-yellow-100 text-yellow-800',
    };
    return colors[status] || 'bg-gray-100 text-gray-800';
  };

  if (isLoading) {
    return (
      <div className="p-6 text-center">
        <div className="animate-spin rounded-full h-12 w-12 border-b-2 border-blue-500 mx-auto"></div>
      </div>
    );
  }

  if (queue.length === 0) {
    return (
      <div className="p-6 text-center text-gray-600">
        <p>Processing queue is empty</p>
      </div>
    );
  }

  return (
    <div className="space-y-4">
      {queue.map(item => (
        <div key={item.id} className="border border-gray-200 rounded-lg p-4">
          <div className="flex justify-between items-start mb-3">
            <div>
              <p className="font-semibold text-gray-900 flex items-center gap-2">
                <span>{getStageIcon(item.processing_stage)}</span>
                {item.uploads?.file_name || 'Document'}
              </p>
              <p className="text-sm text-gray-600 mt-1">
                Stage: <span className="font-medium uppercase">{item.processing_stage}</span>
              </p>
            </div>
            <span className={`inline-block px-3 py-1 rounded-full text-sm font-medium ${getStatusColor(item.status)}`}>
              {item.status}
            </span>
          </div>

          {/* Progress bar */}
          <div className="mb-3">
            <div className="flex items-center gap-2 mb-2">
              <div className="flex-1 bg-gray-200 rounded-full h-2 overflow-hidden">
                <div
                  className={`h-2 transition-all ${
                    item.status === 'completed'
                      ? 'bg-green-500'
                      : item.status === 'failed'
                      ? 'bg-red-500'
                      : 'bg-blue-500'
                  }`}
                  style={{
                    width: item.status === 'completed' ? '100%' : item.status === 'failed' ? '0%' : '50%',
                  }}
                />
              </div>
            </div>
          </div>

          {/* Error message */}
          {item.error_message && (
            <div className="bg-red-50 border border-red-200 rounded p-2 text-sm text-red-800 mb-3">
              <strong>Error:</strong> {item.error_message}
            </div>
          )}

          {/* Retry info */}
          {item.retry_count > 0 && (
            <p className="text-xs text-gray-600">
              Retry attempt: {item.retry_count} / {item.max_retries}
            </p>
          )}

          {/* Timing */}
          <p className="text-xs text-gray-600 mt-2">
            Created: {new Date(item.created_at).toLocaleTimeString()}
          </p>
        </div>
      ))}

      {/* Summary */}
      <div className="bg-blue-50 border border-blue-200 rounded-lg p-4">
        <div className="grid grid-cols-4 gap-4 text-center">
          <div>
            <p className="text-xs text-blue-600">Pending</p>
            <p className="text-lg font-semibold text-blue-900">
              {queue.filter(q => q.status === 'pending').length}
            </p>
          </div>
          <div>
            <p className="text-xs text-blue-600">Processing</p>
            <p className="text-lg font-semibold text-blue-900">
              {queue.filter(q => q.status === 'in_progress').length}
            </p>
          </div>
          <div>
            <p className="text-xs text-blue-600">Completed</p>
            <p className="text-lg font-semibold text-blue-900">
              {queue.filter(q => q.status === 'completed').length}
            </p>
          </div>
          <div>
            <p className="text-xs text-blue-600">Failed</p>
            <p className="text-lg font-semibold text-blue-900">
              {queue.filter(q => q.status === 'failed').length}
            </p>
          </div>
        </div>
      </div>
    </div>
  );
}
