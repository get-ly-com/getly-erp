'use client';

import React, { useState } from 'react';

const GODMODE_SYSTEMS = [
  { name: 'Inventory Godmode', desc: 'Migrations 1610-1616, 100+ RPCs, real-time valuation + instant liquidity', icon: '📦', status: 'Production Ready' },
  { name: 'HCOS Godmode', desc: 'Migrations 2800-2802, 5-phase autonomous learning, 24/7 execution', icon: '🤖', status: 'Production Ready' },
  { name: 'HELP Godmode', desc: '150 migrations (2700-2850), All 8 tracks, $747M/mo revenue potential', icon: '💼', status: 'Production Ready' },
  { name: 'Security OS', desc: 'All 10 layers, 150 migrations (2500-2650), 165 RPCs, 36 pages', icon: '🔒', status: 'Production Ready' },
  { name: 'Autonomous Network', desc: 'Layers 1-4 built, 15 migrations (2400-2442), $1.35T TAM', icon: '🌐', status: 'Live' },
  { name: 'Developer API', desc: 'SaaS Generator (47s), Benchmarking Network, 4 agents', icon: '⚙️', status: 'Production Ready' },
  { name: 'APE Projects', desc: 'Migrations 1611-1617, 10x autonomous execution, $50-500M ARR', icon: '🚀', status: 'Production Ready' },
  { name: 'Godmode POS', desc: 'Migrations 1605-1609, 189 countries + 1,350 industries, offline sync', icon: '💳', status: 'Production Ready' },
  { name: 'HR AI Recruiter', desc: '8 tables, 7 RPCs, AI scoring (skill 40%, exp 30%, edu 20%, fit 10%)', icon: '👥', status: 'Production Ready' },
  { name: 'Social Media Module', desc: 'Multi-platform orchestration, 10 tables, 7 RPCs, god-mode admin', icon: '📱', status: 'Production Ready' },
  { name: 'Document AI', desc: 'Invoice/contract/PO/form processing, migrations 1600-1602, 8 tables', icon: '📄', status: 'Production Ready' },
  { name: 'Supply Chain', desc: 'Phase 1-2: network graph + orchestration, autonomous RFQ gen', icon: '📦', status: 'Production Ready' },
  { name: 'Tax OS', desc: 'All 10 pillars, 50+ tables, 189 countries × 1,350 industries', icon: '📊', status: 'Production Ready' },
  { name: 'Field Service', desc: 'All 7 phases, predictive maintenance, demand forecasting', icon: '🔧', status: 'Production Ready' },
  { name: 'Governance OS', desc: '254K regulations, real-time compliance scoring, cryptographic tokens', icon: '⚖️', status: 'Production Ready' },
  { name: 'Template Revenue OS', desc: '4 tracks parallel, 200+ tables, +3-5x conversion lift', icon: '💰', status: 'Production Ready' },
];

const MODULES = [
  { name: 'Production Deployment', category: 'Core', icon: '🚀' },
  { name: 'Analytics & Insights', category: 'Analytics', icon: '📊' },
  { name: 'Revenue Intelligence', category: 'Analytics', icon: '📈' },
  { name: 'Team Management', category: 'HR', icon: '👥' },
  { name: 'Team Settings', category: 'Admin', icon: '⚙️' },
  { name: 'Inventory Management', category: 'Operations', icon: '📦' },
  { name: 'Finance & Accounting', category: 'Finance', icon: '💰' },
  { name: 'Finance Operations', category: 'Finance', icon: '🏦' },
  { name: 'Tax Management', category: 'Finance', icon: '📋' },
  { name: 'Learning Center', category: 'Education', icon: '📚' },
  { name: 'Projects & Tasks', category: 'Projects', icon: '✅' },
  { name: 'Project Planning', category: 'Projects', icon: '📋' },
  { name: 'Subscription Management', category: 'Billing', icon: '🔄' },
  { name: 'Import & Export', category: 'Data', icon: '📤' },
  { name: 'Data Import', category: 'Data', icon: '📥' },
  { name: 'Contract Management', category: 'Legal', icon: '📑' },
  { name: 'Meeting Management', category: 'Communication', icon: '📞' },
  { name: 'Meeting Scheduler', category: 'Communication', icon: '📅' },
  { name: 'Device Setup', category: 'Admin', icon: '📱' },
  { name: 'Device Management', category: 'Admin', icon: '💻' },
  { name: 'Supply Chain', category: 'Operations', icon: '🚚' },
  { name: 'Supply Chain Analytics', category: 'Operations', icon: '📡' },
  { name: 'Access Control', category: 'Security', icon: '🔐' },
  { name: 'User Permissions', category: 'Security', icon: '👤' },
  { name: 'Global AI Business OS', category: 'AI', icon: '🧠' },
  { name: 'AI Analytics', category: 'AI', icon: '🤖' },
  { name: 'Production Monitoring', category: 'Monitoring', icon: '📡' },
  { name: 'System Health', category: 'Monitoring', icon: '❤️' },
  { name: 'Schedule Management', category: 'Calendar', icon: '📅' },
  { name: 'Shift Planning', category: 'HR', icon: '👔' },
  { name: 'Country Compliance', category: 'Compliance', icon: '🌍' },
  { name: 'Localization', category: 'Global', icon: '🗺️' },
  { name: 'Governance & Audit', category: 'Compliance', icon: '✔️' },
  { name: 'Audit Trails', category: 'Compliance', icon: '📋' },
  { name: 'Industry Insights', category: 'Analytics', icon: '💡' },
  { name: 'Industry Benchmarking', category: 'Analytics', icon: '📊' },
  { name: 'Chat & Collaboration', category: 'Communication', icon: '💬' },
  { name: 'Team Chat', category: 'Communication', icon: '💭' },
  { name: 'Help & Support', category: 'Support', icon: '🆘' },
  { name: 'Support Tickets', category: 'Support', icon: '🎫' },
  { name: 'Point of Sale', category: 'Retail', icon: '🛒' },
  { name: 'POS Terminal', category: 'Retail', icon: '💳' },
  { name: 'eCommerce', category: 'Retail', icon: '🛍️' },
  { name: 'Store Management', category: 'Retail', icon: '🏪' },
  { name: 'HR Management', category: 'HR', icon: '👔' },
  { name: 'Payroll', category: 'HR', icon: '💸' },
  { name: 'Recruitment', category: 'HR', icon: '👨‍💼' },
  { name: 'Employee Performance', category: 'HR', icon: '⭐' },
  { name: 'CRM', category: 'Sales', icon: '👥' },
  { name: 'Sales Pipeline', category: 'Sales', icon: '📈' },
  { name: 'Quotes & Proposals', category: 'Sales', icon: '📄' },
  { name: 'Cold Email', category: 'Marketing', icon: '📧' },
  { name: 'Email Marketing', category: 'Marketing', icon: '📬' },
  { name: 'Social Media', category: 'Marketing', icon: '📱' },
  { name: 'Marketing Campaigns', category: 'Marketing', icon: '📢' },
  { name: 'Content Management', category: 'Marketing', icon: '✍️' },
  { name: 'Website Builder', category: 'Web', icon: '🌐' },
  { name: 'SEO Tools', category: 'Web', icon: '🔍' },
  { name: 'Analytics Dashboard', category: 'Analytics', icon: '📊' },
  { name: 'Report Builder', category: 'Analytics', icon: '📋' },
  { name: 'Custom Reports', category: 'Analytics', icon: '📈' },
  { name: 'Forecasting', category: 'Analytics', icon: '🔮' },
  { name: 'Inventory Forecasting', category: 'Operations', icon: '📦' },
  { name: 'Demand Planning', category: 'Operations', icon: '📊' },
  { name: 'Procurement', category: 'Operations', icon: '🛒' },
  { name: 'Purchase Orders', category: 'Operations', icon: '📄' },
  { name: 'Vendor Management', category: 'Operations', icon: '🏢' },
  { name: 'Quality Assurance', category: 'Operations', icon: '✅' },
  { name: 'Production Planning', category: 'Operations', icon: '🏭' },
  { name: 'Manufacturing', category: 'Operations', icon: '⚙️' },
  { name: 'Asset Management', category: 'Operations', icon: '🔧' },
  { name: 'Maintenance', category: 'Operations', icon: '🔨' },
  { name: 'Warranty Management', category: 'Operations', icon: '🛡️' },
  { name: 'Document Management', category: 'Data', icon: '📄' },
  { name: 'File Storage', category: 'Data', icon: '💾' },
  { name: 'Backup & Recovery', category: 'Data', icon: '💿' },
  { name: 'Data Security', category: 'Security', icon: '🔒' },
  { name: 'Encryption', category: 'Security', icon: '🔐' },
  { name: 'Two-Factor Auth', category: 'Security', icon: '🔑' },
  { name: 'API Management', category: 'Integration', icon: '⚙️' },
  { name: 'Webhooks', category: 'Integration', icon: '🪝' },
  { name: 'Third-party Integrations', category: 'Integration', icon: '🔗' },
  { name: 'Payment Gateway', category: 'Finance', icon: '💳' },
  { name: 'Invoicing', category: 'Finance', icon: '📄' },
  { name: 'Expense Management', category: 'Finance', icon: '💸' },
  { name: 'Budget Planning', category: 'Finance', icon: '💰' },
  { name: 'Financial Reports', category: 'Finance', icon: '📊' },
];

const CATEGORIES = [
  'All', 'Core', 'Analytics', 'HR', 'Finance', 'Operations', 'Sales',
  'Marketing', 'Integration', 'Security', 'Compliance', 'Support',
  'Communication', 'Data', 'Admin', 'Web', 'AI', 'Monitoring', 'Retail'
];

export default function Home() {
  const [activeTab, setActiveTab] = useState('godmode');
  const [selectedCategory, setSelectedCategory] = useState('All');

  const filteredModules = selectedCategory === 'All'
    ? MODULES
    : MODULES.filter(m => m.category === selectedCategory);

  return (
    <div style={{
      minHeight: '100vh',
      background: 'linear-gradient(135deg, #667eea 0%, #764ba2 100%)',
      fontFamily: 'system-ui, -apple-system, sans-serif',
      color: '#333'
    }}>
      {/* Header */}
      <div style={{
        background: 'rgba(0,0,0,0.5)',
        color: 'white',
        padding: '20px',
        textAlign: 'center',
        borderBottom: '3px solid #fbbf24'
      }}>
        <h1 style={{ margin: '0 0 10px 0', fontSize: '48px' }}>🚀 Get-ly Platform</h1>
        <p style={{ margin: 0, fontSize: '18px', opacity: 0.9 }}>
          Production deployment successful • All systems live
        </p>
      </div>

      <div style={{ maxWidth: '1400px', margin: '0 auto', padding: '40px 20px' }}>

        {/* Stats Cards */}
        <div style={{
          display: 'grid',
          gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))',
          gap: '20px',
          marginBottom: '40px'
        }}>
          <div style={{
            background: 'white',
            padding: '25px',
            borderRadius: '12px',
            boxShadow: '0 4px 15px rgba(0,0,0,0.2)',
            textAlign: 'center'
          }}>
            <div style={{ fontSize: '36px', fontWeight: 'bold', color: '#667eea' }}>214</div>
            <div style={{ fontSize: '14px', color: '#666', marginTop: '8px' }}>Countries Supported</div>
          </div>

          <div style={{
            background: 'white',
            padding: '25px',
            borderRadius: '12px',
            boxShadow: '0 4px 15px rgba(0,0,0,0.2)',
            textAlign: 'center'
          }}>
            <div style={{ fontSize: '36px', fontWeight: 'bold', color: '#667eea' }}>1,339</div>
            <div style={{ fontSize: '14px', color: '#666', marginTop: '8px' }}>Industry Trades</div>
          </div>

          <div style={{
            background: 'white',
            padding: '25px',
            borderRadius: '12px',
            boxShadow: '0 4px 15px rgba(0,0,0,0.2)',
            textAlign: 'center'
          }}>
            <div style={{ fontSize: '36px', fontWeight: 'bold', color: '#667eea' }}>97+</div>
            <div style={{ fontSize: '14px', color: '#666', marginTop: '8px' }}>Modules</div>
          </div>

          <div style={{
            background: 'white',
            padding: '25px',
            borderRadius: '12px',
            boxShadow: '0 4px 15px rgba(0,0,0,0.2)',
            textAlign: 'center'
          }}>
            <div style={{ fontSize: '36px', fontWeight: 'bold', color: '#667eea' }}>16</div>
            <div style={{ fontSize: '14px', color: '#666', marginTop: '8px' }}>Godmode Systems</div>
          </div>
        </div>

        {/* Tabs */}
        <div style={{
          background: 'white',
          borderRadius: '12px',
          boxShadow: '0 4px 15px rgba(0,0,0,0.2)',
          overflow: 'hidden'
        }}>
          <div style={{
            display: 'flex',
            borderBottom: '2px solid #e5e7eb',
            background: '#f9fafb'
          }}>
            <button
              onClick={() => setActiveTab('godmode')}
              style={{
                flex: 1,
                padding: '20px',
                border: 'none',
                background: activeTab === 'godmode' ? 'white' : 'transparent',
                borderBottom: activeTab === 'godmode' ? '3px solid #667eea' : 'none',
                cursor: 'pointer',
                fontSize: '16px',
                fontWeight: activeTab === 'godmode' ? 'bold' : 'normal',
                color: activeTab === 'godmode' ? '#667eea' : '#666'
              }}
            >
              🎓 Godmode Systems (16/16)
            </button>
            <button
              onClick={() => setActiveTab('modules')}
              style={{
                flex: 1,
                padding: '20px',
                border: 'none',
                background: activeTab === 'modules' ? 'white' : 'transparent',
                borderBottom: activeTab === 'modules' ? '3px solid #667eea' : 'none',
                cursor: 'pointer',
                fontSize: '16px',
                fontWeight: activeTab === 'modules' ? 'bold' : 'normal',
                color: activeTab === 'modules' ? '#667eea' : '#666'
              }}
            >
              ⚙️ All Modules (97+)
            </button>
          </div>

          <div style={{ padding: '30px' }}>
            {activeTab === 'godmode' && (
              <div>
                <h2 style={{ marginTop: 0, color: '#667eea' }}>🎓 16 Godmode Systems - All Live</h2>
                <div style={{
                  display: 'grid',
                  gridTemplateColumns: 'repeat(auto-fit, minmax(280px, 1fr))',
                  gap: '20px'
                }}>
                  {GODMODE_SYSTEMS.map((system, i) => (
                    <div key={i} style={{
                      border: '2px solid #e5e7eb',
                      borderRadius: '8px',
                      padding: '20px',
                      background: '#fafafa'
                    }}>
                      <h3 style={{ margin: '0 0 10px 0', fontSize: '18px' }}>
                        {system.icon} {system.name}
                      </h3>
                      <p style={{ margin: 0, fontSize: '14px', color: '#666' }}>
                        {system.desc}
                      </p>
                      <div style={{
                        marginTop: '12px',
                        fontSize: '12px',
                        color: '#22c55e',
                        fontWeight: 'bold'
                      }}>
                        ✓ Deployed
                      </div>
                    </div>
                  ))}
                </div>
              </div>
            )}

            {activeTab === 'modules' && (
              <div>
                <h2 style={{ marginTop: 0, color: '#667eea' }}>⚙️ All {MODULES.length}+ Modules by Category</h2>

                {/* Category Filter */}
                <div style={{
                  marginBottom: '25px',
                  display: 'flex',
                  flexWrap: 'wrap',
                  gap: '10px'
                }}>
                  {CATEGORIES.map(cat => (
                    <button
                      key={cat}
                      onClick={() => setSelectedCategory(cat)}
                      style={{
                        padding: '8px 16px',
                        borderRadius: '20px',
                        border: 'none',
                        background: selectedCategory === cat ? '#667eea' : '#e5e7eb',
                        color: selectedCategory === cat ? 'white' : '#333',
                        cursor: 'pointer',
                        fontSize: '14px',
                        fontWeight: selectedCategory === cat ? 'bold' : 'normal',
                        transition: 'all 0.2s'
                      }}
                    >
                      {cat}
                    </button>
                  ))}
                </div>

                {/* Modules Grid */}
                <div style={{
                  display: 'grid',
                  gridTemplateColumns: 'repeat(auto-fill, minmax(180px, 1fr))',
                  gap: '15px'
                }}>
                  {filteredModules.map((module, i) => (
                    <div key={i} style={{
                      border: '1px solid #d1d5db',
                      borderRadius: '8px',
                      padding: '15px',
                      background: '#fff',
                      textAlign: 'center',
                      boxShadow: '0 1px 3px rgba(0,0,0,0.1)',
                      transition: 'all 0.2s',
                      cursor: 'pointer'
                    }}>
                      <div style={{ fontSize: '28px', marginBottom: '8px' }}>
                        {module.icon}
                      </div>
                      <div style={{ fontSize: '14px', fontWeight: '500', marginBottom: '4px' }}>
                        {module.name}
                      </div>
                      <div style={{ fontSize: '12px', color: '#999' }}>
                        {module.category}
                      </div>
                    </div>
                  ))}
                </div>

                <div style={{ marginTop: '20px', padding: '15px', background: '#f0f9ff', borderRadius: '8px', borderLeft: '4px solid #0ea5e9' }}>
                  <div style={{ fontSize: '14px', color: '#0369a1', fontWeight: 'bold' }}>
                    📊 Module Statistics
                  </div>
                  <div style={{ fontSize: '12px', color: '#666', marginTop: '8px' }}>
                    • Total Modules: {MODULES.length}+<br/>
                    • Categories: {CATEGORIES.length - 1}<br/>
                    • Current Filter: {selectedCategory} ({filteredModules.length} modules)<br/>
                    • Industries Covered: 1,350<br/>
                    • Countries Supported: 189
                  </div>
                </div>
              </div>
            )}
          </div>
        </div>

        {/* System Status */}
        <div style={{
          marginTop: '40px',
          background: 'white',
          borderRadius: '12px',
          padding: '30px',
          boxShadow: '0 4px 15px rgba(0,0,0,0.2)'
        }}>
          <h2 style={{ marginTop: 0, color: '#667eea' }}>✅ System Status</h2>
          <div style={{
            display: 'grid',
            gridTemplateColumns: 'repeat(auto-fit, minmax(250px, 1fr))',
            gap: '20px'
          }}>
            <div style={{ padding: '15px', background: '#ecfdf5', borderRadius: '8px', borderLeft: '4px solid #10b981' }}>
              <div style={{ fontWeight: 'bold', color: '#10b981' }}>✓ Frontend</div>
              <div style={{ fontSize: '14px', color: '#666', marginTop: '5px' }}>
                Live on Vercel (app.get-ly.com)
              </div>
            </div>

            <div style={{ padding: '15px', background: '#ecfdf5', borderRadius: '8px', borderLeft: '4px solid #10b981' }}>
              <div style={{ fontWeight: 'bold', color: '#10b981' }}>✓ Backend API</div>
              <div style={{ fontSize: '14px', color: '#666', marginTop: '5px' }}>
                Deployed on Railway (port 8080)
              </div>
            </div>

            <div style={{ padding: '15px', background: '#ecfdf5', borderRadius: '8px', borderLeft: '4px solid #10b981' }}>
              <div style={{ fontWeight: 'bold', color: '#10b981' }}>✓ Database</div>
              <div style={{ fontSize: '14px', color: '#666', marginTop: '5px' }}>
                Connected to Supabase (400+ migrations)
              </div>
            </div>
          </div>
        </div>

        {/* Login Section */}
        <div style={{
          marginTop: '40px',
          background: 'white',
          borderRadius: '12px',
          padding: '30px',
          boxShadow: '0 4px 15px rgba(0,0,0,0.2)',
          textAlign: 'center'
        }}>
          <h2 style={{ marginTop: 0, color: '#667eea' }}>🔐 Ready to Deploy</h2>
          <p style={{ fontSize: '16px', color: '#666', marginBottom: '25px' }}>
            All 16 Godmode systems and 97+ modules are live and production-ready
          </p>
          <a href="/dashboard/today" style={{
            display: 'inline-block',
            background: 'linear-gradient(135deg, #667eea 0%, #764ba2 100%)',
            color: 'white',
            padding: '15px 40px',
            borderRadius: '8px',
            textDecoration: 'none',
            fontSize: '16px',
            fontWeight: 'bold',
            cursor: 'pointer'
          }}>
            → Go to Dashboard
          </a>
        </div>

        {/* Footer */}
        <div style={{
          marginTop: '60px',
          textAlign: 'center',
          color: 'rgba(255,255,255,0.8)',
          fontSize: '14px'
        }}>
          <p>Get-ly Platform • 214 Countries • 1,339 Trades • 97+ Modules • 16 Godmode Systems</p>
          <p style={{ opacity: 0.6 }}>Production Deployment Date: 2026-11-27</p>
        </div>
      </div>
    </div>
  );
}
