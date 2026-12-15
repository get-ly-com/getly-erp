import Link from 'next/link';
import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { Card, GovPage, Loading, Pill, Stat, confirmDelete, day, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Audit plan (migration 8360): a yearly, risk-ranked list of areas to audit, scored by plain rules with the reasons shown.

export default function AuditPlan() {
  return <AppShell><AuditPlanApp /></AppShell>;
}

type Item = {
  id: string; area: string; owner_name: string; impact: number; likelihood: number; last_audited_on: string | null; big_change: boolean;
  open_issues: number; quarter: number | null; status: string; audit_id: string | null; notes: string;
  score: number; priority: 'high' | 'medium' | 'low'; suggested_quarter: number; why: string[];
};
type Plan = { year: number; can_edit: boolean; items: Item[]; years: number[] };
type Audits = { audits: { id: string; title: string; status: string }[] };

const TITLE = 'Audit plan';
const LINE = 'Which areas to audit this year and when. Each area gets a score from how much harm a problem would do, how likely one is, and how long since anyone looked.';
const PRIORITY = { high: { label: 'High', tone: 'bad' }, medium: { label: 'Medium', tone: 'warn' }, low: { label: 'Low', tone: 'muted' } } as const;
const STATUS: Record<string, string> = { planned: 'Planned', in_progress: 'Under way', done: 'Done', dropped: 'Dropped' };

function AuditPlanApp() {
  const thisYear = new Date().getFullYear();
  const [year, setYear] = useState(thisYear);
  const { data, error, reload } = useRpc<Plan>('am_plan', { p_year: year }, [year]);
  const audits = useRpc<Audits>('audits');
  const [editing, setEditing] = useState<Item | 'new' | null>(null);
  const [why, setWhy] = useState<Item | null>(null);
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const years = Array.from(new Set([thisYear - 1, thisYear, thisYear + 1, ...data.years])).sort();
  const high = data.items.filter((i) => i.priority === 'high' && i.status !== 'dropped');
  const done = data.items.filter((i) => i.status === 'done').length;
  const live = data.items.filter((i) => i.status !== 'dropped').length;
  const auditName = (id: string | null) => audits.data?.audits.find((a) => a.id === id)?.title;

  const remove = async (item: Item) => {
    if (!(await confirmDelete(`“${item.area}” from the plan`))) return;
    try { await rpc('grc', 'am_plan_delete', { p_id: item.id }); toast.success('Removed from the plan'); await reload(); }
    catch (err: any) { toast.error('Could not remove it', { detail: err.message }); }
  };

  return (
    <GovPage title={TITLE} line={LINE} actions={data.can_edit ? <button className="primary" onClick={() => setEditing('new')}>Add an area</button> : undefined}>
      <div className="row" style={{ gap: 12 }}>
        <label>Year{' '}
          <select value={year} onChange={(e) => setYear(Number(e.target.value))}>{years.map((y) => <option key={y} value={y}>{y}</option>)}</select>
        </label>
      </div>
      <div className="stats">
        <Stat label="Areas in the plan" value={live} />
        <Stat label="High priority" value={high.length} tone={high.length ? 'warn' : 'good'} note={high[0]?.area || 'None'} />
        <Stat label="Done" value={`${done} of ${live}`} tone={live > 0 && done === live ? 'good' : undefined} />
      </div>
      {data.items.length === 0 ? (
        <EmptyState title={`No plan for ${year} yet`} line="Add the areas you might audit: buying, payroll, cash, stock, system access. The score tells you where to start."
          action={data.can_edit ? <button className="primary" onClick={() => setEditing('new')}>Add an area</button> : undefined} />
      ) : (
        <Card title={`Plan for ${year}`} aside="Highest score first">
          <div className="table-wrap"><table>
            <thead><tr><th>Area</th><th>Score</th><th>Quarter</th><th>Last audited</th><th>Status</th><th>Audit</th><th /></tr></thead>
            <tbody>{data.items.map((i) => (
              <tr key={i.id}>
                <td><strong>{i.area}</strong>{i.owner_name && <div className="muted small">{i.owner_name}</div>}</td>
                <td><Pill tone={PRIORITY[i.priority].tone}>{PRIORITY[i.priority].label} · {i.score}</Pill>{' '}
                  <button type="button" className="ghost small" onClick={() => setWhy(i)}>Why?</button></td>
                <td>Q{i.quarter ?? i.suggested_quarter}{i.quarter == null && <span className="muted small"> (suggested)</span>}</td>
                <td>{i.last_audited_on ? day(i.last_audited_on) : <span className="muted">Never</span>}</td>
                <td>{STATUS[i.status] || i.status}</td>
                <td>{i.audit_id ? <Link href={`/dashboard/governance/audits?id=${i.audit_id}`}>{auditName(i.audit_id) || 'Open'}</Link> : <span className="muted">-</span>}</td>
                <td className="row" style={{ gap: 6 }}>
                  {data.can_edit && <button type="button" className="ghost small" onClick={() => setEditing(i)}>Edit</button>}
                  {data.can_edit && <button type="button" className="ghost small" onClick={() => remove(i)}>Remove</button>}
                </td>
              </tr>))}</tbody>
          </table></div>
        </Card>
      )}
      {why && (
        <Modal title={`Why ${why.area} scores ${why.score}`} onClose={() => setWhy(null)}>
          <ul>{why.why.map((w) => <li key={w}>{w}</li>)}</ul>
          <p className="muted small">High is 20 or more, medium 12 to 19, low under 12. High areas are suggested for the first quarter, low ones for the last.</p>
          <div className="row"><button type="button" onClick={() => setWhy(null)}>Close</button></div>
        </Modal>
      )}
      {editing && (
        <ItemForm year={year} item={editing === 'new' ? null : editing} audits={audits.data?.audits || []}
          onClose={() => setEditing(null)} onSaved={async () => { setEditing(null); await reload(); }} />
      )}
    </GovPage>
  );
}

function ItemForm({ year, item, audits, onClose, onSaved }: {
  year: number; item: Item | null; audits: Audits['audits']; onClose: () => void; onSaved: () => void;
}) {
  const { busy, run } = useSubmit();
  const [f, setF] = useState({
    area: item?.area || '', owner: item?.owner_name || '', impact: item?.impact ?? 3, likelihood: item?.likelihood ?? 3,
    last: item?.last_audited_on || '', change: item?.big_change || false, issues: item?.open_issues ?? 0,
    quarter: item?.quarter ? String(item.quarter) : '', status: item?.status || 'planned', audit: item?.audit_id || '', notes: item?.notes || ''
  });
  const set = (patch: Partial<typeof f>) => setF((old) => ({ ...old, ...patch }));

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'am_plan_save', {
          p_id: item?.id || null, p_year: year, p_area: f.area, p_owner_name: f.owner, p_impact: f.impact, p_likelihood: f.likelihood,
          p_last_audited_on: f.last || null, p_big_change: f.change, p_open_issues: f.issues, p_quarter: f.quarter ? Number(f.quarter) : null,
          p_status: f.status, p_audit_id: f.audit || null, p_notes: f.notes
        });
        toast.success(item ? 'Saved' : 'Added to the plan');
        onSaved();
      } catch (err: any) { toast.error('Could not save it', { detail: err.message }); }
    });
  };

  const scale = (v: number, on: (n: number) => void, low: string, high: string) => (
    <select value={v} onChange={(e) => on(Number(e.target.value))}>
      {[1, 2, 3, 4, 5].map((n) => <option key={n} value={n}>{n}{n === 1 ? ` (${low})` : n === 5 ? ` (${high})` : ''}</option>)}
    </select>
  );

  return (
    <Modal title={item ? `Edit ${item.area}` : 'Add an area to the plan'} onClose={onClose}>
      <form className="stack" onSubmit={submit}>
        <label>Area<input required maxLength={200} value={f.area} onChange={(e) => set({ area: e.target.value })} placeholder="e.g. Paying suppliers" /></label>
        <label>Who looks after it<input value={f.owner} onChange={(e) => set({ owner: e.target.value })} /></label>
        <div className="row" style={{ gap: 12 }}>
          <label>How much harm a problem would do{scale(f.impact, (n) => set({ impact: n }), 'little', 'a lot')}</label>
          <label>How likely a problem is{scale(f.likelihood, (n) => set({ likelihood: n }), 'unlikely', 'very likely')}</label>
        </div>
        <div className="row" style={{ gap: 12 }}>
          <label>Last audited<input type="date" value={f.last} onChange={(e) => set({ last: e.target.value })} /></label>
          <label>Open issues from earlier audits<input type="number" min={0} max={999} value={f.issues} onChange={(e) => set({ issues: Math.max(0, Number(e.target.value) || 0) })} /></label>
        </div>
        <label className="row" style={{ gap: 8 }}><input type="checkbox" checked={f.change} onChange={(e) => set({ change: e.target.checked })} />Big change this year (new system, new team or new way of working)</label>
        <div className="row" style={{ gap: 12 }}>
          <label>Quarter<select value={f.quarter} onChange={(e) => set({ quarter: e.target.value })}>
            <option value="">Use the suggestion</option>{[1, 2, 3, 4].map((q) => <option key={q} value={q}>Q{q}</option>)}</select></label>
          <label>Status<select value={f.status} onChange={(e) => set({ status: e.target.value })}>
            {Object.entries(STATUS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
        </div>
        <label>Tied to audit<select value={f.audit} onChange={(e) => set({ audit: e.target.value })}>
          <option value="">Not started yet</option>{audits.map((a) => <option key={a.id} value={a.id}>{a.title}</option>)}</select></label>
        <label>Notes<textarea rows={3} value={f.notes} onChange={(e) => set({ notes: e.target.value })} /></label>
        <div className="row" style={{ gap: 8 }}>
          <button className="primary" type="submit" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
