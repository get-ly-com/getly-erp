'use client';

import React from 'react';

export function ComplianceScore() {
  return (
    <div className="space-y-6">
      <div className="bg-slate-700 rounded-lg p-6 border border-slate-600">
        <h3 className="text-lg font-bold text-white mb-4">Current Compliance Score</h3>
        <div className="flex items-center justify-between">
          <div>
            <p className="text-6xl font-bold text-green-400">82</p>
            <p className="text-slate-400 mt-2">Out of 100</p>
          </div>
          <div className="w-24 h-24 relative">
            <div className="absolute inset-0 bg-slate-600 rounded-full opacity-20"></div>
            <div className="absolute inset-2 bg-green-500/20 rounded-full" style={{ clipPath: 'polygon(0 0, 100% 0, 100% 82%, 0 82%)' }}></div>
            <div className="absolute inset-0 flex items-center justify-center">
              <span className="text-sm font-bold text-green-400">82%</span>
            </div>
          </div>
        </div>
      </div>

      <div className="grid grid-cols-1 md:grid-cols-5 gap-4">
        <div className="bg-slate-700 rounded-lg p-4 border border-slate-600">
          <p className="text-slate-400 text-xs font-medium">Regulatory Compliance</p>
          <p className="text-2xl font-bold text-blue-400 mt-2">25/25</p>
          <div className="w-full bg-slate-600 rounded h-1 mt-2">
            <div className="bg-blue-400 h-1 rounded" style={{ width: '100%' }}></div>
          </div>
        </div>

        <div className="bg-slate-700 rounded-lg p-4 border border-slate-600">
          <p className="text-slate-400 text-xs font-medium">Audit History</p>
          <p className="text-2xl font-bold text-green-400 mt-2">28/30</p>
          <div className="w-full bg-slate-600 rounded h-1 mt-2">
            <div className="bg-green-400 h-1 rounded" style={{ width: '93%' }}></div>
          </div>
        </div>

        <div className="bg-slate-700 rounded-lg p-4 border border-slate-600">
          <p className="text-slate-400 text-xs font-medium">Financial Stability</p>
          <p className="text-2xl font-bold text-yellow-400 mt-2">16/20</p>
          <div className="w-full bg-slate-600 rounded h-1 mt-2">
            <div className="bg-yellow-400 h-1 rounded" style={{ width: '80%' }}></div>
          </div>
        </div>

        <div className="bg-slate-700 rounded-lg p-4 border border-slate-600">
          <p className="text-slate-400 text-xs font-medium">Operational Risk</p>
          <p className="text-2xl font-bold text-orange-400 mt-2">9/15</p>
          <div className="w-full bg-slate-600 rounded h-1 mt-2">
            <div className="bg-orange-400 h-1 rounded" style={{ width: '60%' }}></div>
          </div>
        </div>

        <div className="bg-slate-700 rounded-lg p-4 border border-slate-600">
          <p className="text-slate-400 text-xs font-medium">Market Behavior</p>
          <p className="text-2xl font-bold text-purple-400 mt-2">4/10</p>
          <div className="w-full bg-slate-600 rounded h-1 mt-2">
            <div className="bg-purple-400 h-1 rounded" style={{ width: '40%' }}></div>
          </div>
        </div>
      </div>

      <div className="bg-slate-700 rounded-lg p-6 border border-slate-600">
        <h3 className="text-lg font-bold text-white mb-4">Score Trends (Last 6 Months)</h3>
        <div className="h-64 bg-slate-800 rounded flex items-end justify-around px-4 py-4">
          {[65, 68, 70, 72, 75, 82].map((score, i) => (
            <div key={i} className="flex flex-col items-center">
              <div
                className="bg-gradient-to-t from-blue-500 to-blue-400 rounded-t w-8"
                style={{ height: `${(score / 100) * 200}px` }}
              ></div>
              <p className="text-xs text-slate-400 mt-2">Month {i + 1}</p>
            </div>
          ))}
        </div>
      </div>
    </div>
  );
}
