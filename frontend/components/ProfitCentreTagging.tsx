import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

type CostCenter = { id: string; code: string; name: string };
type Coverage = { pl_total: number; pl_tagged: number; coverage_pct: number | null; untagged_lines: number; fillable_lines: number };
type Row = { id: string; name: string; code?: string; cost_center_id: string | null };
type Defaults = { customers: Row[]; vendors: Row[]; accounts: Row[] };
type Kind = 'customer' | 'vendor' | 'account';

const TABS: { kind: Kind; key: keyof Defaults; label: string }[] = [
  { kind: 'customer', key: 'customers', label: 'Customers' },
  { kind: 'vendor', key: 'vendors', label: 'Suppliers' },
  { kind: 'account', key: 'accounts', label: 'Accounts' },
];

/** Profit centre tagging: how much of the P&L carries a cost centre, defaults, and filling past entries. */
export default function ProfitCentreTagging({ from, to, costCenters, onChange }:
  { from: string; to: string; costCenters: CostCenter[]; onChange: () => void }) {
  const [coverage, setCoverage] = useState<Coverage | null>(null);
  const [defaults, setDefaults] = useState<Defaults | null>(null);
  const [tab, setTab] = useState<Kind>('customer');
  const [open, setOpen] = useState(false);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setCoverage(await rpc<Coverage>('accounting', 'pc_coverage', { p_from: from, p_to: to }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  const loadDefaults = async () => {
    try {
      setDefaults(await rpc<Defaults>('accounting', 'pc_defaults', {}));
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, [from, to]);
  useEffect(() => { if (open && !defaults) loadDefaults(); }, [open]);

  const setDefault = (kind: Kind, id: string, cc: string) => run(async () => {
    try {
      await rpc('accounting', 'pc_set_default', { p_kind: kind, p_id: id, p_cost_center: cc || null });
      await Promise.all([loadDefaults(), load()]);
    } catch (err: any) {
      setError(err.message);
    }
  });

  const fill = () => run(async () => {
    if (!coverage) return;
    if (!(await confirmDialog(`Tag ${coverage.fillable_lines} past journal ${coverage.fillable_lines === 1 ? 'line' : 'lines'} from ${from} to ${to} with their default cost centre? Amounts don't change, and a tag can't be removed afterwards.`))) return;
    try {
      const r = await rpc<Coverage & { filled: number }>('accounting', 'pc_fill', { p_from: from, p_to: to });
      setCoverage(r);
      toast.success(`${r.filled} ${r.filled === 1 ? 'line' : 'lines'} tagged`);
      onChange();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const rows = defaults ? defaults[TABS.find((t) => t.kind === tab)!.key] : [];
  const pct = coverage?.coverage_pct;

  return (
    <div className="card">
      <h2>Profit centre tagging</h2>
      <ErrorNotice message={error} onRetry={() => { load(); }} />
      {coverage && (
        <p>
          <strong>{pct === null || pct === undefined ? '—' : `${pct}%`}</strong> of income and expenses in this period carries a cost centre
          {' '}<span className="muted">({money(coverage.pl_tagged)} of {money(coverage.pl_total)}).</span>
          {coverage.untagged_lines > 0 && <> {coverage.untagged_lines} {coverage.untagged_lines === 1 ? 'line has' : 'lines have'} none, so {coverage.untagged_lines === 1 ? 'it shows' : 'they show'} as unallocated.</>}
        </p>
      )}
      <p className="muted">
        New entries are tagged automatically from the document's own cost centre, then the customer's or supplier's default, then the account's default. A cost centre picked by hand is never changed.
      </p>
      <div className="form-actions">
        <button type="button" className="ghost" onClick={() => setOpen(!open)} aria-expanded={open}>{open ? 'Hide defaults' : 'Set defaults'}</button>
        {coverage && coverage.fillable_lines > 0 && (
          <button type="button" className="primary" disabled={busy} onClick={fill}>Tag {coverage.fillable_lines} past {coverage.fillable_lines === 1 ? 'line' : 'lines'}</button>
        )}
      </div>

      {open && (
        <div className="stack">
          {costCenters.length === 0 && <p className="muted">Add cost centres first, then pick defaults here.</p>}
          <div role="tablist" className="form-actions">
            {TABS.map((t) => (
              <button key={t.kind} type="button" role="tab" aria-selected={tab === t.kind}
                className={tab === t.kind ? 'primary small' : 'ghost small'} onClick={() => setTab(t.kind)}>{t.label}</button>
            ))}
          </div>
          {!defaults ? <p className="muted">Loading…</p> : rows.length === 0 ? <p className="muted">Nothing here yet.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>{TABS.find((t) => t.kind === tab)!.label.slice(0, -1)}</th><th>Default cost centre</th></tr></thead>
                <tbody>
                  {rows.map((r) => (
                    <tr key={r.id}>
                      <td>{r.code ? `${r.code} ` : ''}{r.name}</td>
                      <td>
                        <select aria-label={`Default cost centre for ${r.name}`} value={r.cost_center_id || ''} disabled={busy}
                          onChange={(e) => setDefault(tab, r.id, e.target.value)}>
                          <option value="">None</option>
                          {costCenters.map((c) => <option key={c.id} value={c.id}>{c.code} {c.name}</option>)}
                        </select>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      )}
    </div>
  );
}
