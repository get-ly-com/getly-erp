import { useRouter } from 'next/router';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import ListingForm from '@/components/property/ListingForm';
import PropertyNav from '@/components/property/kit';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';

export default function NewListingPage() {
  return (
    <AppShell>
      <NewListing />
    </AppShell>
  );
}

function NewListing() {
  const router = useRouter();
  const { data, error, reload } = useRpc<any>('crm', 'property_listings_overview');
  return (
    <div className="stack">
      <PageHead
        title="New listing"
        line="Only the name is needed to save a draft. Add the rest whenever you have it."
      />
      <PropertyNav />
      {data ? (
        <ListingForm
          options={data}
          onCancel={() => router.push('/dashboard/property/listings')}
          onSaved={(id) => {
            toast.success('Draft saved');
            router.push(`/dashboard/property/listings/${id}`);
          }}
        />
      ) : error ? (
        <ErrorNotice title="The form didn’t load" message={error} onRetry={reload} />
      ) : (
        <SkeletonTable rows={6} columns={3} />
      )}
    </div>
  );
}
