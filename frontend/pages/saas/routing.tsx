import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function RoutingPage() {
  const { data: routes = [] } = useSuspenseQuery(
    userClient().from('logistics.routes').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Route Planning</h1>
        <Link href="/saas/routing/new" className="btn btn-primary">Create route</Link>
      </div>

      {routes.length === 0 ? (
        <EmptyState
          title="No routes"
          description="Optimize delivery and service routes"
          action={{ label: 'Create route', href: '/saas/routing/new' }}
        />
      ) : (
        <div className="grid gap-4">
          {routes.map((r: any) => (
            <div key={r.id} className="border rounded-lg p-4">
              <h3 className="font-semibold">{r.route_name}</h3>
              <p className="text-sm text-gray-600">Stops: {r.stop_count}</p>
              <p className="text-sm text-gray-600">Distance: {r.distance_km}km</p>
            </div>
          ))}
        </div>
      )}
    </main>
  );
}
