import React from 'react';
import { AIOrganization } from '@/components/AIOrganization';

export default function AIOrganizationPage() {
  return (
    <div className="min-h-screen bg-gray-50">
      <div className="max-w-7xl mx-auto py-8 px-4">
        <div className="mb-6">
          <h1 className="text-3xl font-bold text-gray-900">AI Digital Workforce</h1>
          <p className="text-gray-600 mt-2">8 AI executive roles: CEO, COO, CFO, CMO, CTO, HR, Procurement, Operations managers</p>
        </div>
        <AIOrganization />
      </div>
    </div>
  );
}
