import { useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { Tabs, useAccountingData, useAction } from '@/components/IndustryKit';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { downloadCsv } from '@/lib/csv';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { confirmDialog } from '@/components/ConfirmDialog';

// Reinsurance treaties with bordereaux, and broker and agent commission statements.
export default function Reinsurance() {
  return <AppShell><ReinsuranceApp /></AppShell>;
}

const KIND: Record<string, string> = { quota_share: 'Quota share', surplus: 'Surplus', xol: 'Excess of loss' };
const monthStart = () => `${today().slice(0, 7)}-01`;

function ReinsuranceApp() {
  const { data, error, reload } = useAccountingData<any>('reinsurance_overview');
  const { busy, act } = useAction(reload);
  const [tab, setTab] = useState<'treaties' | 'commissions'>('treaties');
  const [treaty, setTreaty] = useState<any | null>(null);
  const [bdx, setBdx] = useState<any | null>(null);
  const [broker, setBroker] = useState<any | null>(null);
  const [stmt, setStmt] = useState<any | null>(null);

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Reinsurance didn’t load" message={error} onRetry={reload} /> : <SkeletonTable rows={5} columns={6} />}</div>;
  const bank = () => window.prompt(`Bank account number to use:\n${data.banks.map((b: any, i: number) => `${i + 1}. ${b.name}`).join('\n')}`, '1');
  const pickBank = () => { const n = Number(bank()); return data.banks[n - 1]?.id; };

  const preview = async (form: any) => {
    try { setBdx({ ...form, result: await rpc('accounting', 'treaty_bordereau', { p_treaty: form.treaty_id, p_from: form.from, p_to: form.to, p_post: false }) }); }
    catch (err: any) { window.alert(err.message); }
  };
  const previewStmt = async (form: any) => {
    try { setStmt({ ...form, result: await rpc('accounting', 'commission_statement', { p_intermediary: form.id, p_from: form.from, p_to: form.to, p_post: false }) }); }
    catch (err: any) { window.alert(err.message); }
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Reinsurance and commissions" line="Treaties with your reinsurers and the bordereaux you send them, and commission statements for brokers and agents." />
      {(() => {
        const toSettle = data.bordereaux.filter((b: any) => b.status === 'posted');
        const owed = data.statements.filter((s: any) => s.status === 'posted');
        if (!toSettle.length && !owed.length) return null;
        return (
          <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul>
              {toSettle.length > 0 && <li><b>{toSettle.length}</b> posted {toSettle.length === 1 ? 'bordereau is' : 'bordereaux are'} not settled ({money(toSettle.reduce((n: number, b: any) => n + Number(b.balance), 0))}). <button type="button" className="link" onClick={() => setTab('treaties')}>Show them</button></li>}
              {owed.length > 0 && <li><b>{owed.length}</b> commission {owed.length === 1 ? 'statement is' : 'statements are'} owed ({money(owed.reduce((n: number, s: any) => n + Number(s.total), 0))}). <button type="button" className="link" onClick={() => setTab('commissions')}>Show them</button></li>}
            </ul>
          </div>
        );
      })()}
      <Tabs value={tab} onChange={setTab} options={[['treaties', 'Treaties and bordereaux'], ['commissions', 'Broker and agent commission']]} />

      {tab === 'treaties' && <>
        {data.is_manager && <button onClick={() => setTreaty({ kind: 'quota_share', starts_on: `${today().slice(0, 4)}-01-01`, ends_on: `${today().slice(0, 4)}-12-31`, product_lines: [] })}>New treaty</button>}
        <p className="muted small">Treaties cover policies with no reinsurance share of their own. Policies with a share set on the policy keep being ceded one by one.</p>
        {treaty && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); act(() => rpc('accounting', 'save_treaty', { p_id: null, p_data: treaty }), 'Treaty saved').then((r) => r && setTreaty(null)); }}>
            <div className="form-grid">
              <label>Name<input required value={treaty.name || ''} onChange={(e) => setTreaty({ ...treaty, name: e.target.value })} /></label>
              <label>Reinsurer<input required value={treaty.reinsurer || ''} onChange={(e) => setTreaty({ ...treaty, reinsurer: e.target.value })} /></label>
              <label>Type<select value={treaty.kind} onChange={(e) => setTreaty({ ...treaty, kind: e.target.value })}>{Object.entries(KIND).map(([k, l]) => <option key={k} value={k}>{l}</option>)}</select></label>
              {treaty.kind !== 'surplus' && <label>{treaty.kind === 'xol' ? 'Premium rate (% of gross premium)' : 'Share ceded (%)'}<input type="number" step="0.01" value={treaty.share || ''} onChange={(e) => setTreaty({ ...treaty, share: e.target.value })} /></label>}
              {treaty.kind !== 'quota_share' && <label>Retention (you keep up to)<input type="number" step="0.01" value={treaty.retention || ''} onChange={(e) => setTreaty({ ...treaty, retention: e.target.value })} /></label>}
              {treaty.kind === 'surplus' && <label>Lines (capacity = lines × retention)<input type="number" step="0.5" value={treaty.lines || ''} onChange={(e) => setTreaty({ ...treaty, lines: e.target.value })} /></label>}
              {treaty.kind === 'xol' && <label>Limit per claim<input type="number" step="0.01" value={treaty.limit_amount || ''} onChange={(e) => setTreaty({ ...treaty, limit_amount: e.target.value })} /></label>}
              <label>Ceding commission (%)<input type="number" step="0.01" value={treaty.commission_pct || ''} onChange={(e) => setTreaty({ ...treaty, commission_pct: e.target.value })} /></label>
              <label>From<input type="date" value={treaty.starts_on} onChange={(e) => setTreaty({ ...treaty, starts_on: e.target.value })} /></label>
              <label>To<input type="date" value={treaty.ends_on} onChange={(e) => setTreaty({ ...treaty, ends_on: e.target.value })} /></label>
              <fieldset><legend className="small">Product lines (none ticked = all)</legend>
                {data.lines.map((l: string) => <label key={l} className="row"><input type="checkbox" checked={treaty.product_lines.includes(l)}
                  onChange={(e) => setTreaty({ ...treaty, product_lines: e.target.checked ? [...treaty.product_lines, l] : treaty.product_lines.filter((x: string) => x !== l) })} /> {l}</label>)}</fieldset>
            </div>
            <div className="form-actions"><button type="button" onClick={() => setTreaty(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        <div className="card table-wrap">
          <table><thead><tr><th>Treaty</th><th>Reinsurer</th><th>Type</th><th>Period</th><th /></tr></thead>
            <tbody>{data.treaties.map((t: any) => (
              <tr key={t.id}><td>{t.name}<div className="muted small">{t.product_lines.join(', ') || 'All lines'}</div></td><td>{t.reinsurer}</td>
                <td>{KIND[t.kind]}{t.kind === 'quota_share' && ` ${t.share}%`}{t.kind !== 'quota_share' && ` · retain ${money(t.retention)}`}</td>
                <td>{formatDate(t.starts_on)} – {formatDate(t.ends_on)}</td>
                <td><button className="small" onClick={() => preview({ treaty_id: t.id, from: monthStart(), to: today() })}>Bordereau</button></td></tr>
            ))}</tbody></table>
          {data.treaties.length === 0 && <p className="muted">No treaties yet.</p>}
        </div>
        {bdx && (
          <div className="card">
            <h2>Bordereau · {bdx.result.treaty}</h2>
            <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
              <label>From<input type="date" value={bdx.from} onChange={(e) => preview({ ...bdx, from: e.target.value })} /></label>
              <label>To<input type="date" max={today()} value={bdx.to} onChange={(e) => preview({ ...bdx, to: e.target.value })} /></label>
            </div>
            <p>Ceded premium {money(bdx.result.premium)} · commission {money(bdx.result.commission)} · claims recovered {money(bdx.result.claims)} · <strong>{bdx.result.balance >= 0 ? 'We owe' : 'They owe'} {money(Math.abs(bdx.result.balance))}</strong></p>
            <table><thead><tr><th>Policy</th><th>Instalment</th><th>Invoice</th><th className="num">Gross</th><th className="num">Share</th><th className="num">Ceded</th></tr></thead>
              <tbody>{bdx.result.premium_lines.map((l: any) => <tr key={l.ref}><td>{l.policy}</td><td>{l.instalment}</td><td>{l.invoice}</td><td className="num">{money(l.gross)}</td><td className="num">{l.share}%</td><td className="num">{money(l.ceded)}</td></tr>)}</tbody></table>
            {bdx.result.claim_lines.length > 0 && <table><thead><tr><th>Claim</th><th>Policy</th><th>Paid on</th><th className="num">Paid</th><th className="num">Recovery</th></tr></thead>
              <tbody>{bdx.result.claim_lines.map((l: any) => <tr key={l.ref}><td>{l.claim}</td><td>{l.policy}</td><td>{formatDate(l.paid_on)}</td><td className="num">{money(l.paid)}</td><td className="num">{money(l.recovery)}</td></tr>)}</tbody></table>}
            <div className="form-actions">
              <button onClick={() => setBdx(null)}>Close</button>
              <button onClick={() => downloadCsv(`bordereau-${bdx.from}-${bdx.to}.csv`, [['Type', 'Policy', 'Ref', 'Gross or paid', 'Share %', 'Ceded or recovery'],
                ...bdx.result.premium_lines.map((l: any) => ['Premium', l.policy, l.invoice, l.gross, l.share, l.ceded]), ...bdx.result.claim_lines.map((l: any) => ['Claim', l.policy, l.claim, l.paid, '', l.recovery])])}>Download CSV</button>
              {data.is_manager && (bdx.result.premium > 0 || bdx.result.claims > 0) && <button className="primary" disabled={busy}
                onClick={() => act(() => rpc('accounting', 'treaty_bordereau', { p_treaty: bdx.treaty_id, p_from: bdx.from, p_to: bdx.to, p_post: true }), 'Bordereau posted').then((r) => r && setBdx(null))}>Post to the books</button>}
            </div>
          </div>
        )}
        <div className="card table-wrap"><h2>Posted bordereaux</h2>
          <table className={k.collapse}><thead><tr><th>Treaty</th><th className={k.lo}>Period</th><th className="num">Premium</th><th className={`num ${k.lo}`}>Commission</th><th className={`num ${k.lo}`}>Claims</th><th className="num">Balance</th><th>Status</th><th /></tr></thead>
            <tbody>{data.bordereaux.map((b: any) => (
              <tr key={b.id}><td>{b.treaty}</td><td className={k.lo}>{formatDate(b.period_from)} – {formatDate(b.period_to)}</td><td className="num">{money(b.premium)}</td><td className={`num ${k.lo}`}>{money(b.commission)}</td>
                <td className={`num ${k.lo}`}>{money(b.claims)}</td><td className="num">{money(b.balance)}</td><td>{b.status === 'posted' ? 'Posted, not settled' : b.status === 'settled' ? 'Settled' : b.status}</td>
                <td>{data.is_manager && b.status === 'posted' && <button className="small" onClick={async () => { const acc = pickBank(); if (acc && (await confirmDialog(`Settle ${money(b.balance)} with ${b.treaty}? This posts the payment to your books.`))) act(() => rpc('accounting', 'settle_bordereau', { p_id: b.id, p_bank: acc, p_date: today() }), 'Settled'); }}>Settle</button>}</td></tr>
            ))}</tbody></table>
        </div>
      </>}

      {tab === 'commissions' && <>
        {data.is_manager && <button onClick={() => setBroker({ kind: 'broker', default_rate: 10 })}>New broker or agent</button>}
        {broker && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); act(() => rpc('accounting', 'save_intermediary', { p_id: broker.id || null, p_data: broker }), 'Saved').then((r) => r && setBroker(null)); }}>
            <div className="form-grid">
              <label>Name<input required value={broker.name || ''} onChange={(e) => setBroker({ ...broker, name: e.target.value })} /></label>
              <label>Kind<select value={broker.kind} onChange={(e) => setBroker({ ...broker, kind: e.target.value })}><option value="broker">Broker</option><option value="agent">Agent</option></select></label>
              <label>Email<input type="email" value={broker.email || ''} onChange={(e) => setBroker({ ...broker, email: e.target.value })} /></label>
              <label>Licence number<input value={broker.licence || ''} onChange={(e) => setBroker({ ...broker, licence: e.target.value })} /></label>
              <label>Usual commission (%)<input type="number" step="0.01" value={broker.default_rate} onChange={(e) => setBroker({ ...broker, default_rate: e.target.value })} /></label>
            </div>
            <div className="form-actions"><button type="button" onClick={() => setBroker(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        <div className="card table-wrap">
          <table><thead><tr><th>Broker or agent</th><th className="num">Rate</th><th /></tr></thead>
            <tbody>{data.intermediaries.map((m: any) => (
              <tr key={m.id}><td>{m.name}<div className="muted small">{m.kind} {m.email}</div></td><td className="num">{m.default_rate}%</td>
                <td className="row" style={{ gap: 6 }}><button className="small" onClick={() => previewStmt({ id: m.id, from: monthStart(), to: today() })}>Statement</button>
                  {data.is_manager && <button className="small" onClick={() => setBroker(m)}>Edit</button>}</td></tr>
            ))}</tbody></table>
        </div>
        <div className="card table-wrap"><h2>Who sold each policy</h2>
          <table><thead><tr><th>Policy</th><th>Insured</th><th>Broker or agent</th><th className="num">Rate</th></tr></thead>
            <tbody>{data.policies.map((p: any) => (
              <tr key={p.id}><td>{p.number}</td><td>{p.insured}</td>
                <td>{data.is_manager ? <select value={p.intermediary_id || ''} onChange={(e) => act(() => rpc('accounting', 'set_policy_intermediary', { p_policy: p.id, p_intermediary: e.target.value || null, p_rate: null }), 'Saved')}>
                  <option value="">Direct</option>{data.intermediaries.map((m: any) => <option key={m.id} value={m.id}>{m.name}</option>)}</select> : data.intermediaries.find((m: any) => m.id === p.intermediary_id)?.name || 'Direct'}</td>
                <td className="num">{p.commission_rate !== null ? `${p.commission_rate}%` : '—'}</td></tr>
            ))}</tbody></table>
        </div>
        {stmt && (
          <div className="card">
            <h2>Statement · {stmt.result.intermediary}</h2>
            <div className="row" style={{ gap: 8 }}>
              <label>From<input type="date" value={stmt.from} onChange={(e) => previewStmt({ ...stmt, from: e.target.value })} /></label>
              <label>To<input type="date" value={stmt.to} onChange={(e) => previewStmt({ ...stmt, to: e.target.value })} /></label>
            </div>
            <table><thead><tr><th>Policy</th><th>Insured</th><th>Invoice</th><th className="num">Premium</th><th className="num">Rate</th><th className="num">Commission</th></tr></thead>
              <tbody>{stmt.result.lines.map((l: any) => <tr key={`${l.policy_id}-${l.n}`}><td>{l.policy}</td><td>{l.insured}</td><td>{l.invoice}</td><td className="num">{money(l.premium)}</td><td className="num">{l.rate}%</td><td className="num">{money(l.commission)}</td></tr>)}</tbody></table>
            <p><strong>Total {money(stmt.result.total)}</strong></p>
            <div className="form-actions">
              <button onClick={() => setStmt(null)}>Close</button>
              <button onClick={() => downloadCsv(`commission-${stmt.result.intermediary}-${stmt.to}.csv`, [['Policy', 'Insured', 'Invoice', 'Premium', 'Rate', 'Commission'], ...stmt.result.lines.map((l: any) => [l.policy, l.insured, l.invoice, l.premium, l.rate, l.commission])])}>Download CSV</button>
              {data.is_manager && stmt.result.total > 0 && <button className="primary" disabled={busy} onClick={() => act(() => rpc('accounting', 'commission_statement', { p_intermediary: stmt.id, p_from: stmt.from, p_to: stmt.to, p_post: true }), 'Statement posted').then((r) => r && setStmt(null))}>Post statement</button>}
            </div>
          </div>
        )}
        <div className="card table-wrap"><h2>Statements</h2>
          <table><thead><tr><th>Broker or agent</th><th>Period</th><th className="num">Total</th><th>Status</th><th /></tr></thead>
            <tbody>{data.statements.map((s: any) => (
              <tr key={s.id}><td>{s.intermediary}</td><td>{formatDate(s.period_from)} – {formatDate(s.period_to)}</td><td className="num">{money(s.total)}</td><td>{s.status === 'paid' ? `Paid ${formatDate(s.paid_on)}` : 'Owed'}</td>
                <td>{data.is_manager && s.status === 'posted' && <button className="small" onClick={async () => { const acc = pickBank(); if (acc && (await confirmDialog(`Pay ${money(s.total)} commission to ${s.intermediary}? This posts the payment to your books.`))) act(() => rpc('accounting', 'pay_commission_statement', { p_id: s.id, p_bank: acc, p_date: today() }), 'Paid'); }}>Pay</button>}</td></tr>
            ))}</tbody></table>
        </div>
      </>}
    </div>
  );
}
