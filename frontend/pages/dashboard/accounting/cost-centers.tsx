import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead, StatusPill } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function CostCenters() {
  return <AppShell><CostCentersApp /></AppShell>;
}

function CostCentersApp() {
  const [centers, setCenters] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const canEdit = useAccount()?.canEdit;
  const [q, setQ] = useState('');
  const [show, setShow] = useState<'active' | 'inactive' | 'all'>('all');

  const load = async () => {
    try {
      setCenters(await api.get('/api/accounting/cost-centers'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const { busy, run: once } = useSubmit();
  const setActive = (center: any, is_active: boolean): Promise<void> => once(async () => {
    try {
      await api.put(`/api/accounting/cost-centers/${center.id}`, { is_active });
      await load();
      toast.success(is_active ? 'Cost center active again' : 'Cost center deactivated', {
        detail: `${center.code} ${center.name}`,
        action: { label: 'Undo', onClick: () => { setActive(center, !is_active); } }
      });
    } catch (err: any) {
      setError(err.message);
    }
  });

  // Parent changes go through accounting.cc8060_set_parent, which refuses loops.
  const setParent = (center: any, parent_id: string): Promise<void> => once(async () => {
    try {
      await rpc('accounting', 'cc8060_set_parent', { p_center: center.id, p_parent: parent_id || null });
      await load();
      const parent = centers.find((c) => c.id === parent_id);
      toast.success('Cost center moved', { detail: parent ? `${center.code} now sits under ${parent.code}` : `${center.code} is now at the top` });
    } catch (err: any) {
      setError(err.message);
    }
  });
  const byId = new Map(centers.map((c) => [c.id, c]));
  const pathOf = (c: any): string => {
    const seen = new Set<string>();
    let label = c.code; let p = c.parent_id ? byId.get(c.parent_id) : null;
    while (p && !seen.has(p.id)) { seen.add(p.id); label = `${p.code} / ${label}`; p = p.parent_id ? byId.get(p.parent_id) : null; }
    return label;
  };

  const activeCount = centers.filter((c) => c.is_active).length;
  const shown = centers.filter((c) => (show === 'all' || (show === 'active') === !!c.is_active)
    && (!q || `${c.code} ${c.name}`.toLowerCase().includes(q.toLowerCase())));

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Cost centers" line="Tag invoices, bills, expenses and journal lines by branch or department. Put centers under each other to build a tree, then see profit for each under Cost center profit.">
        {canEdit && <button className="primary" onClick={() => setAdding(true)}>New cost center</button>}
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {loading ? <SkeletonTable rows={4} columns={4} /> : centers.length === 0 ? (
        <div className="card">
          <EmptyState icon="company" title="No cost centers yet" line="Add one for each branch or department you want to see profit for."
            action={canEdit ? { label: 'New cost center', onClick: () => setAdding(true) } : undefined} />
        </div>
      ) : (
        <div className="card table-wrap" aria-live="polite">
          {centers.length > 8 && (
            <div className={k.listBar}>
              <label className={k.search}><span className="sr-only">Search cost centers</span><input type="search" placeholder="Search code or name" value={q} onChange={(e) => setQ(e.target.value)} /></label>
              <Segmented label="Status" size="sm" value={show} onChange={setShow} options={[
                { value: 'all', label: `All (${centers.length})` }, { value: 'active', label: `Active (${activeCount})` }, { value: 'inactive', label: `Inactive (${centers.length - activeCount})` }]} />
            </div>
          )}
          {shown.length === 0 ? <EmptyState icon="search" title="No cost centers match" line="Try another search or status." action={{ label: 'Clear filters', onClick: () => { setQ(''); setShow('all'); } }} /> : (
          <table>
            <thead><tr><th>Code</th><th>Name</th><th>Sits under</th><th>Status</th><th /></tr></thead>
            <tbody>
              {shown.map((center) => (
                <tr key={center.id}>
                  <td>{center.code}</td>
                  <td className="wrap">{center.name}{center.parent_id && <div className="muted">{pathOf(center)}</div>}</td>
                  <td>
                    <label className="sr-only" htmlFor={`parent-${center.id}`}>Parent of {center.code}</label>
                    <select id={`parent-${center.id}`} value={center.parent_id || ''} disabled={busy || !canEdit} onChange={(e) => setParent(center, e.target.value)}>
                      <option value="">Top level</option>
                      {centers.filter((c) => c.id !== center.id).map((c) => <option key={c.id} value={c.id}>{c.code} {c.name}</option>)}
                    </select>
                  </td>
                  <td><StatusPill status={center.is_active ? 'active' : 'inactive'} /></td>
                  <td>
                    <div className="row-actions">
                      <button className="small" disabled={busy || !canEdit} onClick={() => setActive(center, !center.is_active)}>{center.is_active ? 'Deactivate' : 'Activate'}</button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
        </div>
      )}

      {adding && <CenterForm onClose={() => setAdding(false)} onSaved={load} />}
    </div>
  );
}

function CenterForm({ onClose, onSaved }: { onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ code: '', name: '' });
  const [error, setError] = useState('');

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await api.post('/api/accounting/cost-centers', form);
        await onSaved();
        toast.success('Cost center added', { detail: `${form.code} ${form.name} is ready to tag` });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="New cost center" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Code<input required value={form.code} onChange={(e) => setForm({ ...form, code: e.target.value })} /></label>
          <label>Name<input required value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
        </div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
