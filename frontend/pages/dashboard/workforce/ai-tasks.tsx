import React from 'react';

export default function AITasksPage() {
  return (
    <div className="min-h-screen bg-gray-50">
      <div className="max-w-7xl mx-auto py-8 px-4">
        <h1 className="text-3xl font-bold mb-6">AI Task Delegation</h1>
        <div className="bg-white rounded-lg shadow-md p-6">
          <p className="text-gray-600 mb-4">Structured task delegation system with:</p>
          <ul className="space-y-2 text-sm text-gray-700">
            <li>✓ Objective, inputs, outputs, deadline, dependencies</li>
            <li>✓ Acceptance criteria and evidence tracking</li>
            <li>✓ Handoffs from CEO → COO → Department Managers → Specialists</li>
            <li>✓ Deliverables verification (not just progress reports)</li>
            <li>✓ Rule: No AI role can approve its own work</li>
            <li>✓ All decisions logged with reasoning</li>
          </ul>
          <div className="mt-6 p-4 bg-blue-50 rounded border border-blue-200">
            <h3 className="font-semibold text-sm mb-2">Example Task Flow:</h3>
            <p className="text-xs text-gray-600">
              CEO delegates to CFO: "Analyze Q4 expenses" → CFO prepares & submits → Human reviews & approves → CFO delegates to Procurement: "Source cheaper suppliers" → Procurement executes & reports results
            </p>
          </div>
        </div>
      </div>
    </div>
  );
}
