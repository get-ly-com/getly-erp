import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function TicketsPage() {
  const { data: tickets = [] } = useSuspenseQuery(
    userClient().from('helpdesk.support_tickets').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Support Tickets</h1>
        <Link href="/saas/tickets/new" className="btn btn-primary">Create ticket</Link>
      </div>

      {tickets.length === 0 ? (
        <EmptyState
          title="No tickets"
          description="Customer support tickets and inquiries"
          action={{ label: 'Create ticket', href: '/saas/tickets/new' }}
        />
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b">
                <th className="text-left py-3 px-4">Ticket #</th>
                <th className="text-left py-3 px-4">Subject</th>
                <th className="text-left py-3 px-4">Priority</th>
                <th className="text-left py-3 px-4">Status</th>
              </tr>
            </thead>
            <tbody>
              {tickets.map((t: any) => (
                <tr key={t.id} className="border-b hover:bg-gray-50">
                  <td className="py-3 px-4">{t.ticket_number}</td>
                  <td className="py-3 px-4">{t.subject}</td>
                  <td className="py-3 px-4">{t.priority}</td>
                  <td className="py-3 px-4">{t.status}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </main>
  );
}
