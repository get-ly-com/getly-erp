import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function VehiclesPage() {
  const { data: vehicles = [] } = useSuspenseQuery(
    userClient().from('logistics.vehicles').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Fleet Management</h1>
        <Link href="/saas/vehicles/new" className="btn btn-primary">Add vehicle</Link>
      </div>

      {vehicles.length === 0 ? (
        <EmptyState
          title="No vehicles"
          description="Manage your fleet of vehicles for delivery and field service"
          action={{ label: 'Add vehicle', href: '/saas/vehicles/new' }}
        />
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b">
                <th className="text-left py-3 px-4">Make & Model</th>
                <th className="text-left py-3 px-4">License Plate</th>
                <th className="text-left py-3 px-4">Type</th>
                <th className="text-left py-3 px-4">Status</th>
              </tr>
            </thead>
            <tbody>
              {vehicles.map((v: any) => (
                <tr key={v.id} className="border-b hover:bg-gray-50">
                  <td className="py-3 px-4">{v.make} {v.model}</td>
                  <td className="py-3 px-4">{v.license_plate}</td>
                  <td className="py-3 px-4">{v.vehicle_type}</td>
                  <td className="py-3 px-4">{v.status}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </main>
  );
}
