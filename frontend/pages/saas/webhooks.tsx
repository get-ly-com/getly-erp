import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function WebhooksPage() {
  const { data: webhooks = [] } = useSuspenseQuery(
    userClient().from('system.webhooks').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Webhooks</h1>
        <Link href="/saas/webhooks/new" className="btn btn-primary">Create webhook</Link>
      </div>

      {webhooks.length === 0 ? (
        <EmptyState
          title="No webhooks"
          description="Set up webhooks to integrate with external systems"
          action={{ label: 'Create webhook', href: '/saas/webhooks/new' }}
        />
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b">
                <th className="text-left py-3 px-4">Event</th>
                <th className="text-left py-3 px-4">URL</th>
                <th className="text-left py-3 px-4">Status</th>
                <th className="text-left py-3 px-4">Last</th>
              </tr>
            </thead>
            <tbody>
              {webhooks.map((w: any) => (
                <tr key={w.id} className="border-b hover:bg-gray-50">
                  <td className="py-3 px-4">{w.event_type}</td>
                  <td className="py-3 px-4 truncate">{w.url}</td>
                  <td className="py-3 px-4">{w.is_active ? 'Active' : 'Inactive'}</td>
                  <td className="py-3 px-4">{w.last_triggered_at ? new Date(w.last_triggered_at).toLocaleDateString() : 'Never'}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </main>
  );
}
