import React from 'react';

interface ExtractionViewerProps {
  upload: any;
  extraction: any;
}

export default function ExtractionViewer({ upload, extraction }: ExtractionViewerProps) {
  return (
    <div className="space-y-4">
      {/* Document info */}
      <div className="bg-gray-50 rounded-lg p-4">
        <div className="grid grid-cols-2 gap-4 text-sm">
          <div>
            <p className="text-gray-600 font-medium">File Name</p>
            <p className="text-gray-900">{upload.file_name}</p>
          </div>
          <div>
            <p className="text-gray-600 font-medium">Type</p>
            <p className="text-gray-900 uppercase">{upload.document_type}</p>
          </div>
          <div>
            <p className="text-gray-600 font-medium">Size</p>
            <p className="text-gray-900">
              {upload.file_size_kb ? `${(upload.file_size_kb / 1024).toFixed(2)} MB` : 'N/A'}
            </p>
          </div>
          <div>
            <p className="text-gray-600 font-medium">Uploaded</p>
            <p className="text-gray-900">
              {new Date(upload.created_at).toLocaleString()}
            </p>
          </div>
        </div>
      </div>

      {/* Extracted data preview */}
      <div>
        <h3 className="font-semibold text-gray-900 mb-2">Extracted Data</h3>
        <div className="bg-white border border-gray-200 rounded-lg p-4 max-h-96 overflow-y-auto">
          {extraction?.raw_data ? (
            <dl className="space-y-2">
              {Object.entries(extraction.raw_data).map(([key, value]) => (
                <div key={key} className="border-b pb-2 last:border-b-0">
                  <dt className="text-sm font-medium text-gray-600">
                    {key.replace(/_/g, ' ')}
                  </dt>
                  <dd className="text-sm text-gray-900 mt-1">
                    {typeof value === 'string'
                      ? value
                      : JSON.stringify(value, null, 2)}
                  </dd>
                </div>
              ))}
            </dl>
          ) : (
            <p className="text-gray-600">No data extracted</p>
          )}
        </div>
      </div>

      {/* Confidence scores by field */}
      <div>
        <h3 className="font-semibold text-gray-900 mb-2">Field Confidence</h3>
        <div className="space-y-2">
          {extraction?.field_scores && Object.entries(extraction.field_scores).map(([field, score]: [string, any]) => (
            <div key={field} className="flex items-center gap-3">
              <span className="text-sm text-gray-600 w-32 truncate">{field}</span>
              <div className="flex-1 bg-gray-200 rounded-full h-2">
                <div
                  className={`h-2 rounded-full transition-all ${
                    score > 0.9
                      ? 'bg-green-500'
                      : score > 0.8
                      ? 'bg-blue-500'
                      : score > 0.7
                      ? 'bg-yellow-500'
                      : 'bg-red-500'
                  }`}
                  style={{ width: `${score * 100}%` }}
                />
              </div>
              <span className="text-sm font-medium text-gray-900 w-12 text-right">
                {(score * 100).toFixed(0)}%
              </span>
            </div>
          ))}
        </div>
      </div>

      {/* Model info */}
      <div className="bg-blue-50 border border-blue-200 rounded-lg p-4 text-sm">
        <p>
          <strong>Model:</strong> Default {upload.document_type || 'Document'} Model
        </p>
        <p className="text-xs text-blue-700 mt-1">
          Processed using hybrid OCR + ML methods
        </p>
      </div>
    </div>
  );
}
