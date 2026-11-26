import React, { useState } from 'react';

interface ModelCardProps {
  model: any;
  onUpdate: (modelId: string, updates: any) => void;
  onDelete: (modelId: string) => void;
}

export default function ModelCard({ model, onUpdate, onDelete }: ModelCardProps) {
  const [isUpdating, setIsUpdating] = useState(false);

  const toggleActive = async () => {
    setIsUpdating(true);
    await onUpdate(model.id, { is_active: !model.is_active });
    setIsUpdating(false);
  };

  return (
    <div className="bg-white border border-gray-200 rounded-lg p-6 hover:shadow-lg transition">
      <div className="flex justify-between items-start mb-4">
        <div>
          <h3 className="text-lg font-semibold text-gray-900">{model.name}</h3>
          <p className="text-sm text-gray-600 mt-1">
            Document Type: <span className="font-medium uppercase">{model.document_type}</span>
          </p>
        </div>
        <span
          className={`inline-block px-3 py-1 rounded-full text-xs font-medium ${
            model.is_active
              ? 'bg-green-100 text-green-800'
              : 'bg-gray-100 text-gray-800'
          }`}
        >
          {model.is_active ? 'Active' : 'Inactive'}
        </span>
      </div>

      {/* Stats */}
      <div className="grid grid-cols-2 gap-3 mb-4 p-3 bg-gray-50 rounded">
        <div>
          <p className="text-xs text-gray-600">Accuracy</p>
          <p className="text-sm font-semibold text-gray-900">
            {model.accuracy_rate ? `${(model.accuracy_rate * 100).toFixed(1)}%` : 'N/A'}
          </p>
        </div>
        <div>
          <p className="text-xs text-gray-600">Training Samples</p>
          <p className="text-sm font-semibold text-gray-900">{model.training_samples || 0}</p>
        </div>
        <div>
          <p className="text-xs text-gray-600">Confidence Threshold</p>
          <p className="text-sm font-semibold text-gray-900">
            {(model.confidence_threshold * 100).toFixed(0)}%
          </p>
        </div>
        <div>
          <p className="text-xs text-gray-600">Status</p>
          <p className="text-sm font-semibold text-gray-900 capitalize">{model.status}</p>
        </div>
      </div>

      {/* Fields count */}
      <div className="mb-4 p-3 bg-blue-50 rounded text-sm">
        <p className="text-blue-800">
          {Array.isArray(model.extraction_fields)
            ? `${model.extraction_fields.length} fields configured`
            : 'Fields configured'}
        </p>
      </div>

      {/* Actions */}
      <div className="flex gap-2">
        <button
          onClick={toggleActive}
          disabled={isUpdating}
          className={`flex-1 px-3 py-2 rounded font-medium text-sm transition ${
            model.is_active
              ? 'bg-gray-100 hover:bg-gray-200 text-gray-900'
              : 'bg-green-100 hover:bg-green-200 text-green-900'
          }`}
        >
          {model.is_active ? 'Deactivate' : 'Activate'}
        </button>
        <button
          onClick={() => onDelete(model.id)}
          className="flex-1 px-3 py-2 rounded font-medium text-sm bg-red-100 hover:bg-red-200 text-red-900 transition"
        >
          Delete
        </button>
      </div>
    </div>
  );
}
