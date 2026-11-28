import React, { useState, useEffect } from 'react';
import { rpc } from '@/lib/db';

interface AIExecutive {
  role_id: string;
  role_name: string;
  ai_name: string;
  department: string;
  reports_to: string | null;
  capability_level: string;
  status: string;
  performance_score: number;
  authorized_tools: string[];
  proposals_made: number;
  proposals_approved: number;
  decisions_logged: number;
}

interface AIRole {
  id: string;
  role_name: string;
  department: string;
  job_description: string;
  can_prepare: boolean;
  can_execute: boolean;
  can_approve_others: boolean;
  authorized_tools: string[];
  permission_level: string;
}

export function AIOrganization() {
  const [executives, setExecutives] = useState<AIExecutive[]>([]);
  const [loading, setLoading] = useState(true);
  const [selectedRole, setSelectedRole] = useState<AIExecutive | null>(null);
  const [period, setPeriod] = useState<'30' | '90'>('30');

  useEffect(() => {
    loadOrgChart();
  }, []);

  const loadOrgChart = async () => {
    try {
      setLoading(true);
      const result = await rpc('ai_workforce', 'get_org_chart', {});
      setExecutives(result || []);
    } catch (error) {
      console.error('Failed to load org chart:', error);
    } finally {
      setLoading(false);
    }
  };

  const getCapabilityColor = (level: string) => {
    const colors: Record<string, string> = {
      beginner: 'bg-blue-100 text-blue-800',
      intermediate: 'bg-purple-100 text-purple-800',
      expert: 'bg-green-100 text-green-800',
      pro: 'bg-orange-100 text-orange-800',
      ultra_pro: 'bg-red-100 text-red-800',
    };
    return colors[level] || 'bg-gray-100 text-gray-800';
  };

  const getDepartmentColor = (dept: string) => {
    const colors: Record<string, string> = {
      'Executive': 'bg-slate-200',
      'Finance': 'bg-green-100',
      'Operations': 'bg-blue-100',
      'Sales': 'bg-orange-100',
      'HR': 'bg-pink-100',
      'Procurement': 'bg-yellow-100',
      'Technical': 'bg-indigo-100',
    };
    return colors[dept] || 'bg-gray-50';
  };

  if (loading) return <div className="p-6">Loading AI organization...</div>;
  if (!executives.length) return <div className="p-6 text-gray-500">No AI roles configured yet.</div>;

  // Group by department
  const byDept = executives.reduce((acc, exec) => {
    if (!acc[exec.department]) acc[exec.department] = [];
    acc[exec.department].push(exec);
    return acc;
  }, {} as Record<string, AIExecutive[]>);

  const ceoAssistant = executives.find(e => e.role_name === 'CEO Assistant');
  const directReports = executives.filter(e => e.reports_to === 'CEO Assistant');

  return (
    <div className="p-6 bg-white rounded-lg shadow-md">
      <h2 className="text-2xl font-bold mb-6">AI Digital Workforce Organization</h2>

      {/* CEO at top */}
      {ceoAssistant && (
        <div className="mb-8 p-4 bg-gradient-to-r from-purple-100 to-blue-100 rounded-lg border-2 border-purple-300">
          <div className="flex items-center justify-between cursor-pointer hover:opacity-80" onClick={() => setSelectedRole(ceoAssistant)}>
            <div>
              <h3 className="text-lg font-bold">{ceoAssistant.ai_name}</h3>
              <p className="text-sm text-gray-700">{ceoAssistant.role_name}</p>
            </div>
            <span className={`px-3 py-1 rounded-full text-xs font-semibold ${getCapabilityColor(ceoAssistant.capability_level)}`}>
              {ceoAssistant.capability_level}
            </span>
          </div>
        </div>
      )}

      {/* Direct reports (COO, CFO, CMO, CTO) */}
      {directReports.length > 0 && (
        <div className="mb-8">
          <h4 className="text-sm font-bold text-gray-600 mb-3">Executive Team</h4>
          <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-3">
            {directReports.map(exec => (
              <div
                key={exec.role_id}
                onClick={() => setSelectedRole(exec)}
                className={`p-3 border rounded-lg cursor-pointer hover:shadow-md transition-shadow ${getDepartmentColor(exec.department)}`}
              >
                <p className="font-semibold text-sm">{exec.ai_name}</p>
                <p className="text-xs text-gray-600">{exec.role_name}</p>
                <div className="mt-2 flex gap-1">
                  <span className={`text-xs px-2 py-1 rounded ${getCapabilityColor(exec.capability_level)}`}>
                    {exec.capability_level}
                  </span>
                </div>
              </div>
            ))}
          </div>
        </div>
      )}

      {/* All roles by department */}
      <div>
        <h4 className="text-sm font-bold text-gray-600 mb-3">Departments</h4>
        <div className="space-y-4">
          {Object.entries(byDept)
            .filter(([dept]) => dept !== 'Executive')
            .map(([dept, deptExecs]) => (
              <div key={dept} className={`p-4 rounded-lg ${getDepartmentColor(dept)}`}>
                <h5 className="font-semibold text-sm mb-2">{dept}</h5>
                <div className="space-y-2">
                  {deptExecs.map(exec => (
                    <div
                      key={exec.role_id}
                      onClick={() => setSelectedRole(exec)}
                      className="flex items-center justify-between p-2 bg-white/60 rounded hover:bg-white cursor-pointer"
                    >
                      <div>
                        <p className="text-sm font-medium">{exec.ai_name}</p>
                        <p className="text-xs text-gray-500">{exec.role_name}</p>
                      </div>
                      <div className="text-right text-xs">
                        <div className="font-semibold">{exec.proposals_made} proposals</div>
                        <div className="text-gray-600">{exec.proposals_approved} approved</div>
                      </div>
                    </div>
                  ))}
                </div>
              </div>
            ))}
        </div>
      </div>

      {/* Selected role detail panel */}
      {selectedRole && (
        <div className="fixed inset-0 bg-black/50 flex items-center justify-center p-4 z-50">
          <div className="bg-white rounded-lg shadow-xl max-w-2xl w-full max-h-[90vh] overflow-y-auto p-6">
            <div className="flex justify-between items-start mb-4">
              <div>
                <h3 className="text-2xl font-bold">{selectedRole.ai_name}</h3>
                <p className="text-gray-600">{selectedRole.role_name}</p>
              </div>
              <button
                onClick={() => setSelectedRole(null)}
                className="text-gray-400 hover:text-gray-600 text-2xl"
              >
                ×
              </button>
            </div>

            <div className="space-y-4">
              <div>
                <h4 className="font-semibold mb-2">Profile</h4>
                <div className="grid grid-cols-2 gap-2 text-sm">
                  <div>
                    <p className="text-gray-600">Department</p>
                    <p className="font-medium">{selectedRole.department}</p>
                  </div>
                  <div>
                    <p className="text-gray-600">Capability Level</p>
                    <p className={`font-medium px-2 py-1 rounded w-fit ${getCapabilityColor(selectedRole.capability_level)}`}>
                      {selectedRole.capability_level}
                    </p>
                  </div>
                  <div>
                    <p className="text-gray-600">Status</p>
                    <p className="font-medium">{selectedRole.status}</p>
                  </div>
                  <div>
                    <p className="text-gray-600">Reports To</p>
                    <p className="font-medium">{selectedRole.reports_to || '—'}</p>
                  </div>
                </div>
              </div>

              <div>
                <h4 className="font-semibold mb-2">Authorized Tools</h4>
                <div className="flex flex-wrap gap-2">
                  {selectedRole.authorized_tools.map(tool => (
                    <span key={tool} className="bg-blue-100 text-blue-800 px-2 py-1 rounded text-xs">
                      {tool}
                    </span>
                  ))}
                </div>
              </div>

              <div>
                <h4 className="font-semibold mb-2">Performance ({period} days)</h4>
                <div className="grid grid-cols-2 gap-2 text-sm">
                  <div className="bg-blue-50 p-2 rounded">
                    <p className="text-gray-600">Proposals Made</p>
                    <p className="text-lg font-bold">{selectedRole.proposals_made}</p>
                  </div>
                  <div className="bg-green-50 p-2 rounded">
                    <p className="text-gray-600">Approved</p>
                    <p className="text-lg font-bold">{selectedRole.proposals_approved}</p>
                  </div>
                  <div className="bg-purple-50 p-2 rounded">
                    <p className="text-gray-600">Decisions Logged</p>
                    <p className="text-lg font-bold">{selectedRole.decisions_logged}</p>
                  </div>
                  <div className="bg-orange-50 p-2 rounded">
                    <p className="text-gray-600">Score</p>
                    <p className="text-lg font-bold">{selectedRole.performance_score.toFixed(1)}</p>
                  </div>
                </div>
              </div>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
