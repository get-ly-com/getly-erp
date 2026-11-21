import { PageNotFound } from '@/components/PageNotFound';
import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function HelpdeskPage() {
  const { data: tickets = [] } = useSuspenseQuery(
    userClient().from('helpdesk.tickets').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Helpdesk</h1>
        <Link href="/saas/helpdesk/new" className="btn btn-primary">Create ticket</Link>
      </div>

      {tickets.length === 0 ? (
        <EmptyState
          title="No tickets yet"
          description="Track customer support requests and internal issues"
          action={{ label: 'Create ticket', href: '/saas/helpdesk/new' }}
        />
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b">
                <th className="text-left py-3 px-4">ID</th>
                <th className="text-left py-3 px-4">Subject</th>
                <th className="text-left py-3 px-4">Status</th>
                <th className="text-left py-3 px-4">Priority</th>
                <th className="text-left py-3 px-4">Assigned</th>
              </tr>
            </thead>
            <tbody>
              {tickets.map((t: any) => (
                <tr key={t.id} className="border-b hover:bg-gray-50">
                  <td className="py-3 px-4">{t.id}</td>
                  <td className="py-3 px-4">{t.subject}</td>
                  <td className="py-3 px-4">{t.status}</td>
                  <td className="py-3 px-4">{t.priority}</td>
                  <td className="py-3 px-4">{t.assigned_to}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </main>
  );
}
