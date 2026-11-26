import React, { useState } from 'react';

interface CreateModelModalProps {
  onClose: () => void;
  onCreate: (modelData: any) => void;
}

export default function CreateModelModal({ onClose, onCreate }: CreateModelModalProps) {
  const [formData, setFormData] = useState({
    name: '',
    document_type: 'invoice',
    confidence_threshold: 0.85,
    extraction_fields: JSON.stringify([
      { field_name: 'vendor_name', field_type: 'text', required: true },
      { field_name: 'invoice_number', field_type: 'text', required: true },
      { field_name: 'invoice_date', field_type: 'date', required: true },
      { field_name: 'due_date', field_type: 'date', required: true },
      { field_name: 'total_amount', field_type: 'numeric', required: true },
      { field_name: 'currency', field_type: 'text', required: true },
    ], null, 2),
  });
  const [isSubmitting, setIsSubmitting] = useState(false);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setIsSubmitting(true);

    try {
      const fieldsArray = JSON.parse(formData.extraction_fields);
      await onCreate({
        name: formData.name,
        document_type: formData.document_type,
        confidence_threshold: parseFloat(formData.confidence_threshold.toString()),
        extraction_fields: fieldsArray,
        is_active: true,
        status: 'draft',
      });
    } catch (error) {
      console.error('Invalid JSON in extraction fields:', error);
      alert('Invalid JSON in extraction fields');
    } finally {
      setIsSubmitting(false);
    }
  };

  return (
    <div className="fixed inset-0 bg-black bg-opacity-50 flex items-center justify-center p-4 z-50">
      <div className="bg-white rounded-lg max-w-2xl w-full max-h-96 overflow-y-auto">
        <div className="sticky top-0 bg-white border-b p-6 flex justify-between items-center">
          <h2 className="text-2xl font-bold text-gray-900">Create Extraction Model</h2>
          <button
            onClick={onClose}
            className="text-gray-500 hover:text-gray-700 text-2xl"
          >
            ×
          </button>
        </div>

        <form onSubmit={handleSubmit} className="p-6 space-y-4">
          <div>
            <label className="block text-sm font-medium text-gray-700 mb-1">
              Model Name
            </label>
            <input
              type="text"
              required
              value={formData.name}
              onChange={e => setFormData({ ...formData, name: e.target.value })}
              placeholder="e.g., Invoice Extraction Model"
              className="w-full px-3 py-2 border border-gray-300 rounded-lg focus:outline-none focus:ring-2 focus:ring-blue-500"
            />
          </div>

          <div>
            <label className="block text-sm font-medium text-gray-700 mb-1">
              Document Type
            </label>
            <select
              value={formData.document_type}
              onChange={e => setFormData({ ...formData, document_type: e.target.value })}
              className="w-full px-3 py-2 border border-gray-300 rounded-lg focus:outline-none focus:ring-2 focus:ring-blue-500"
            >
              <option value="invoice">Invoice</option>
              <option value="contract">Contract</option>
              <option value="po">Purchase Order</option>
              <option value="receipt">Receipt</option>
              <option value="form">Form</option>
            </select>
          </div>

          <div>
            <label className="block text-sm font-medium text-gray-700 mb-1">
              Confidence Threshold (0-1)
            </label>
            <input
              type="number"
              min="0"
              max="1"
              step="0.01"
              value={formData.confidence_threshold}
              onChange={e => setFormData({ ...formData, confidence_threshold: parseFloat(e.target.value) })}
              className="w-full px-3 py-2 border border-gray-300 rounded-lg focus:outline-none focus:ring-2 focus:ring-blue-500"
            />
          </div>

          <div>
            <label className="block text-sm font-medium text-gray-700 mb-1">
              Extraction Fields (JSON)
            </label>
            <textarea
              value={formData.extraction_fields}
              onChange={e => setFormData({ ...formData, extraction_fields: e.target.value })}
              className="w-full px-3 py-2 border border-gray-300 rounded-lg font-mono text-sm focus:outline-none focus:ring-2 focus:ring-blue-500"
              rows={6}
            />
            <p className="text-xs text-gray-600 mt-1">
              Define the fields to extract from documents
            </p>
          </div>

          <div className="flex gap-3 pt-4">
            <button
              type="submit"
              disabled={isSubmitting}
              className="flex-1 bg-blue-600 hover:bg-blue-700 disabled:bg-gray-400 text-white px-4 py-2 rounded-lg font-medium"
            >
              {isSubmitting ? 'Creating...' : 'Create Model'}
            </button>
            <button
              type="button"
              onClick={onClose}
              className="flex-1 bg-gray-300 hover:bg-gray-400 text-gray-900 px-4 py-2 rounded-lg font-medium"
            >
              Cancel
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}
