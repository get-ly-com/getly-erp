/**
 * Governance OS Dashboard - Main Page
 * Phase 1-4 Governance Hub
 */

import React, { useState } from "react";
import { useRouter } from "next/router";

export default function GovernanceDashboard() {
  const router = useRouter();

  const phases = [
    {
      id: "phase1",
      title: "Predictive Violations & Self-Enforcing Rules",
      icon: "🔮",
      href: "/dashboard/governance/phase1",
    },
    { id: "phase2", title: "Ecosystem Governance", icon: "🌐", href: "/dashboard/governance/phase2" },
    { id: "phase3", title: "AI Co-Pilots & Regulatory Intelligence", icon: "🤖", href: "/dashboard/governance/phase3" },
    { id: "phase4", title: "Insurance & Outcome-Based Pricing", icon: "💰", href: "/dashboard/governance/phase4" },
  ];

  return (
    <div className="min-h-screen bg-gray-50 p-8">
      <h1 className="text-4xl font-bold mb-8">🏛️ Governance OS</h1>
      <div className="grid grid-cols-1 md:grid-cols-2 gap-6">
        {phases.map((phase) => (
          <div key={phase.id} className="bg-white p-6 rounded-lg shadow-md border border-gray-200">
            <div className="text-4xl mb-3">{phase.icon}</div>
            <h3 className="text-lg font-bold mb-4">{phase.title}</h3>
            <button onClick={() => router.push(phase.href)} className="bg-blue-600 text-white px-4 py-2 rounded-md hover:bg-blue-700">
              Open
            </button>
          </div>
        ))}
      </div>
    </div>
  );
}
