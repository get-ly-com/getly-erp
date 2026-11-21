import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function LogisticsPage() {
  const { data: shipments = [] } = useSuspenseQuery(
    userClient().from('logistics.shipments').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Logistics</h1>
        <Link href="/saas/logistics/new" className="btn btn-primary">New shipment</Link>
      </div>

      {shipments.length === 0 ? (
        <EmptyState
          title="No shipments"
          description="Track shipments, routes, and deliveries"
          action={{ label: 'New shipment', href: '/saas/logistics/new' }}
        />
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b">
                <th className="text-left py-3 px-4">Tracking</th>
                <th className="text-left py-3 px-4">From</th>
                <th className="text-left py-3 px-4">To</th>
                <th className="text-left py-3 px-4">Status</th>
              </tr>
            </thead>
            <tbody>
              {shipments.map((s: any) => (
                <tr key={s.id} className="border-b hover:bg-gray-50">
                  <td className="py-3 px-4">{s.tracking_id}</td>
                  <td className="py-3 px-4">{s.origin_location}</td>
                  <td className="py-3 px-4">{s.destination_location}</td>
                  <td className="py-3 px-4">{s.status}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </main>
  );
}
