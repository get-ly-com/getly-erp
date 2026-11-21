import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function EquipmentPage() {
  const { data: equipment = [] } = useSuspenseQuery(
    userClient().from('logistics.equipment').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Equipment</h1>
        <Link href="/saas/equipment/new" className="btn btn-primary">Register equipment</Link>
      </div>

      {equipment.length === 0 ? (
        <EmptyState
          title="No equipment"
          description="Track tools, machinery, and equipment assets"
          action={{ label: 'Register equipment', href: '/saas/equipment/new' }}
        />
      ) : (
        <div className="grid gap-4 md:grid-cols-2">
          {equipment.map((e: any) => (
            <div key={e.id} className="border rounded-lg p-4">
              <h3 className="font-semibold">{e.name}</h3>
              <p className="text-sm text-gray-600">Serial: {e.serial_number}</p>
              <p className="text-sm text-gray-600">Status: {e.status}</p>
            </div>
          ))}
        </div>
      )}
    </main>
  );
}
