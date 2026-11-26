import React, { useState, useEffect } from 'react';

interface ValidationFormProps {
  extraction: any;
  validation: any;
  onApprove: (correctedData: any) => void;
  onReject: (reason: string) => void;
  isSaving: boolean;
}

export default function ValidationForm({
  extraction,
  validation,
  onApprove,
  onReject,
  isSaving,
}: ValidationFormProps) {
  const [formData, setFormData] = useState(extraction?.raw_data || {});
  const [rejectReason, setRejectReason] = useState('');
  const [showRejectForm, setShowRejectForm] = useState(false);

  useEffect(() => {
    setFormData(extraction?.raw_data || {});
  }, [extraction]);

  const handleFieldChange = (field: string, value: any) => {
    setFormData(prev => ({
      ...prev,
      [field]: value,
    }));
  };

  const handleApproveClick = () => {
    onApprove(formData);
  };

  const handleRejectClick = () => {
    if (!rejectReason.trim()) {
      alert('Please provide a reason for rejection');
      return;
    }
    onReject(rejectReason);
  };

  const fields = extraction?.raw_data ? Object.entries(extraction.raw_data) : [];

  return (
    <div className="space-y-4">
      {/* Field corrections */}
      <div className="space-y-3">
        <h3 className="font-semibold text-gray-900">Extracted Fields</h3>
        {fields.map(([field, value]) => (
          <div key={field}>
            <label className="block text-sm font-medium text-gray-700 mb-1">
              {field.replace(/_/g, ' ').charAt(0).toUpperCase() + field.slice(1)}
            </label>
            {typeof value === 'string' && !value.includes('\n') ? (
              <input
                type="text"
                value={formData[field] || ''}
                onChange={e => handleFieldChange(field, e.target.value)}
                className="w-full px-3 py-2 border border-gray-300 rounded-lg focus:outline-none focus:ring-2 focus:ring-blue-500"
              />
            ) : (
              <textarea
                value={JSON.stringify(formData[field] || '', null, 2)}
                onChange={e => {
                  try {
                    handleFieldChange(field, JSON.parse(e.target.value));
                  } catch {
                    handleFieldChange(field, e.target.value);
                  }
                }}
                className="w-full px-3 py-2 border border-gray-300 rounded-lg font-mono text-sm focus:outline-none focus:ring-2 focus:ring-blue-500"
                rows={3}
              />
            )}
          </div>
        ))}
      </div>

      {/* Confidence score */}
      <div className="bg-blue-50 border border-blue-200 rounded-lg p-3">
        <p className="text-sm text-blue-800">
          <strong>Confidence Score:</strong> {(extraction?.confidence_score * 100).toFixed(0)}%
        </p>
      </div>

      {/* Action buttons */}
      <div className="flex gap-3 pt-4">
        <button
          onClick={handleApproveClick}
          disabled={isSaving}
          className="flex-1 bg-green-600 hover:bg-green-700 disabled:bg-gray-400 text-white px-4 py-2 rounded-lg font-medium"
        >
          {isSaving ? 'Processing...' : '✓ Approve & Route'}
        </button>
        <button
          onClick={() => setShowRejectForm(!showRejectForm)}
          disabled={isSaving}
          className="flex-1 bg-red-600 hover:bg-red-700 disabled:bg-gray-400 text-white px-4 py-2 rounded-lg font-medium"
        >
          ✗ Reject
        </button>
      </div>

      {/* Reject form */}
      {showRejectForm && (
        <div className="border border-red-300 rounded-lg p-4 bg-red-50">
          <label className="block text-sm font-medium text-gray-900 mb-2">
            Reason for rejection:
          </label>
          <textarea
            value={rejectReason}
            onChange={e => setRejectReason(e.target.value)}
            placeholder="Explain why this extraction should be rejected..."
            className="w-full px-3 py-2 border border-gray-300 rounded-lg focus:outline-none focus:ring-2 focus:ring-red-500"
            rows={3}
          />
          <div className="flex gap-2 mt-3">
            <button
              onClick={handleRejectClick}
              disabled={isSaving}
              className="flex-1 bg-red-600 hover:bg-red-700 disabled:bg-gray-400 text-white px-3 py-2 rounded-lg font-medium text-sm"
            >
              Confirm Rejection
            </button>
            <button
              onClick={() => setShowRejectForm(false)}
              className="flex-1 bg-gray-300 hover:bg-gray-400 text-gray-900 px-3 py-2 rounded-lg font-medium text-sm"
            >
              Cancel
            </button>
          </div>
        </div>
      )}

      {/* Routing info */}
      <div className="bg-gray-50 border border-gray-200 rounded-lg p-3 text-sm">
        <p className="text-gray-700">
          <strong>Next Step:</strong> This extraction will be routed to the Finance module to create an AP bill.
        </p>
      </div>
    </div>
  );
}
