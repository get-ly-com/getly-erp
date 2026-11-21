import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function DispatchPage() {
  const { data: jobs = [] } = useSuspenseQuery(
    userClient().from('logistics.dispatch_jobs').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Dispatch</h1>
        <Link href="/saas/dispatch/new" className="btn btn-primary">Create job</Link>
      </div>

      {jobs.length === 0 ? (
        <EmptyState
          title="No jobs"
          description="Assign and track field service jobs"
          action={{ label: 'Create job', href: '/saas/dispatch/new' }}
        />
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b">
                <th className="text-left py-3 px-4">Job ID</th>
                <th className="text-left py-3 px-4">Technician</th>
                <th className="text-left py-3 px-4">Location</th>
                <th className="text-left py-3 px-4">Status</th>
              </tr>
            </thead>
            <tbody>
              {jobs.map((j: any) => (
                <tr key={j.id} className="border-b hover:bg-gray-50">
                  <td className="py-3 px-4">{j.job_id}</td>
                  <td className="py-3 px-4">{j.assigned_technician}</td>
                  <td className="py-3 px-4">{j.location}</td>
                  <td className="py-3 px-4">{j.status}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </main>
  );
}
