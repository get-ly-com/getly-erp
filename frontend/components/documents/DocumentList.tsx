import React from 'react';

interface DocumentListProps {
  documents: any[];
  isLoading: boolean;
  onOpenDocument: (docId: string) => void;
  onRefresh: () => void;
}

export default function DocumentList({
  documents,
  isLoading,
  onOpenDocument,
  onRefresh,
}: DocumentListProps) {
  const getStatusBadge = (status: string) => {
    const styles: Record<string, string> = {
      processing: 'bg-blue-100 text-blue-800',
      classified: 'bg-blue-100 text-blue-800',
      extracted: 'bg-yellow-100 text-yellow-800',
      validated: 'bg-green-100 text-green-800',
      routed: 'bg-green-100 text-green-800',
      failed: 'bg-red-100 text-red-800',
    };
    return styles[status] || 'bg-gray-100 text-gray-800';
  };

  const getTypeIcon = (type: string) => {
    const icons: Record<string, string> = {
      invoice: '📄',
      contract: '📋',
      po: '📦',
      receipt: '🧾',
      form: '📝',
      unknown: '❓',
    };
    return icons[type] || '📄';
  };

  if (isLoading) {
    return (
      <div className="p-6 text-center">
        <div className="animate-spin rounded-full h-12 w-12 border-b-2 border-blue-500 mx-auto"></div>
      </div>
    );
  }

  if (documents.length === 0) {
    return (
      <div className="p-6 text-center text-gray-600">
        <p>No documents uploaded yet</p>
      </div>
    );
  }

  return (
    <div className="overflow-x-auto">
      <table className="w-full">
        <thead className="bg-gray-50 border-b">
          <tr>
            <th className="px-6 py-3 text-left text-sm font-semibold text-gray-900">File Name</th>
            <th className="px-6 py-3 text-left text-sm font-semibold text-gray-900">Type</th>
            <th className="px-6 py-3 text-left text-sm font-semibold text-gray-900">Status</th>
            <th className="px-6 py-3 text-left text-sm font-semibold text-gray-900">Size</th>
            <th className="px-6 py-3 text-left text-sm font-semibold text-gray-900">Uploaded</th>
            <th className="px-6 py-3 text-right text-sm font-semibold text-gray-900">Actions</th>
          </tr>
        </thead>
        <tbody>
          {documents.map(doc => (
            <tr key={doc.id} className="border-b hover:bg-gray-50">
              <td className="px-6 py-4 text-sm text-gray-900">{doc.file_name}</td>
              <td className="px-6 py-4 text-sm">
                <span className="text-lg">{getTypeIcon(doc.document_type)}</span>
                <span className="text-gray-600 ml-2 text-xs uppercase">
                  {doc.document_type}
                </span>
              </td>
              <td className="px-6 py-4">
                <span
                  className={`inline-block px-3 py-1 rounded-full text-sm font-medium ${getStatusBadge(
                    doc.status
                  )}`}
                >
                  {doc.status}
                </span>
              </td>
              <td className="px-6 py-4 text-sm text-gray-600">
                {doc.file_size_kb ? `${(doc.file_size_kb / 1024).toFixed(2)} MB` : 'N/A'}
              </td>
              <td className="px-6 py-4 text-sm text-gray-600">
                {new Date(doc.created_at).toLocaleDateString()}
              </td>
              <td className="px-6 py-4 text-right">
                <button
                  onClick={() => onOpenDocument(doc.id)}
                  disabled={doc.status !== 'extracted' && doc.status !== 'validated'}
                  className="text-blue-600 hover:text-blue-700 disabled:text-gray-400 disabled:cursor-not-allowed text-sm font-medium"
                >
                  Review
                </button>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
