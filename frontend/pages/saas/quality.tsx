import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function QualityPage() {
  const { data: inspections = [] } = useSuspenseQuery(
    userClient().from('quality.inspections').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Quality Control</h1>
        <Link href="/saas/quality/new" className="btn btn-primary">New inspection</Link>
      </div>

      {inspections.length === 0 ? (
        <EmptyState
          title="No inspections"
          description="Track quality checks, defects, and compliance"
          action={{ label: 'New inspection', href: '/saas/quality/new' }}
        />
      ) : (
        <div className="grid gap-4">
          {inspections.map((i: any) => (
            <div key={i.id} className="border rounded-lg p-4">
              <div className="flex justify-between">
                <h3 className="font-semibold">{i.item_name}</h3>
                <span className="text-sm font-medium">{i.status}</span>
              </div>
              <p className="text-sm text-gray-600 mt-2">Defects: {i.defect_count || 0}</p>
            </div>
          ))}
        </div>
      )}
    </main>
  );
}
