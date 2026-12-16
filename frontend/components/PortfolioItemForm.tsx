import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export type PfItem = {
  id: string; title: string; description: string | null; status: string;
  project_id: string | null; bucket_id: string | null; gate_id: string | null;
  value_rating: number; fit_rating: number; urgency_rating: number; risk_rating: number; effort_rating: number;
  cost: number; hours_needed: number; start_month: string | null; end_month: string | null;
};
export type PfOption = { buckets: { id: string; name: string }[]; gates: { id: string; name: string; position: number }[] };

const RATINGS: { key: 'value_rating' | 'fit_rating' | 'urgency_rating' | 'risk_rating' | 'effort_rating'; label: string; hint: string }[] = [
  { key: 'value_rating', label: 'Value', hint: '5 = big payback or saving' },
  { key: 'fit_rating', label: 'Fit with our goals', hint: '5 = right at the heart of this year’s plan' },
  { key: 'urgency_rating', label: 'Urgency', hint: '5 = must start now' },
  { key: 'risk_rating', label: 'Risk', hint: '5 = very risky (lowers the score)' },
  { key: 'effort_rating', label: 'Effort', hint: '5 = very hard or long (lowers the score)' }
];
const STATUSES = [['proposed', 'Proposed'], ['approved', 'Approved'], ['running', 'Running'], ['paused', 'On hold'], ['done', 'Done'], ['dropped', 'Stopped']];
const month = (v: string | null | undefined) => (v ? v.slice(0, 7) : '');

export default function PortfolioItemForm({ item, options, onClose, onSaved }: {
  item: Partial<PfItem>; options: PfOption; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState({
    title: item.title || '', description: item.description || '', status: item.status || 'proposed',
    project_id: item.project_id || '', bucket_id: item.bucket_id || '', gate_id: item.gate_id || '',
    value_rating: item.value_rating ?? 3, fit_rating: item.fit_rating ?? 3, urgency_rating: item.urgency_rating ?? 3,
    risk_rating: item.risk_rating ?? 3, effort_rating: item.effort_rating ?? 3,
    cost: String(item.cost ?? ''), hours_needed: String(item.hours_needed ?? ''),
    start_month: month(item.start_month), end_month: month(item.end_month)
  });
  const [projects, setProjects] = useState<{ id: string; name: string }[]>([]);
  const { busy, run } = useSubmit();
  useEffect(() => {
    rows<{ id: string; name: string }>('projects', 'projects', (q) => q.select('id,name').order('name').limit(500)).then(setProjects).catch(() => undefined);
  }, []);
  const set = <K extends keyof typeof form>(k: K, v: (typeof form)[K]) => setForm((f) => ({ ...f, [k]: v }));

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!form.title.trim()) { toast.error('Give it a name'); return; }
    if (form.start_month && form.end_month && form.end_month < form.start_month) { toast.error('The end month is before the start month'); return; }
    run(async () => {
      try {
        await rpc('projects', 'pf_save_item', { p_item: {
          ...form, id: item.id || null,
          start_month: form.start_month ? `${form.start_month}-01` : '', end_month: form.end_month ? `${form.end_month}-01` : ''
        } });
        toast.success(item.id ? 'Saved' : 'Added to the portfolio');
        onSaved();
      } catch (err) { toast.error((err as Error).message); }
    });
  };
  const remove = () => run(async () => {
    if (!item.id || !window.confirm('Remove this from the portfolio? Its stage history goes too.')) return;
    try { await rpc('projects', 'pf_delete_item', { p_id: item.id }); toast.success('Removed'); onSaved(); }
    catch (err) { toast.error((err as Error).message); }
  });

  return (
    <Modal title={item.id ? `Edit ${item.title}` : 'Add to portfolio'} onClose={onClose} wide>
      <form onSubmit={save} className="stack">
        <label>Name<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
        <label>What is it and why<textarea maxLength={4000} value={form.description} onChange={(e) => set('description', e.target.value)} /></label>
        <div className="form-grid">
          <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}>{STATUSES.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select></label>
          <label>Linked project<select value={form.project_id} onChange={(e) => set('project_id', e.target.value)}><option value="">None yet</option>{projects.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
          <label>Bucket<select value={form.bucket_id} onChange={(e) => set('bucket_id', e.target.value)}><option value="">None</option>{options.buckets.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}</select></label>
          <label>Stage<select value={form.gate_id} onChange={(e) => set('gate_id', e.target.value)}><option value="">{item.id ? 'None' : 'First stage'}</option>{options.gates.map((g) => <option key={g.id} value={g.id}>{g.position}. {g.name}</option>)}</select></label>
          <label>Cost<input type="number" min={0} step="0.01" value={form.cost} onChange={(e) => set('cost', e.target.value)} /></label>
          <label>Team hours needed<input type="number" min={0} step="1" value={form.hours_needed} onChange={(e) => set('hours_needed', e.target.value)} /></label>
          <label>Start month<input type="month" value={form.start_month} onChange={(e) => set('start_month', e.target.value)} /></label>
          <label>End month<input type="month" value={form.end_month} onChange={(e) => set('end_month', e.target.value)} /></label>
        </div>
        <fieldset>
          <legend>Ratings, 1 to 5</legend>
          <div className="form-grid">
            {RATINGS.map((r) => (
              <label key={r.key}>{r.label}
                <select value={form[r.key]} onChange={(e) => set(r.key, Number(e.target.value))}>{[1, 2, 3, 4, 5].map((n) => <option key={n} value={n}>{n}</option>)}</select>
                <span className="muted small">{r.hint}</span>
              </label>
            ))}
          </div>
        </fieldset>
        <div className="form-actions">
          <button type="submit" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          {item.id && <button type="button" className="danger" disabled={busy} onClick={remove}>Remove</button>}
        </div>
      </form>
    </Modal>
  );
}
