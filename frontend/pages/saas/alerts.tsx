import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';

export default function AlertsPage() {
  const { data: alerts = [] } = useSuspenseQuery(
    userClient().from('system.alerts').select('*').order('created_at', { ascending: false }),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <h1 className="text-2xl font-semibold">Alerts & Notifications</h1>

      {alerts.length === 0 ? (
        <EmptyState
          title="No alerts"
          description="System alerts and notifications will appear here"
        />
      ) : (
        <div className="space-y-3">
          {alerts.map((a: any) => (
            <div key={a.id} className={`border-l-4 p-4 rounded ${
              a.severity === 'critical' ? 'border-red-500 bg-red-50' :
              a.severity === 'warning' ? 'border-yellow-500 bg-yellow-50' :
              'border-blue-500 bg-blue-50'
            }`}>
              <h3 className="font-semibold">{a.title}</h3>
              <p className="text-sm mt-1">{a.message}</p>
              <p className="text-xs text-gray-500 mt-2">{new Date(a.created_at).toLocaleString()}</p>
            </div>
          ))}
        </div>
      )}
    </main>
  );
}
