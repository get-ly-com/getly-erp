import { useCallback, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { CompanyHit, EarlyMember, featuresApi } from '@/lib/platformFeatures';
import { Section, errorText } from '@/components/admin/AdminKit';
import CompanyPicker from './CompanyPicker';


// Companies that get new features first. Features released to "early access" or "a share" reach all of them.
export default function EarlyAccessPanel() {
  const [rows, setRows] = useState<EarlyMember[] | null>(null);
  const [error, setError] = useState('');
  const [company, setCompany] = useState<CompanyHit | null>(null);
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => {
    setError('');
    return featuresApi.earlyMembers().then(setRows).catch((err) => setError(errorText(err)));
  }, []);
  useEffect(() => { load(); }, [load]);

  const set = async (tenant: string, name: string, member: boolean) => {
    if (!member && !(await confirmDialog(`Remove ${name} from early access? Early features switch off for them straight away.`))) return;
    setBusy(true);
    setError('');
    try {
      await featuresApi.setEarlyMember(tenant, member, member ? note.trim() || null : null);
      toast.success(member ? `${name} added to early access` : `${name} removed from early access`);
      setCompany(null);
      setNote('');
      await load();
    } catch (err) {
      setError(errorText(err));
    } finally {
      setBusy(false);
    }
  };

  if (error && !rows) return <ErrorNotice message={error} onRetry={load} />;
  if (!rows) return <SkeletonTable rows={3} />;
  return (
    <div className="card stack">
      <ErrorNotice message={error} onRetry={load} />
      <Section title="Early access group" line={`${rows.length} ${rows.length === 1 ? 'company' : 'companies'}. These companies get new features first. Add one that asked.`}>
        {rows.length === 0 ? (
          <EmptyState compact icon="people" title="No companies in early access yet" line="Add a company below and it shows here." />
        ) : (
          <div className="table-wrap">
            <table className="table">
              <thead><tr><th scope="col">Company</th><th scope="col">Joined</th><th scope="col">How</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {rows.map((m) => (
                  <tr key={m.tenant_id}>
                    <td><strong>{m.company}</strong>{m.note && <div className="muted small">{m.note}</div>}</td>
                    <td className="small">{new Date(m.joined_at).toLocaleDateString()}</td>
                    <td className="small">{m.added_by === 'company' ? 'Joined themselves' : 'Added by ErpJoy'}</td>
                    <td><button type="button" className="small ghost" disabled={busy} onClick={() => set(m.tenant_id, m.company, false)}>Remove</button></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        <div className="stack" style={{ gap: 6, maxWidth: 520 }}>
          <CompanyPicker id="early-company" label="Add a company" value={company} onPick={setCompany} />
          {company && (
            <>
              <label htmlFor="early-note">Note <span className="muted">(optional)</span>
                <input id="early-note" maxLength={300} value={note} placeholder="Like: asked on the onboarding call" onChange={(e) => setNote(e.target.value)} />
              </label>
              <div><button type="button" className="small primary" disabled={busy} onClick={() => set(company.tenant_id, company.company, true)}>Add {company.company}</button></div>
            </>
          )}
        </div>
      </Section>
    </div>
  );
}
