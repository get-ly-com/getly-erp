import React from 'react';

export default function AIPerformancePage() {
  return (
    <div className="min-h-screen bg-gray-50">
      <div className="max-w-7xl mx-auto py-8 px-4">
        <h1 className="text-3xl font-bold mb-6">AI Role Performance Metrics</h1>
        <div className="bg-white rounded-lg shadow-md p-6">
          <p className="text-gray-600 mb-4">Track 30-day and 90-day performance for each AI executive:</p>
          <div className="grid grid-cols-2 md:grid-cols-3 gap-4 mb-6">
            <div className="p-4 bg-blue-50 rounded border border-blue-200">
              <p className="text-xs text-gray-600">Proposals Made</p>
              <p className="text-2xl font-bold text-blue-600">—</p>
            </div>
            <div className="p-4 bg-green-50 rounded border border-green-200">
              <p className="text-xs text-gray-600">Approval Rate</p>
              <p className="text-2xl font-bold text-green-600">—%</p>
            </div>
            <div className="p-4 bg-orange-50 rounded border border-orange-200">
              <p className="text-xs text-gray-600">Edit Rate</p>
              <p className="text-2xl font-bold text-orange-600">—%</p>
            </div>
            <div className="p-4 bg-purple-50 rounded border border-purple-200">
              <p className="text-xs text-gray-600">Auto-Executed</p>
              <p className="text-2xl font-bold text-purple-600">—</p>
            </div>
            <div className="p-4 bg-indigo-50 rounded border border-indigo-200">
              <p className="text-xs text-gray-600">Success Rate</p>
              <p className="text-2xl font-bold text-indigo-600">—%</p>
            </div>
            <div className="p-4 bg-red-50 rounded border border-red-200">
              <p className="text-xs text-gray-600">Decisions Logged</p>
              <p className="text-2xl font-bold text-red-600">—</p>
            </div>
          </div>

          <h3 className="font-semibold mb-3">Metrics Captured:</h3>
          <ul className="space-y-2 text-sm text-gray-700">
            <li>✓ Proposals made, approved, edited, rejected, waiting</li>
            <li>✓ Approval rate = (approved) / (approved + rejected)</li>
            <li>✓ Edit rate = (approved with edits) / (approved)</li>
            <li>✓ Auto-executed count (proposals executed under auto limits)</li>
            <li>✓ Outcomes: successful, failed, no_result</li>
            <li>✓ Performance score: aggregate metric</li>
            <li>✓ Decision history with reasoning logged</li>
          </ul>
        </div>
      </div>
    </div>
  );
}
