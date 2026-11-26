import Link from 'next/link';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import { toast } from '@/components/Toast';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { api } from '@/lib/api';
import ErrorNotice from '@/components/ErrorNotice';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/crm.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

const REASONS: Record<string, string> = { email: 'Same email', phone: 'Same phone', name: 'Same name' };

export default function Duplicates() {
  return <AppShell><DuplicatesApp /></AppShell>;
}

function DuplicatesApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState('');

  const load = async () => {
    try {
      setData(await api.get('/api/crm/duplicates'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const merge = async (kind: string, group: any, keep: any) => {
    const others = group.rows.filter((row: any) => row.id !== keep.id);
    if (!(await confirmDialog(`Keep ${keep.name} and merge ${others.map((row: any) => row.name).join(', ')} into it? This can't be undone.`))) return;
    setBusy(keep.id);
    try {
      for (const other of others) {
        await api.post(`/api/crm/${kind}/${keep.id}/merge`, { drop_id: other.id });
      }
      toast.success(`Merged into ${keep.name}`, { detail: `${others.length} ${others.length === 1 ? 'record' : 'records'} combined. Their timelines moved across.` });
    } catch (err: any) {
      toast.error('Could not merge', { detail: err.message });
    }
    await load().catch(() => null);
    setBusy('');
  };

  const empty = data && !data.contacts.length && !data.leads.length && !data.leads_in_contacts.length;

  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <div>
          <h1>Duplicates</h1>
          <p className="muted">People who look like they're in here twice. Keep the best one and merge the rest into it.</p>
        </div>
      </div>
      <ErrorNotice message={error} onRetry={load} />
      {data && !empty && (
        <div className="stats">
          <Stat label="Contact groups to merge" value={data.contacts.length} tone={data.contacts.length ? 'warn' : 'good'} />
          <Stat label="Lead groups to merge" value={data.leads.length} tone={data.leads.length ? 'warn' : 'good'} />
          <Stat label="Leads already contacts" value={data.leads_in_contacts.length} note={data.leads_in_contacts.length ? 'Convert them to tidy up' : 'None'} />
        </div>
      )}
      <p className="sr-only" role="status" aria-live="polite">{busy ? 'Merging…' : ''}</p>
      {!data && !error && <SkeletonTable rows={4} columns={4} />}
      {empty && (
        <div className="card">
          <EmptyState tone="done" icon="inbox" title="No duplicates" line="Every contact and lead is here once. Nice and tidy."
            action={{ label: 'See contacts', href: '/dashboard/crm/contacts' }} />
        </div>
      )}

      {data && data.contacts.length > 0 && <Groups title="Contacts" kind="contacts" path="contact" groups={data.contacts} merge={merge} busy={busy} />}
      {data && data.leads.length > 0 && <Groups title="Leads" kind="leads" path="lead" groups={data.leads} merge={merge} busy={busy} />}

      {data && data.leads_in_contacts.length > 0 && (
        <div className="card table-wrap">
          <h2>Leads that are already contacts</h2>
          <p className="muted">Open the lead and convert it to add it to the contact.</p>
          <table>
            <thead><tr><th>Lead</th><th className={styles.hideSm}>Email or phone</th><th>Contact</th></tr></thead>
            <tbody>
              {data.leads_in_contacts.map((row: any) => (
                <tr key={`${row.id}-${row.contact_id}`}>
                  <td className="wrap"><Link href={`/dashboard/crm/lead/${row.id}`}>{row.name}</Link></td>
                  <td className={styles.hideSm}>{row.email || row.phone}</td>
                  <td className="wrap"><Link href={`/dashboard/crm/contact/${row.contact_id}`}>{row.contact_name}</Link></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

function Groups({ title, kind, path, groups, merge, busy }: { title: string; kind: string; path: string; groups: any[]; merge: (kind: string, group: any, keep: any) => void; busy: string }) {
  return (
    <div className="card table-wrap">
      <h2>{title} <span className="count-pill">{groups.length}</span></h2>
      {groups.map((group) => (
        <table key={group.rows.map((row: any) => row.id).join()} className="duplicate-group">
          <thead><tr><th colSpan={4}>{REASONS[group.reason]}</th></tr></thead>
          <tbody>
            {group.rows.map((row: any) => (
              <tr key={row.id}>
                <td className="wrap"><Link href={`/dashboard/crm/${path}/${row.id}`}>{row.name}</Link></td>
                <td>{row.email || '—'}</td>
                <td className={styles.hideSm}>{row.company_name || row.phone || '—'}</td>
                <td><div className="row-actions"><button disabled={Boolean(busy)} aria-busy={busy === row.id || undefined} aria-label={`Keep ${row.name} and merge the others into it`} onClick={() => merge(kind, group, row)}>{busy === row.id ? 'Merging…' : 'Keep this one'}</button></div></td>
              </tr>
            ))}
          </tbody>
        </table>
      ))}
    </div>
  );
}
