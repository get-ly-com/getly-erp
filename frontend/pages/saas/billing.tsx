import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function BillingPage() {
  const { data: bills = [] } = useSuspenseQuery(
    userClient().from('billing.bills').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Billing Management</h1>
        <Link href="/saas/billing/new" className="btn btn-primary">Create bill</Link>
      </div>

      {bills.length === 0 ? (
        <EmptyState
          title="No bills"
          description="Manage customer and vendor billing"
          action={{ label: 'Create bill', href: '/saas/billing/new' }}
        />
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b">
                <th className="text-left py-3 px-4">Bill #</th>
                <th className="text-left py-3 px-4">Customer</th>
                <th className="text-left py-3 px-4">Amount</th>
                <th className="text-left py-3 px-4">Status</th>
              </tr>
            </thead>
            <tbody>
              {bills.map((b: any) => (
                <tr key={b.id} className="border-b hover:bg-gray-50">
                  <td className="py-3 px-4">{b.bill_number}</td>
                  <td className="py-3 px-4">{b.customer_name}</td>
                  <td className="py-3 px-4">{b.amount}</td>
                  <td className="py-3 px-4">{b.status}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </main>
  );
}
