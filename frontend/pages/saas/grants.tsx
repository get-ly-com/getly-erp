import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function GrantsPage() {
  const { data: grants = [] } = useSuspenseQuery(
    userClient().from('accounting.grants').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Grants & Funding</h1>
        <Link href="/saas/grants/new" className="btn btn-primary">Record grant</Link>
      </div>

      {grants.length === 0 ? (
        <EmptyState
          title="No grants"
          description="Track grants, subsidies, and funding programs"
          action={{ label: 'Record grant', href: '/saas/grants/new' }}
        />
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b">
                <th className="text-left py-3 px-4">Grant Name</th>
                <th className="text-left py-3 px-4">Amount</th>
                <th className="text-left py-3 px-4">Status</th>
              </tr>
            </thead>
            <tbody>
              {grants.map((g: any) => (
                <tr key={g.id} className="border-b hover:bg-gray-50">
                  <td className="py-3 px-4">{g.name}</td>
                  <td className="py-3 px-4">{g.amount}</td>
                  <td className="py-3 px-4">{g.status}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </main>
  );
}
