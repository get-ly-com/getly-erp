import React, { useState, useEffect } from 'react';
import { useRouter } from 'next/router';
import { useTenant } from '@/lib/hooks/useTenant';
import { supabase } from '@/lib/supabase';
import ExtractionViewer from '@/components/documents/ExtractionViewer';
import ValidationForm from '@/components/documents/ValidationForm';

export default function ValidateDocument() {
  const router = useRouter();
  const { id } = router.query;
  const { tenant } = useTenant();
  const [upload, setUpload] = useState(null);
  const [extraction, setExtraction] = useState(null);
  const [validation, setValidation] = useState(null);
  const [isLoading, setIsLoading] = useState(true);
  const [isSaving, setIsSaving] = useState(false);

  // Fetch document, extraction, and validation data
  useEffect(() => {
    if (!tenant || !id) return;

    async function fetchData() {
      try {
        // Fetch upload
        const { data: uploadData, error: uploadError } = await supabase
          .from('documents.uploads')
          .select('*')
          .eq('id', id)
          .eq('tenant_id', tenant.id)
          .single();

        if (uploadError) throw uploadError;
        setUpload(uploadData);

        // Fetch extraction
        const { data: extractionData, error: extractionError } = await supabase
          .from('documents.extractions')
          .select('*')
          .eq('upload_id', id)
          .single();

        if (extractionError && extractionError.code !== 'PGRST116') throw extractionError;
        setExtraction(extractionData);

        // Fetch validation
        if (extractionData) {
          const { data: validationData, error: validationError } = await supabase
            .from('documents.extraction_validations')
            .select('*')
            .eq('extraction_id', extractionData.id)
            .single();

          if (validationError && validationError.code !== 'PGRST116') throw validationError;
          setValidation(validationData);
        }
      } catch (error) {
        console.error('Failed to fetch data:', error);
      } finally {
        setIsLoading(false);
      }
    }

    fetchData();
  }, [tenant, id]);

  // Handle approval
  const handleApprove = async (correctedData: any) => {
    if (!extraction || !tenant) return;

    setIsSaving(true);
    try {
      const { error } = await supabase.rpc('documents.approve_extraction', {
        p_extraction_id: extraction.id,
        p_tenant: tenant.id,
        p_validation_data: correctedData || null,
      });

      if (error) throw error;

      // Redirect back to documents list
      router.push('/dashboard/documents');
    } catch (error) {
      console.error('Failed to approve extraction:', error);
    } finally {
      setIsSaving(false);
    }
  };

  // Handle rejection
  const handleReject = async (reason: string) => {
    if (!extraction || !tenant) return;

    setIsSaving(true);
    try {
      const { error } = await supabase.rpc('documents.reject_extraction', {
        p_extraction_id: extraction.id,
        p_tenant: tenant.id,
        p_reason: reason,
      });

      if (error) throw error;
      router.push('/dashboard/documents');
    } catch (error) {
      console.error('Failed to reject extraction:', error);
    } finally {
      setIsSaving(false);
    }
  };

  if (isLoading) {
    return (
      <div className="min-h-screen bg-gray-50 flex items-center justify-center">
        <div className="text-center">
          <div className="animate-spin rounded-full h-12 w-12 border-b-2 border-blue-500 mx-auto"></div>
          <p className="mt-4 text-gray-600">Loading document...</p>
        </div>
      </div>
    );
  }

  if (!upload || !extraction) {
    return (
      <div className="min-h-screen bg-gray-50 flex items-center justify-center">
        <div className="text-center">
          <p className="text-gray-600">Document not found</p>
        </div>
      </div>
    );
  }

  return (
    <div className="min-h-screen bg-gray-50 p-6">
      <div className="max-w-7xl mx-auto">
        {/* Header */}
        <div className="mb-8">
          <button
            onClick={() => router.back()}
            className="text-blue-600 hover:text-blue-700 mb-4 flex items-center gap-1"
          >
            ← Back
          </button>
          <h1 className="text-3xl font-bold text-gray-900">{upload.file_name}</h1>
          <p className="text-gray-600 mt-2">
            Confidence: <span className="font-semibold text-green-600">{(extraction.confidence_score * 100).toFixed(0)}%</span>
          </p>
        </div>

        {/* Two-column layout */}
        <div className="grid grid-cols-2 gap-6">
          {/* Document Preview */}
          <div className="bg-white rounded-lg shadow p-6">
            <h2 className="text-lg font-semibold text-gray-900 mb-4">Document Preview</h2>
            <ExtractionViewer
              upload={upload}
              extraction={extraction}
            />
          </div>

          {/* Validation Form */}
          <div className="bg-white rounded-lg shadow p-6">
            <h2 className="text-lg font-semibold text-gray-900 mb-4">Review & Correct</h2>
            <ValidationForm
              extraction={extraction}
              validation={validation}
              onApprove={handleApprove}
              onReject={handleReject}
              isSaving={isSaving}
            />
          </div>
        </div>

        {/* Confidence Note */}
        {extraction.confidence_score < 0.85 && (
          <div className="mt-6 bg-yellow-50 border border-yellow-200 rounded-lg p-4">
            <p className="text-yellow-800">
              <strong>Low Confidence:</strong> This extraction has a confidence score below the threshold.
              Please review and correct any fields before approval.
            </p>
          </div>
        )}
      </div>
    </div>
  );
}
