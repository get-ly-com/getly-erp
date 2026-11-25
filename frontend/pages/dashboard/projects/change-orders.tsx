import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import ps from '@/styles/projects.module.css';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function ChangeOrders() {
  return <AppShell><ChangeOrdersApp /></AppShell>;
}

const REASONS: Record<string, string> = {
  client_request: 'Client request', design_change: 'Design change', site_condition: 'Site condition',
  omission: 'Omission in scope', regulatory: 'Regulatory', other: 'Other'
};
const num = (value: any) => Number(value || 0);
const code = (n: number) => `CO-${String(n).padStart(3, '0')}`;

function ChangeOrdersApp() {
  const router = useRouter();
  const [projects, setProjects] = useState<any[] | null>(null);
  const [projectId, setProjectId] = useState('');
  const [data, setData] = useState<any>(null);
  const [editing, setEditing] = useState<any>(null);
  const [deciding, setDeciding] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const loadProjects = () => {
    rpc('projects', 'construction_projects').then((list: any[]) => {
      setProjects(list);
      const wanted = typeof router.query.project === 'string' ? router.query.project : '';
      setProjectId(list.find((p) => p.id === wanted)?.id || list[0]?.id || '');
    }).catch((err) => setError(err.message));
  };
  useEffect(loadProjects, [router.query.project]);
  const pickProject = (id: string) => {
    setProjectId(id);
    router.replace({ pathname: router.pathname, query: { project: id } }, undefined, { shallow: true });
  };

  const load = async (id = projectId) => {
    if (!id) return;
    try {
      setData(await rpc('projects', 'change_orders_list', { p_project: id }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { setData(null); load(projectId); }, [projectId]);

  const submit = (row: any) => run(async () => {
    try {
      await rpc('projects', 'submit_change_order', { p_id: row.id });
      toast.success(`${code(row.number)} marked as sent to the client`);
      await load();
    } catch (err: any) { toast.error(err.message); }
  });
  const remove = (row: any) => run(async () => {
    if (!(await confirmDialog(`Delete ${code(row.number)}?`))) return;
    try {
      await rpc('projects', 'delete_change_order', { p_id: row.id });
      toast.success('Change order deleted');
      await load();
    } catch (err: any) { toast.error(err.message); }
  });

  const orders: any[] = data?.orders || [];
  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Change orders</h1>
          <p className="muted">Price variations, record the client&apos;s approval, and approved changes join the contract and become billable.</p>
        </div>
        {projects && projects.length > 0 && (
          <select value={projectId} onChange={(e) => pickProject(e.target.value)} aria-label="Project" style={{ minWidth: 0, maxWidth: '100%' }}>
            {projects.map((p) => <option key={p.id} value={p.id}>{p.number} {p.name}</option>)}
          </select>
        )}
      </div>
      <ErrorNotice message={error} onRetry={() => (projects ? load() : loadProjects())} />

      {projects && projects.length === 0 ? (
        <div className="card"><EmptyState icon="projects" title="No projects yet" line="Create a project first, then raise its change orders here." action={{ label: 'New project', href: '/dashboard/projects?new=1' }} /></div>
      ) : !data ? (error ? null : <SkeletonTable rows={4} columns={6} />) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted">Approved variations</span><strong>{money(data.approved_amount)}</strong></div>
            <div className="card"><span className="muted">Awaiting the client</span><strong>{money(data.pending_amount)}</strong></div>
            <div className="card"><span className="muted">Time extension granted</span><strong>{num(data.approved_days)} days</strong></div>
          </div>
          <div className={ps.toolbar}>
            <span className="muted">Approved changes are added to the bill of quantities under Variations, so you claim them with the next <Link href={`/dashboard/projects/contracts?project=${projectId}`}>progress claim</Link>.</span>
            {data.can_edit && <button type="button" className="primary" style={{ marginLeft: 'auto' }} onClick={() => setEditing({ reason: 'client_request', amount: '', cost: '', days: 0 })}>New change order</button>}
          </div>
          {orders.length === 0 ? (
            <div className="card"><EmptyState icon="projects" title="No change orders" line="Raise one when the client asks for extra work or the site throws up a surprise."
              action={data.can_edit ? { label: 'New change order', onClick: () => setEditing({ reason: 'client_request', amount: '', cost: '', days: 0 }) } : undefined} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>No.</th><th>Change</th><th>Reason</th><th className="num">Price</th>{data.can_see_cost && <th className="num">Cost</th>}<th className="num">Days</th><th>Status</th><th /></tr></thead>
                <tbody>
                  {orders.map((row) => (
                    <tr key={row.id}>
                      <td>{code(row.number)}</td>
                      <td><b>{row.title}</b>{row.description && <div className="muted small">{row.description}</div>}
                        {row.status === 'approved' && <div className="muted small">Approved by {row.client_name} on {formatDate(row.decided_at)}</div>}
                        {row.status === 'rejected' && row.decision_note && <div className="muted small">Rejected: {row.decision_note}</div>}</td>
                      <td>{REASONS[row.reason] || row.reason}</td>
                      <td className="num">{money(row.amount)}</td>
                      {data.can_see_cost && <td className="num">{money(row.cost)}</td>}
                      <td className="num">{row.days}</td>
                      <td><span className={`badge ${row.status === 'approved' ? 'good' : row.status === 'rejected' ? 'bad' : row.status === 'submitted' ? 'warn' : ''}`}>{row.status === 'submitted' ? 'With client' : row.status}</span></td>
                      <td style={{ whiteSpace: 'nowrap' }}>
                        {data.can_edit && ['draft', 'submitted'].includes(row.status) && <button type="button" onClick={() => setEditing(row)}>Edit</button>}
                        {data.can_edit && row.status === 'draft' && <button type="button" disabled={busy} onClick={() => submit(row)}>Sent to client</button>}
                        {data.can_decide && ['draft', 'submitted'].includes(row.status) && <button type="button" className="primary" onClick={() => setDeciding(row)}>Record decision</button>}
                        {data.can_edit && ['draft', 'rejected'].includes(row.status) && <button type="button" disabled={busy} onClick={() => remove(row)}>Delete</button>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
      {editing && <ChangeOrderForm projectId={projectId} row={editing} canSeeCost={data?.can_see_cost} onClose={() => setEditing(null)} onSaved={load} />}
      {deciding && <DecisionForm row={deciding} onClose={() => setDeciding(null)} onSaved={load} />}
    </div>
  );
}

function ChangeOrderForm({ projectId, row, canSeeCost, onClose, onSaved }: { projectId: string; row: any; canSeeCost: boolean; onClose: () => void; onSaved: () => Promise<void> }) {
  const [form, setForm] = useState({ title: row.title || '', reason: row.reason || 'client_request', description: row.description || '', amount: String(row.amount ?? ''), cost: String(row.cost ?? ''), days: String(row.days ?? 0) });
  const { busy, run } = useSubmit();
  const set = (key: string) => (e: any) => setForm({ ...form, [key]: e.target.value });
  const margin = num(form.amount) - num(form.cost);
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('projects', 'save_change_order', {
          p_project: projectId, p_id: row.id || null, p_title: form.title, p_reason: form.reason, p_description: form.description,
          p_amount: num(form.amount), p_cost: num(form.cost), p_days: Math.round(num(form.days))
        });
        toast.success('Change order saved');
        await onSaved();
        onClose();
      } catch (err: any) { toast.error(err.message); }
    });
  };
  return (
    <Modal title={row.id ? `Edit ${code(row.number)}` : 'New change order'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <label>Title<input value={form.title} onChange={set('title')} required maxLength={200} placeholder="Upgrade to underfloor heating, ground floor" /></label>
        <div className="form-grid">
          <label>Reason<select value={form.reason} onChange={set('reason')}>{Object.entries(REASONS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Price to client<input type="number" step="0.01" value={form.amount} onChange={set('amount')} required /></label>
          {canSeeCost && <label>Our cost<input type="number" step="0.01" min="0" value={form.cost} onChange={set('cost')} /></label>}
          <label>Time extension (days)<input type="number" step="1" value={form.days} onChange={set('days')} /></label>
        </div>
        <label>Scope of the change<textarea rows={4} value={form.description} onChange={set('description')} maxLength={5000} /></label>
        {canSeeCost && num(form.amount) > 0 && <p className="muted small">Margin {money(margin)} ({Math.round((margin / num(form.amount)) * 100)}%)</p>}
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function DecisionForm({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => Promise<void> }) {
  const [client, setClient] = useState('');
  const [note, setNote] = useState('');
  const { busy, run } = useSubmit();
  const decide = (approve: boolean) => run(async () => {
    try {
      await rpc('projects', 'decide_change_order', { p_id: row.id, p_approve: approve, p_client_name: client, p_note: note });
      toast.success(approve ? `${code(row.number)} approved and added to the contract` : `${code(row.number)} rejected`);
      await onSaved();
      onClose();
    } catch (err: any) { toast.error(err.message); }
  });
  return (
    <Modal title={`Client decision, ${code(row.number)}`} onClose={onClose}>
      <div className="stack">
        <p><b>{row.title}</b>, {money(row.amount)}{row.days ? `, ${row.days} days` : ''}</p>
        <label>Approved or rejected by<input value={client} onChange={(e) => setClient(e.target.value)} maxLength={200} placeholder="Name and company" /></label>
        <label>Note<textarea rows={3} value={note} onChange={(e) => setNote(e.target.value)} maxLength={2000} placeholder="Signed CO form received 18 Nov" /></label>
        <p className="muted small">Approving adds the price to the contract and the bill of quantities, raises the budget by the cost and moves the end date.</p>
        <div style={{ display: 'flex', gap: 8, justifyContent: 'flex-end' }}>
          <button type="button" onClick={onClose}>Cancel</button>
          <button type="button" disabled={busy} onClick={() => decide(false)}>Rejected</button>
          <button type="button" className="primary" disabled={busy || !client.trim()} onClick={() => decide(true)}>Approved</button>
        </div>
      </div>
    </Modal>
  );
}
