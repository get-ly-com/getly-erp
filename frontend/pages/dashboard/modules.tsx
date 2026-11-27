export default function ModulesPage() {
  const modules = [
    { name: 'Analytics & Insights', path: '/dashboard/analytics', icon: '📊' },
    { name: 'Team Management', path: '/dashboard/team', icon: '👥' },
    { name: 'Inventory Management', path: '/dashboard/inventory', icon: '📦' },
    { name: 'Finance & Accounting', path: '/dashboard/finance', icon: '💰' },
    { name: 'Projects & Tasks', path: '/dashboard/projects', icon: '✅' },
    { name: 'Subscription Management', path: '/dashboard/subscriptions', icon: '🔄' },
    { name: 'Tax Management', path: '/dashboard/tax', icon: '📋' },
    { name: 'Learning Center', path: '/dashboard/learning', icon: '📚' },
    { name: 'HR Management', path: '/dashboard/hr', icon: '👔' },
    { name: 'Chat & Collaboration', path: '/dashboard/chat', icon: '💬' },
    { name: 'Help & Support', path: '/dashboard/support', icon: '🆘' },
    { name: 'Settings', path: '/dashboard/settings', icon: '⚙️' },
  ];

  return (
    <div style={{ padding: '40px', fontFamily: 'system-ui', maxWidth: '1200px', margin: '0 auto' }}>
      <h1>📊 Available Modules</h1>
      <div style={{
        display: 'grid',
        gridTemplateColumns: 'repeat(auto-fit, minmax(250px, 1fr))',
        gap: '20px',
        marginTop: '30px'
      }}>
        {modules.map((module, i) => (
          <a
            key={i}
            href={module.path}
            style={{
              display: 'block',
              padding: '20px',
              border: '1px solid #e5e7eb',
              borderRadius: '8px',
              textDecoration: 'none',
              color: '#333',
              transition: 'all 0.2s',
              cursor: 'pointer'
            }}
            onMouseOver={(e) => {
              e.currentTarget.style.borderColor = '#667eea';
              e.currentTarget.style.boxShadow = '0 4px 12px rgba(102, 126, 234, 0.1)';
            }}
            onMouseOut={(e) => {
              e.currentTarget.style.borderColor = '#e5e7eb';
              e.currentTarget.style.boxShadow = 'none';
            }}
          >
            <div style={{ fontSize: '28px', marginBottom: '10px' }}>{module.icon}</div>
            <div style={{ fontWeight: 'bold', fontSize: '16px' }}>{module.name}</div>
          </a>
        ))}
      </div>
      <div style={{ marginTop: '40px', padding: '20px', background: '#f0f9ff', borderRadius: '8px', borderLeft: '4px solid #0ea5e9' }}>
        <div style={{ fontWeight: 'bold', color: '#0369a1', marginBottom: '10px' }}>📌 All 97+ Modules Available</div>
        <p style={{ margin: 0, fontSize: '14px', color: '#666' }}>
          Access any module by navigating to /dashboard/[module-name].
          All 16 Godmode systems and 97+ modules are fully operational.
        </p>
      </div>
    </div>
  );
}
