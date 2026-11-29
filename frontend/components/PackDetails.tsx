import type { CountryPack, IndustryPack } from '@/lib/packs';
import { pct } from '@/lib/packs';

export function StatusBadge({ status, by }: { status: string; by?: string | null }) {
  return status === 'verified'
    ? <span className="badge active">{by && !/^claude-/.test(by) ? `Verified by ${by}` : 'Checked against official sources'}</span>
    : <span className="badge pending">Starter — verify with your accountant</span>;
}

// What a country pack holds, in plain words
export function CountryDetails({ pack, full = false }: { pack: CountryPack; full?: boolean }) {
  const rates = (pack.taxes || []).flatMap((t) => t.rates.map((r) => ({ tax: t.name, ...r })));
  return (
    <div className="stack">
      <div className="card">
        <h3>Basics</h3>
        <p>Currency <strong>{pack.locale?.currency || 'Not known'}</strong>
          {pack.locale?.fiscal_year_start ? <> · Financial year starts {pack.locale.fiscal_year_start}</> : null}
          {pack.locale?.date_format ? <> · Dates {pack.locale.date_format}</> : null}</p>
        <p>Accounting rules: <strong>{pack.gaap?.framework || 'Not known'}</strong>
          {pack.gaap?.local_book_needed ? ' — a separate local book will be opened next to your main (IFRS) books.' : ''}</p>
        {pack.corporate_tax && <p>Corporate tax: {pct(pack.corporate_tax.rate)}{pack.corporate_tax.note ? <span className="muted"> — {pack.corporate_tax.note}</span> : null}</p>}
        {pack.einvoicing?.mandate && <p>E-invoicing: {pack.einvoicing.mandate}{pack.einvoicing.system ? ` (${pack.einvoicing.system})` : ''}{pack.einvoicing.from ? ` from ${pack.einvoicing.from}` : ''}</p>}
      </div>
      <div className="card table-wrap">
        <h3>Sales tax rates</h3>
        {rates.length === 0 ? <p className="muted">No national rates. {(pack.taxes || []).map((t) => t.name).join(', ')}</p> : (
          <table>
            <thead><tr><th>Tax</th><th>Category</th><th className="num">Rate</th><th>From</th></tr></thead>
            <tbody>{rates.map((r, i) => <tr key={i}><td>{r.tax}</td><td>{r.category}</td><td className="num">{pct(r.rate)}</td><td>{r.from || ''}</td></tr>)}</tbody>
          </table>
        )}
      </div>
      {(pack.withholding || []).length > 0 && (
        <div className="card table-wrap">
          <h3>Withholding tax</h3>
          <table>
            <thead><tr><th>Payment</th><th className="num">Rate</th><th>Note</th></tr></thead>
            <tbody>{pack.withholding!.map((w, i) => <tr key={i}><td>{w.service}</td><td className="num">{pct(w.rate)}</td><td className="muted">{w.note || ''}</td></tr>)}</tbody>
          </table>
        </div>
      )}
      {(pack.holidays || []).length > 0 && (
        <div className="card">
          <h3>Public holidays</h3>
          <p>{pack.holidays!.map((h) => `${h.date} ${h.name}`).join(' · ')}</p>
        </div>
      )}
      {full && (pack.coa || []).length > 0 && (
        <div className="card table-wrap">
          <h3>Local chart of accounts</h3>
          <p className="muted">Your chart of accounts stays the same. These local accounts map onto it for local reporting.</p>
          <table>
            <thead><tr><th>Local code</th><th>Name</th><th>Type</th><th>Maps to</th></tr></thead>
            <tbody>{pack.coa!.map((a) => <tr key={a.code + a.name}><td>{a.code}</td><td>{a.name}</td><td>{a.type}</td><td>{a.ifrs_code}</td></tr>)}</tbody>
          </table>
        </div>
      )}
      {full && pack.payroll && (
        <div className="card">
          <h3>Payroll</h3>
          {(pack.payroll.social_security || []).map((s) => <p key={s.name}>{s.name}: employer {pct(s.employer_pct)}, employee {pct(s.employee_pct)}</p>)}
          {pack.payroll.end_of_service && <p>End of service: {pack.payroll.end_of_service}</p>}
          {pack.payroll.income_tax && <p>Income tax: {pack.payroll.income_tax}</p>}
        </div>
      )}
      {(pack.verify_notes || []).length > 0 && (
        <div className="card">
          <h3>Check these with your accountant</h3>
          <ul>{pack.verify_notes!.map((n, i) => <li key={i}>{n}</li>)}</ul>
        </div>
      )}
      {full && (pack.sources || []).length > 0 && (
        <div className="card">
          <h3>Sources</h3>
          <ul>{pack.sources!.map((s, i) => {
            // Older packs list plain links; newer ones add the date each source was checked
            const url = typeof s === 'string' ? s : s?.url;
            if (!url) return null;
            const checked = typeof s === 'string' ? null : s.checked;
            return <li key={`${url}-${i}`}><a href={url} target="_blank" rel="noreferrer">{url}</a>{checked ? <span className="muted"> · checked {checked}</span> : null}</li>;
          })}</ul>
        </div>
      )}
    </div>
  );
}

export function IndustryDetails({ pack }: { pack: IndustryPack }) {
  return (
    <div className="stack">
      <div className="card">
        <h3>Apps switched on</h3>
        <p>{(pack.modules || []).join(', ') || 'None'}</p>
      </div>
      {(pack.accounts || []).length > 0 && (
        <div className="card table-wrap">
          <h3>Extra accounts</h3>
          <table>
            <thead><tr><th>Code</th><th>Name</th><th>Type</th></tr></thead>
            <tbody>{pack.accounts!.map((a) => <tr key={a.code}><td>{a.code}</td><td>{a.name}</td><td>{a.type}</td></tr>)}</tbody>
          </table>
        </div>
      )}
      {(pack.items || []).length > 0 && (
        <div className="card"><h3>Starter items</h3><p>{pack.items!.map((i) => i.name).join(', ')}</p></div>
      )}
      {pack.vocabulary && (
        <div className="card"><h3>Your words</h3><p>GET-LY will say <strong>{pack.vocabulary.customers}</strong>, <strong>{pack.vocabulary.items}</strong> and <strong>{pack.vocabulary.order}</strong> where it fits.</p></div>
      )}
      {(pack.roles || []).length > 0 && (
        <div className="card"><h3>Typical roles</h3><p>{pack.roles!.join(', ')}</p></div>
      )}
      {(pack.workflow_links || []).length > 0 ? (
        <div className="card"><h3>Go-live checklist</h3><ol>{pack.workflow_links!.map((w) => <li key={w.title}><a href={w.href}>{w.title}</a></li>)}</ol></div>
      ) : (pack.workflows || []).length > 0 && (
        <div className="card"><h3>Go-live checklist</h3><ul>{pack.workflows!.map((w) => <li key={w}>{w}</li>)}</ul></div>
      )}
      {(pack.coming || []).length > 0 && (
        <div className="card"><h3>Not in GET-LY yet</h3><p className="muted">Your industry often needs these. We&rsquo;re building them; everything else works today.</p><ul>{pack.coming!.map((c) => <li key={c}>{c}</li>)}</ul></div>
      )}
      {(pack.kpis || []).length > 0 && (
        <div className="card"><h3>Numbers to watch</h3><ul>{pack.kpis!.map((k) => <li key={k}>{k}</li>)}</ul></div>
      )}
    </div>
  );
}
