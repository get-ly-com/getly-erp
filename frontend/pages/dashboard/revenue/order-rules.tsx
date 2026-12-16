import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import RevenueNav from '@/components/RevenueNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { cur, errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';

// Order rules (8200): "when an order looks like this, then do that". They shape the Order desk's work-first list.
// revenue.od8200_rules / od8200_save_rule / od8200_delete_rule. Owners and admins can change them.

type Rule = { id: string; name: string; position: number; active: boolean; channel: string | null; min_total: number | null;
  max_total: number | null; customer: string | null; min_days_waiting: number | null; action: 'priority' | 'hold' | 'route';
  points: number; route_to: string | null; note: string | null };

const BLANK = { id: '', name: '', position: '100', active: true, channel: '', min_total: '', max_total: '', min_days_waiting: '',
  action: 'priority', points: '10', route_to: '', note: '' };
type Form = typeof BLANK;

const describe = (r: Rule) => {
  const when: string[] = [];
  if (r.channel) when.push(`it comes from ${r.channel}`);
  if (r.min_total != null) when.push(`it is worth at least ${cur(r.min_total)}`);
  if (r.max_total != null) when.push(`it is worth at most ${cur(r.max_total)}`);
  if (r.customer) when.push(`the customer is ${r.customer}`);
  if (r.min_days_waiting != null) when.push(`it has waited ${r.min_days_waiting}+ days`);
  const then = r.action === 'priority' ? `${r.points >= 0 ? 'add' : 'take off'} ${Math.abs(r.points)} points`
    : r.action === 'hold' ? 'hold it for a check' : `send it to ${r.route_to}`;
  return `When ${when.length ? when.join(' and ') : 'any order is open'}, ${then}.`;
};

export default function OrderRules() {
  return <AppShell><RulesApp /></AppShell>;
}

function RulesApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [rules, setRules] = useState<Rule[] | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<Form | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setRules(await rpc<Rule[]>('revenue', 'od8200_rules')); setError(''); } catch (err) { setError(errorText(err)); }
  };
  useEffect(() => { load(); }, []);

  const set = (patch: Partial<Form>) => setForm((f) => (f ? { ...f, ...patch } : f));
  const edit = (r: Rule) => setForm({
    id: r.id, name: r.name, position: String(r.position), active: r.active, channel: r.channel || '',
    min_total: r.min_total == null ? '' : String(r.min_total), max_total: r.max_total == null ? '' : String(r.max_total),
    min_days_waiting: r.min_days_waiting == null ? '' : String(r.min_days_waiting), action: r.action,
    points: String(r.points), route_to: r.route_to || '', note: r.note || ''
  });

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!form) return;
    run(async () => {
      try {
        const { id, ...data } = form;
        await rpc('revenue', 'od8200_save_rule', { p_id: id || null, p_data: data });
        toast.success(id ? 'Rule saved' : 'Rule added');
        setForm(null);
        await load();
      } catch (err) { setError(errorText(err)); }
    });
  };

  const remove = async (r: Rule) => {
    if (!(await confirmDialog(`Delete the rule "${r.name}"? Orders will no longer be scored by it.`))) return;
    run(async () => {
      try { await rpc('revenue', 'od8200_delete_rule', { p_id: r.id }); toast.success('Rule deleted'); await load(); }
      catch (err) { setError(errorText(err)); }
    });
  };

  return (
    <div className="stack">
      <PageHead title="Order rules" line="Tell the order desk what matters to you: which orders go first, which need a check, and where each kind goes.">
        {canEdit && !form && <button type="button" className="primary" onClick={() => setForm({ ...BLANK })}>Add a rule</button>}
      </PageHead>
      <RevenueNav />
      {error && <ErrorNotice message={error} onRetry={load} />}

      {form && (
        <form className="card stack" onSubmit={save}>
          <h2>{form.id ? 'Change rule' : 'New rule'}</h2>
          <div className="report-filters">
            <label>Name<input required maxLength={80} value={form.name} onChange={(e) => set({ name: e.target.value })} /></label>
            <label>Order in the list<input type="number" value={form.position} onChange={(e) => set({ position: e.target.value })} /></label>
            <label><input type="checkbox" checked={form.active} onChange={(e) => set({ active: e.target.checked })} /> Switched on</label>
          </div>
          <p className="small"><strong>When an order...</strong> (leave blank for any)</p>
          <div className="report-filters">
            <label>Comes from channel<input maxLength={80} placeholder="e.g. Online shop, Amazon, Sales order" value={form.channel} onChange={(e) => set({ channel: e.target.value })} /></label>
            <label>Worth at least<input type="number" min="0" step="any" value={form.min_total} onChange={(e) => set({ min_total: e.target.value })} /></label>
            <label>Worth at most<input type="number" min="0" step="any" value={form.max_total} onChange={(e) => set({ max_total: e.target.value })} /></label>
            <label>Has waited at least (days)<input type="number" min="0" value={form.min_days_waiting} onChange={(e) => set({ min_days_waiting: e.target.value })} /></label>
          </div>
          <p className="small"><strong>Then...</strong></p>
          <div className="report-filters">
            <label>Do this
              <select value={form.action} onChange={(e) => set({ action: e.target.value })}>
                <option value="priority">Move it up or down the list</option>
                <option value="hold">Hold it for a check</option>
                <option value="route">Send it to a warehouse or team</option>
              </select>
            </label>
            {form.action === 'priority' && <label>Points (-50 to 50)<input type="number" min="-50" max="50" value={form.points} onChange={(e) => set({ points: e.target.value })} /></label>}
            {form.action === 'route' && <label>Send to<input required maxLength={80} value={form.route_to} onChange={(e) => set({ route_to: e.target.value })} /></label>}
            <label>Note<input maxLength={300} value={form.note} onChange={(e) => set({ note: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="submit" className="primary" disabled={busy}>Save rule</button>
            <button type="button" className="ghost" onClick={() => setForm(null)}>Cancel</button>
          </div>
        </form>
      )}

      {!rules && !error ? <SkeletonTable rows={4} columns={3} /> : rules && rules.length === 0 ? (
        <EmptyState icon="inbox" title="No order rules yet" line="Without rules, orders are sorted by how long they have waited, their size and whether they are paid." />
      ) : rules && (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>#</th><th>Rule</th><th>What it does</th><th>On</th>{canEdit && <th />}</tr></thead>
            <tbody>
              {rules.map((r) => (
                <tr key={r.id}>
                  <td>{r.position}</td><td>{r.name}{r.note && <div className="muted small">{r.note}</div>}</td>
                  <td>{describe(r)}</td><td>{r.active ? 'Yes' : 'No'}</td>
                  {canEdit && (
                    <td>
                      <button type="button" className="small ghost" onClick={() => edit(r)}>Change</button>
                      <button type="button" className="small ghost" disabled={busy} onClick={() => remove(r)}>Delete</button>
                    </td>
                  )}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
