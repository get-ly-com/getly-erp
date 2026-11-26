import React, { useState, useCallback } from 'react';
import { useRouter } from 'next/router';
import { useTenant } from '@/lib/hooks/useTenant';
import { supabase } from '@/lib/supabase';
import UploadZone from '@/components/documents/UploadZone';
import DocumentList from '@/components/documents/DocumentList';
import ProcessingQueueStatus from '@/components/documents/ProcessingQueueStatus';

export default function DocumentsModule() {
  const router = useRouter();
  const { tenant } = useTenant();
  const [documents, setDocuments] = useState([]);
  const [isLoading, setIsLoading] = useState(false);
  const [uploadProgress, setUploadProgress] = useState(0);
  const [activeTab, setActiveTab] = useState<'uploads' | 'validations' | 'queue'>('uploads');

  // Fetch documents
  const fetchDocuments = useCallback(async () => {
    if (!tenant) return;
    setIsLoading(true);
    try {
      const { data, error } = await supabase
        .from('documents.uploads')
        .select('*')
        .eq('tenant_id', tenant.id)
        .order('created_at', { ascending: false });

      if (error) throw error;
      setDocuments(data || []);
    } catch (error) {
      console.error('Failed to fetch documents:', error);
    } finally {
      setIsLoading(false);
    }
  }, [tenant]);

  // Handle document upload
  const handleUpload = async (files: File[]) => {
    if (!tenant) return;

    for (const file of files) {
      try {
        setUploadProgress(0);

        // Upload to Supabase Storage
        const fileHash = await generateFileHash(file);
        const { data: uploadData, error: uploadError } = await supabase.storage
          .from('documents')
          .upload(`${tenant.id}/${Date.now()}_${file.name}`, file);

        if (uploadError) throw uploadError;

        // Create upload record
        const { data: uploadRecord, error: recordError } = await supabase
          .from('documents.uploads')
          .insert({
            tenant_id: tenant.id,
            uploaded_by: (await supabase.auth.getUser()).data.user?.id,
            file_name: file.name,
            file_size_kb: Math.ceil(file.size / 1024),
            file_hash: fileHash,
            storage_path: uploadData?.path,
            mime_type: file.type,
            source_channel: 'upload',
            status: 'processing',
          })
          .select()
          .single();

        if (recordError) throw recordError;

        // Trigger processing pipeline
        if (uploadRecord) {
          const { error: processError } = await supabase.rpc('documents.process_document', {
            p_tenant: tenant.id,
            p_upload_id: uploadRecord.id,
          });

          if (processError) {
            console.error('Processing error:', processError);
          }
        }

        setUploadProgress(100);
        await fetchDocuments();
      } catch (error) {
        console.error('Upload failed:', error);
      }
    }
  };

  // Open document for validation
  const handleOpenDocument = (documentId: string) => {
    router.push(`/dashboard/documents/validate/${documentId}`);
  };

  React.useEffect(() => {
    fetchDocuments();
    const interval = setInterval(fetchDocuments, 5000); // Refresh every 5s
    return () => clearInterval(interval);
  }, [fetchDocuments]);

  return (
    <div className="min-h-screen bg-gray-50 p-6">
      <div className="max-w-7xl mx-auto">
        {/* Header */}
        <div className="mb-8">
          <h1 className="text-3xl font-bold text-gray-900">Document AI Processing</h1>
          <p className="text-gray-600 mt-2">
            Upload invoices, contracts, and business documents for intelligent processing
          </p>
        </div>

        {/* Upload Section */}
        <div className="mb-8">
          <UploadZone onUpload={handleUpload} progress={uploadProgress} />
        </div>

        {/* Tabs */}
        <div className="flex gap-4 mb-6 border-b">
          <button
            className={`px-4 py-2 font-medium ${
              activeTab === 'uploads'
                ? 'border-b-2 border-blue-500 text-blue-600'
                : 'text-gray-600'
            }`}
            onClick={() => setActiveTab('uploads')}
          >
            Recent Documents ({documents.length})
          </button>
          <button
            className={`px-4 py-2 font-medium ${
              activeTab === 'validations'
                ? 'border-b-2 border-blue-500 text-blue-600'
                : 'text-gray-600'
            }`}
            onClick={() => setActiveTab('validations')}
          >
            Pending Validations
          </button>
          <button
            className={`px-4 py-2 font-medium ${
              activeTab === 'queue'
                ? 'border-b-2 border-blue-500 text-blue-600'
                : 'text-gray-600'
            }`}
            onClick={() => setActiveTab('queue')}
          >
            Processing Queue
          </button>
        </div>

        {/* Content */}
        <div className="bg-white rounded-lg shadow">
          {activeTab === 'uploads' && (
            <DocumentList
              documents={documents}
              isLoading={isLoading}
              onOpenDocument={handleOpenDocument}
              onRefresh={fetchDocuments}
            />
          )}
          {activeTab === 'validations' && (
            <div className="p-6">
              <p className="text-gray-600">Extracting validations in progress...</p>
            </div>
          )}
          {activeTab === 'queue' && (
            <ProcessingQueueStatus tenantId={tenant?.id} />
          )}
        </div>
      </div>
    </div>
  );
}

// Helper to generate file hash
async function generateFileHash(file: File): Promise<string> {
  const buffer = await file.arrayBuffer();
  const hashBuffer = await crypto.subtle.digest('SHA-256', buffer);
  const hashArray = Array.from(new Uint8Array(hashBuffer));
  return hashArray.map(b => b.toString(16).padStart(2, '0')).join('');
}
