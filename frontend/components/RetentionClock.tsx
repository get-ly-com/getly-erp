import NewTag from '@/components/NewTag';
import { useCallback, useEffect, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Record retention clock (migration 6150): the legal keep period per record type for the company's country, how many records
// are past it and how many reach it within 90 days. Read only: nothing is deleted or archived here. A country with no
// high-confidence rule shows "not set"; each company can set its own period. Owners, admins and accountants only; hidden
// for anyone else, or before 6150 is applied.

type Row = {
  key: string; label: string; years: number | null; source: 'country' | 'company' | 'none'; basis: string | null; note: string | null;
  country_years: number | null; records: number; oldest: string | null; in_use: number; past: number | null; soon: number | null;
};
type View = { country: string | null; country_name: string | null; country_known: boolean; rows: Row[]; past_total: number; soon_total: number };

export default function RetentionClock() {
  const [v, setV] = useState<View | null>(null);
  const [editing, setEditing] = useState<string | null>(null);
  const [years, setYears] = useState('');
  const [busy, setBusy] = useState(false);

  const load = useCallback(() => { rpc<View>('analytics', 'retention_clock').then(setV).catch(() => setV(null)); }, []);
  useEffect(load, [load]);
  if (!v) return null;

  const save = async (key: string, value: number | null) => {
    setBusy(true);
    try {
      setV(await rpc<View>('analytics', 'retention_set', { p_record_type: key, p_years: value, p_note: '' }));
      setEditing(null);
      toast.success(value == null ? 'Back to the country rule' : 'Keep period saved');
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    } finally { setBusy(false); }
  };

  return (
    <section id="retention" className="card stack" aria-label="Record retention clock">
      <div className="row" style={{ justifyContent: 'space-between' }}>
        <strong>Record retention clock</strong>
        <span className="muted small">{v.country_name || 'No country set'}</span>
      </div>
      <p className="muted small" style={{ margin: 0 }}>
        {v.past_total ? `${v.past_total} records are past their minimum keep period` : 'No records are past their minimum keep period'}
        {v.soon_total ? `, ${v.soon_total} more reach it within 90 days.` : '.'} Nothing is deleted from here. Invoices, bills and payroll count from the end
        of their year; HR files and contracts from the day they ended.
      </p>
      <div style={{ overflowX: 'auto' }}>
        <table>
          <thead><tr><th>Record</th><th>Keep for</th><th>Records</th><th>Oldest</th><th>Past period</th><th>Within 90 days</th></tr></thead>
          <tbody>
            {v.rows.map((r) => (
              <tr key={r.key}>
                <td>{r.label}{r.in_use > 0 && <div className="muted small">{r.in_use} still in use</div>}</td>
                <td className="wrap">
                  {editing === r.key ? (
                    <span className="row">
                      <input type="number" min={1} max={100} value={years} onChange={(e) => setYears(e.target.value)} style={{ width: 70 }} aria-label={`Years to keep ${r.label}`} />
                      <button disabled={busy || !Number(years)} onClick={() => save(r.key, Number(years))}>Save</button>
                      <button disabled={busy} onClick={() => setEditing(null)}>Cancel</button>
                    </span>
                  ) : (
                    <>
                      {r.years == null ? <span><NewTag /><span className="muted">Not set</span></span> : <strong>{r.years} years</strong>}
                      {r.source === 'company' && <span className="muted small"> (your setting{r.country_years ? `, country rule ${r.country_years}` : ''})</span>}
                      {r.basis && <div className="muted small">{r.basis}</div>}
                      <div className="small">
                        <button className="link" onClick={() => { setEditing(r.key); setYears(String(r.years ?? '')); }}>{r.years == null ? 'Set period' : 'Change'}</button>
                        {r.source === 'company' && <> · <button className="link" disabled={busy} onClick={() => save(r.key, null)}>Use country rule</button></>}
                      </div>
                    </>
                  )}
                </td>
                <td>{r.records.toLocaleString()}</td>
                <td>{r.oldest ? formatDate(r.oldest) : '-'}</td>
                <td>{r.past == null ? '-' : r.past.toLocaleString()}</td>
                <td>{r.soon == null ? '-' : r.soon.toLocaleString()}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {!v.country_known && <p className="muted small" style={{ margin: 0 }}>ErpJoy has no confirmed record-keeping rules for this country yet. Set the periods your accountant gives you.</p>}
    </section>
  );
}
