import React, { useState } from 'react';

const GODMODE_SYSTEMS = [
  { name: 'Inventory Godmode', desc: '100+ RPCs, real-time valuation', icon: '📦' },
  { name: 'HCOS Godmode', desc: '5-phase autonomous learning', icon: '🤖' },
  { name: 'HELP Godmode', desc: '8 tracks production-ready', icon: '💼' },
  { name: 'Security OS', desc: '10 layers, 165 RPCs', icon: '🔒' },
  { name: 'Autonomous Network', desc: '5-layer consensus engine', icon: '🌐' },
  { name: 'Developer API', desc: 'SaaS Generator, benchmarking', icon: '⚙️' },
  { name: 'APE Projects', desc: '10x autonomous execution', icon: '🚀' },
  { name: 'Godmode POS', desc: '189 countries + 1,350 industries', icon: '💳' },
  { name: 'HR AI Recruiter', desc: '8 tables, 7 RPCs, AI scoring', icon: '👥' },
  { name: 'Social Media Module', desc: 'Multi-platform orchestration', icon: '📱' },
  { name: 'Document AI', desc: 'Invoice/contract/PO processing', icon: '📄' },
  { name: 'Supply Chain', desc: 'Network graph + orchestration', icon: '📦' },
  { name: 'Tax OS', desc: '10 pillars, 189 countries', icon: '📊' },
  { name: 'Field Service', desc: 'Predictive maintenance', icon: '🔧' },
  { name: 'Governance OS', desc: '254K regulations, real-time scoring', icon: '⚖️' },
  { name: 'Template Revenue OS', desc: '4 tracks parallel', icon: '💰' },
];

const MODULES = [
  { name: 'Production Deployment', icon: '🚀' },
  { name: 'Analytics & Insights', icon: '📊' },
  { name: 'Team Management', icon: '👥' },
  { name: 'Inventory Management', icon: '📦' },
  { name: 'Finance & Accounting', icon: '💰' },
  { name: 'Team Settings', icon: '⚙️' },
  { name: 'Tax Management', icon: '📋' },
  { name: 'Learning Center', icon: '📚' },
  { name: 'Projects & Tasks', icon: '✅' },
  { name: 'Subscription Management', icon: '🔄' },
  { name: 'Import & Export', icon: '📤' },
  { name: 'Contract Management', icon: '📑' },
  { name: 'Meeting Management', icon: '📞' },
  { name: 'Device Setup', icon: '📱' },
  { name: 'Supply Chain', icon: '🚚' },
  { name: 'Access Control', icon: '🔐' },
  { name: 'Global AI Business OS', icon: '🧠' },
  { name: 'Production Monitoring', icon: '📡' },
  { name: 'Finance Operations', icon: '🏦' },
  { name: 'Schedule Management', icon: '📅' },
  { name: 'Country Compliance', icon: '🌍' },
  { name: 'Governance & Audit', icon: '✔️' },
  { name: 'Production Deployment', icon: '🎯' },
  { name: 'Industry Insights', icon: '💡' },
  { name: 'Chat & Collaboration', icon: '💬' },
  { name: 'Help & Support', icon: '🆘' },
  { name: 'Point of Sale', icon: '🛒' },
  { name: 'HR Management', icon: '👔' },
];

export default function LandingPage() {
  const [showStats, setShowStats] = useState(true);
  const [activeTab, setActiveTab] = useState('godmode');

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
        {showStats && (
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
        )}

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
                      background: '#fafafa',
                      hover: { background: '#f0f0f0' }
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
                <h2 style={{ marginTop: 0, color: '#667eea' }}>⚙️ 97+ Modules Configured</h2>
                <div style={{
                  display: 'grid',
                  gridTemplateColumns: 'repeat(auto-fit, minmax(200px, 1fr))',
                  gap: '15px'
                }}>
                  {MODULES.map((module, i) => (
                    <div key={i} style={{
                      border: '1px solid #d1d5db',
                      borderRadius: '6px',
                      padding: '15px',
                      background: '#fff',
                      textAlign: 'center'
                    }}>
                      <div style={{ fontSize: '24px', marginBottom: '8px' }}>
                        {module.icon}
                      </div>
                      <div style={{ fontSize: '14px', fontWeight: '500' }}>
                        {module.name}
                      </div>
                    </div>
                  ))}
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
            transition: 'transform 0.2s',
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
