const fs = require('fs');
const path = require('path');

const modules = [
  { file: 'alerts.tsx', title: 'Alerts & Notifications', desc: 'System alerts and notifications' },
  { file: 'billing.tsx', title: 'Billing', desc: 'Manage billing and invoices' },
  { file: 'clinic.tsx', title: 'Clinic', desc: 'Manage clinic appointments' },
  { file: 'dispatch.tsx', title: 'Dispatch', desc: 'Assign and track field jobs' },
  { file: 'equipment.tsx', title: 'Equipment', desc: 'Track equipment and assets' },
  { file: 'grants.tsx', title: 'Grants', desc: 'Track grants and funding' },
  { file: 'healthcare.tsx', title: 'Healthcare', desc: 'Patient records and data' },
  { file: 'knowledge.tsx', title: 'Knowledge Base', desc: 'Create knowledge articles' },
  { file: 'logistics.tsx', title: 'Logistics', desc: 'Track shipments and routes' },
  { file: 'quality.tsx', title: 'Quality Control', desc: 'Quality checks and inspections' },
  { file: 'routing.tsx', title: 'Route Planning', desc: 'Optimize delivery routes' },
  { file: 'tickets.tsx', title: 'Support Tickets', desc: 'Customer support tickets' },
  { file: 'trusts.tsx', title: 'Trust Accounts', desc: 'Manage trust accounts' },
  { file: 'vehicles.tsx', title: 'Fleet Management', desc: 'Manage your vehicle fleet' },
  { file: 'webhooks.tsx', title: 'Webhooks', desc: 'Integration webhooks' }
];

modules.forEach(m => {
  const content = `export default function ${m.file.replace('.tsx', '').charAt(0).toUpperCase() + m.file.replace('.tsx', '').slice(1)}Page() {
  return (
    <main className="space-y-6 p-6">
      <h1 className="text-2xl font-semibold">${m.title}</h1>
      <div className="bg-blue-50 border border-blue-200 rounded-lg p-8 text-center">
        <p className="text-blue-700">${m.desc}</p>
      </div>
    </main>
  );
}
`;
  
  const filepath = path.join(__dirname, '..', 'frontend', 'pages', 'saas', m.file);
  fs.writeFileSync(filepath, content, 'utf8');
  console.log(`✓ Fixed ${m.file}`);
});
