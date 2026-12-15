import NewTag from '@/components/NewTag';
import { FormEvent, useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { compactMoney } from '@/lib/format';
import { formatDate } from '@/lib/api';
import { toast } from '@/components/Toast';

// VAT registration threshold watch (migration 6450): for a company that is not registered for VAT / GST, the last 12 months of
// sales against the country's registration limit, and the date the limit is passed at the recent pace. Owners, admins and
// accountants only; for anyone else, before 6450 is applied, for a registered company, or where the country has no VAT, nothing is drawn.

type Cross = { on?: string; months_away?: number; already?: boolean } | null;
type Watch = {
  registered: boolean; currency: string; status?: 'not_set' | 'over' | 'close' | 'watch' | 'clear' | 'no_sales' | 'no_vat';
  sentence?: string; tax_name?: string; country?: string; threshold_source?: 'pack' | 'override' | 'none'; threshold_reason?: string | null;
  rule_text?: string | null; mandatory?: number | null; voluntary?: number | null; sales_12m?: number; pct_mandatory?: number | null;
  pct_voluntary?: number | null; headroom?: number | null; monthly_pace?: number; trend_pct?: number | null;
  cross_mandatory?: Cross; cross_voluntary?: Cross; months?: { month_end: string; sales: number }[];
};

export default function VatThresholdWatch({ tenant }: { tenant?: string }) {
  const [w, setW] = useState<Watch | null>(null);
  const [editing, setEditing] = useState(false);
  const [mand, setMand] = useState('');
  const [vol, setVol] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  useEffect(() => {
    let live = true;
    setW(null);
    rpc<Watch>('analytics', 'vat_threshold').then((d) => live && setW(d)).catch(() => live && setW(null));
    return () => { live = false; };
  }, [tenant]);

  if (!w || w.registered || w.status === 'no_vat' || !w.status) return null;
  const m = (v: number | null | undefined) => compactMoney(Number(v) || 0, w.currency);
  const pct = Math.min(100, Math.round(w.pct_mandatory ?? 0));
  const hot = w.status === 'over' || w.status === 'close';
  const notSet = w.status === 'not_set';
  const peak = Math.max(1, ...(w.months ?? []).map((x) => x.sales));

  const startEdit = () => {
    setMand(w.threshold_source === 'override' && w.mandatory ? String(w.mandatory) : '');
    setVol(w.threshold_source === 'override' && w.voluntary ? String(w.voluntary) : '');
    setError('');
    setEditing(true);
  };

  const save = async (event: FormEvent, clear = false) => {
    event.preventDefault();
    setBusy(true);
    setError('');
    try {
      const next = await rpc<Watch>('analytics', 'vat_threshold_set', {
        p_mandatory: clear || !mand ? null : Number(mand), p_voluntary: clear || !vol ? null : Number(vol)
      });
      setW(next);
      setEditing(false);
      toast.success(clear ? 'Back to the country pack limit' : 'Registration limit saved');
    } catch (err: any) {
      setError(err.message || 'Could not save the limit');
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className="card stack" id="vat-threshold" aria-label="VAT registration threshold watch">
      <span><NewTag /><span className="muted">{w.tax_name || 'VAT'} registration limit</span></span>
      {!notSet && w.mandatory != null && (
        <>
          <strong style={{ fontSize: 28, color: hot ? 'var(--danger, #b42318)' : undefined }}>
            {w.status === 'over' ? 'Over the limit' : w.cross_mandatory?.on ? formatDate(w.cross_mandatory.on) : `${pct}% used`}
          </strong>
          <span className="muted" style={{ margin: 0 }}>
            {w.status === 'over' ? 'Sales of the last 12 months are above the limit'
              : w.cross_mandatory?.on ? 'Limit passed around (at the recent pace)' : 'Not reached in the next 3 years at the recent pace'}
          </span>
          <div role="progressbar" aria-valuemin={0} aria-valuemax={100} aria-valuenow={pct} aria-label="Share of the registration limit used"
            style={{ height: 8, borderRadius: 4, background: 'var(--border, #e4e7ec)', overflow: 'hidden' }}>
            <div style={{ width: `${pct}%`, height: '100%', background: hot ? 'var(--warn, #b54708)' : 'var(--ok, #067647)' }} />
          </div>
        </>
      )}
      <p style={{ margin: 0 }}>{w.sentence}</p>
      {!notSet && w.mandatory != null && (
        <p className="muted" style={{ margin: 0 }}>
          Sales, last 12 months {m(w.sales_12m)} of {m(w.mandatory)} ({pct}%)
          {w.headroom != null && w.headroom > 0 ? ` · ${m(w.headroom)} left` : ''}
          {w.voluntary != null ? ` · Voluntary limit ${m(w.voluntary)} (${Math.round(w.pct_voluntary ?? 0)}%)` : ''}
        </p>
      )}
      {!notSet && (w.months?.length ?? 0) > 0 && (
        <div role="img" aria-label="Sales in each of the last 12 months" style={{ display: 'flex', alignItems: 'flex-end', gap: 3, height: 40 }}>
          {w.months!.map((x) => (
            <div key={x.month_end} title={`${formatDate(x.month_end)}: ${m(x.sales)}`}
              style={{ flex: 1, height: `${Math.max(4, Math.round((100 * Math.max(0, x.sales)) / peak))}%`, background: 'var(--accent, #2e5bff)', opacity: 0.7, borderRadius: 2 }} />
          ))}
        </div>
      )}
      <p className="muted" style={{ margin: 0 }}>
        {w.threshold_source === 'override' ? 'Limit entered by you' : w.threshold_source === 'pack' ? `Limit from the verified ${w.country ?? ''} country pack${w.rule_text ? `: ${w.rule_text}` : ''}` : ''}
        {w.trend_pct != null ? ` · Last 3 months ${w.trend_pct >= 0 ? 'up' : 'down'} ${Math.abs(w.trend_pct)}% on the 3 before` : ''}
      </p>
      {!editing && <button type="button" onClick={startEdit}>{notSet ? 'Enter the limit' : 'Change the limit'}</button>}
      {editing && (
        <form onSubmit={(e) => save(e)} className="stack">
          <div className="form-grid">
            <label>Compulsory limit ({w.currency})<input type="number" min="1" step="any" value={mand} onChange={(e) => setMand(e.target.value)} /></label>
            <label>Voluntary limit, if any ({w.currency})<input type="number" min="1" step="any" value={vol} onChange={(e) => setVol(e.target.value)} /></label>
          </div>
          {error && <p role="alert" style={{ color: 'var(--danger, #b42318)', margin: 0 }}>{error}</p>}
          <div className="form-actions">
            <button className="primary" disabled={busy || (!mand && !vol)}>Save</button>
            {w.threshold_source === 'override' && <button type="button" disabled={busy} onClick={(e) => save(e, true)}>Use the country pack</button>}
            <button type="button" onClick={() => setEditing(false)}>Cancel</button>
          </div>
        </form>
      )}
    </section>
  );
}
