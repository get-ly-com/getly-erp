import React, { useEffect, useState } from 'react';

export default function PayrollDashboard() {
  const [summary, setSummary] = useState<any>(null);
  const [taxFilings, setTaxFilings] = useState<any[]>([]);
  const [compliance, setCompliance] = useState<any>(null);

  useEffect(() => {
    const fetchData = async () => {
      try {
        const [summaryRes, taxRes, complianceRes] = await Promise.all([
          fetch('/api/autonomous/payroll/summary'),
          fetch('/api/autonomous/payroll/tax-filings'),
          fetch('/api/autonomous/payroll/compliance'),
        ]);

        const summaryData = await summaryRes.json();
        const taxData = await taxRes.json();
        const complianceData = await complianceRes.json();

        setSummary(summaryData);
        setTaxFilings(taxData);
        setCompliance(complianceData);
      } catch (error) {
        console.error('Error fetching payroll data:', error);
      }
    };

    fetchData();
  }, []);

  return (
    <div className="min-h-screen bg-gradient-to-br from-slate-900 to-slate-800 p-8">
      <div className="max-w-7xl mx-auto">
        <h1 className="text-4xl font-bold text-white mb-8">💼 Autonomous Payroll Center</h1>

        {/* Summary Cards */}
        <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4 mb-8">
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Total Employees</p>
            <p className="text-white text-3xl font-bold">{summary?.totalEmployees || 0}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Total Payroll</p>
            <p className="text-white text-3xl font-bold">${(summary?.totalPayroll || 0).toLocaleString()}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Taxes & Withholdings</p>
            <p className="text-white text-3xl font-bold">${(summary?.taxes || 0).toLocaleString()}</p>
          </div>
          <div className="bg-slate-800 rounded-lg p-6 border border-slate-700">
            <p className="text-gray-400 text-sm mb-2">Compliance Rate</p>
            <p className="text-white text-3xl font-bold text-green-400">{(compliance?.complianceRate || 0).toFixed(1)}%</p>
          </div>
        </div>

        {/* Tax Filings */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700 mb-8">
          <h2 className="text-2xl font-semibold text-white mb-4">Tax Filings by Country</h2>
          <div className="space-y-3">
            {taxFilings.map((filing, idx) => (
              <div key={idx} className="bg-slate-700 p-4 rounded flex justify-between items-center">
                <div>
                  <p className="text-white font-semibold">{filing.country}</p>
                  <p className="text-gray-400 text-sm">Filed: {new Date(filing.filingDate).toLocaleDateString()}</p>
                </div>
                <span className={`px-3 py-1 rounded font-semibold text-sm ${
                  filing.status === 'filed'
                    ? 'bg-green-600 text-white'
                    : filing.status === 'pending'
                    ? 'bg-yellow-600 text-white'
                    : 'bg-red-600 text-white'
                }`}>
                  {filing.status.toUpperCase()}
                </span>
              </div>
            ))}
          </div>
        </div>

        {/* Compliance Violations */}
        <div className="bg-slate-800 rounded-lg p-6 shadow-lg border border-slate-700">
          <h2 className="text-2xl font-semibold text-white mb-4">Compliance Violations</h2>
          <div className="mb-4 p-4 bg-slate-700 rounded">
            <div className="flex justify-between mb-2">
              <span className="text-gray-300">Detected & Auto-Corrected</span>
              <span className="text-green-400 font-semibold">{compliance?.correctionsMade || 0}</span>
            </div>
          </div>
          {compliance?.violations && compliance.violations.length > 0 ? (
            <div className="space-y-3">
              {compliance.violations.map((v: any, idx: number) => (
                <div key={idx} className="bg-slate-700 p-4 rounded border border-slate-600">
                  <p className="text-white font-semibold">{v.violation_type}</p>
                  <p className="text-gray-400 text-sm">{v.description}</p>
                  <p className="text-xs mt-2">
                    <span className={v.resolved ? 'text-green-400' : 'text-yellow-400'}>
                      {v.resolved ? '✓ Resolved' : 'Pending'}
                    </span>
                  </p>
                </div>
              ))}
            </div>
          ) : (
            <p className="text-gray-400">No violations detected</p>
          )}
        </div>
      </div>
    </div>
  );
}
