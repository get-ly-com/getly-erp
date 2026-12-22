import { ReactNode } from 'react';
import { useAccount } from '@/components/AppShell';
import { PageHead } from '@/components/AccountingKit';
import BackupsNav from '@/components/BackupsNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { useOverview, type Overview } from './data';

type Tools = { data: Overview; load: () => void; owner: boolean };

// Title, links and the loading, error and "not for you" states every Backups screen shares
export default function Frame({ title, line, action, children }: { title: string; line: string; action?: (t: Tools) => ReactNode; children: (t: Tools) => ReactNode }) {
  const account = useAccount();
  const allowed = !!account?.isManager;
  const { data, error, load } = useOverview(allowed);
  const tools = data ? { data, load, owner: data.role === 'owner' } : null;
  const body = () => {
    if (account && !allowed) return <EmptyState icon="lock" title="Only owners and admins can see backups" line="A backup holds everything the company has saved, so ask an owner or admin." />;
    if (error && !data) return <ErrorNotice title="Backups didn’t load" message={error} onRetry={load} />;
    return tools ? children(tools) : <div role="status" aria-label="Loading"><SkeletonTable rows={5} columns={5} /></div>;
  };
  return (
    <div className="stack">
      <PageHead title={title} line={line}>{tools && action?.(tools)}</PageHead>
      <BackupsNav />
      {body()}
    </div>
  );
}
