import { EmptyState } from '@/components/EmptyState';
import { useSuspenseQuery } from '@supabase-cache-helpers/postgrest-swr';
import { userClient } from '@/lib/serverDb';
import Link from 'next/link';

export default function TrustsPage() {
  const { data: trusts = [] } = useSuspenseQuery(
    userClient().from('accounting.trusts').select('*'),
    { revalidateOnFocus: false }
  );

  return (
    <main className="space-y-6 p-6">
      <div className="flex items-center justify-between">
        <h1 className="text-2xl font-semibold">Trust Accounts</h1>
        <Link href="/saas/trusts/new" className="btn btn-primary">Create trust</Link>
      </div>

      {trusts.length === 0 ? (
        <EmptyState
          title="No trust accounts"
          description="Manage trust accounts and client funds"
          action={{ label: 'Create trust', href: '/saas/trusts/new' }}
        />
      ) : (
        <div className="grid gap-4">
          {trusts.map((t: any) => (
            <div key={t.id} className="border rounded-lg p-4">
              <h3 className="font-semibold">{t.trust_name}</h3>
              <p className="text-sm text-gray-600">Balance: {t.balance}</p>
              <p className="text-sm text-gray-600">Beneficiary: {t.beneficiary}</p>
            </div>
          ))}
        </div>
      )}
    </main>
  );
}
