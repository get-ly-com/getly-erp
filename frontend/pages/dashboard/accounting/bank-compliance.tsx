import { plainError } from '../../../lib/plainError';
import { useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { copyText, CsvButton, publicLink, Stat, Tabs, useAccountingData, useAction } from '@/components/IndustryKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { downloadCsv } from '@/lib/csv';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import { confirmDialog } from '@/components/ConfirmDialog';

// Know-your-customer, anti-money-laundering, outgoing transfers and card/ATM files, and members' own web page.
// Live connections to a card switch, ATM network, SWIFT or a licensed screening provider plug into the files and
// the webhook on this page; the network membership and provider contract are outside Get-ly.
export default function BankCompliance() {
  return <AppShell><BankComplianceApp /></AppShell>;
}

type Tab = 'members' | 'screening' | 'transfers' | 'files' | 'requests';

function BankComplianceApp() {
  const { data, error, reload } = useAccountingData<any>('bank_compliance_overview');
  const { busy, act } = useAction(reload);
  const [tab, setTab] = useState<Tab>('members');
  const [kyc, setKyc] = useState<any | null>(null);
  const [order, setOrder] = useState<any | null>(null);
  const [kycFilter, setKycFilter] = useState<'all' | 'none' | 'review'>('all');
  const [q, setQ] = useState('');

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Compliance didn’t load" message={error} onRetry={reload} /> : <SkeletonTable rows={5} columns={6} />}</div>;
  const s = data.settings;
  const openHits = data.hits.filter((h: any) => h.status === 'open').length;
  const openAlerts = data.alerts.filter((a: any) => a.status === 'open').length;
  const todayIso = new Date().toISOString().slice(0, 10);
  const kycOf = (m: any, f: string) => f === 'all' ? true : f === 'none' ? !m.kyc : !!m.kyc?.next_review && String(m.kyc.next_review).slice(0, 10) <= todayIso;
  const kc = (f: string) => data.members.filter((m: any) => kycOf(m, f)).length;
  const needle = q.trim().toLowerCase();
  const members = data.members.filter((m: any) => kycOf(m, kycFilter) && (!needle || String(m.name || '').toLowerCase().includes(needle)
    || (m.accounts || []).some((a: any) => String(a.number).includes(needle))));
  const waitingOrders = data.orders.filter((o: any) => o.status === 'draft').length;
  const openRequests = data.requests.filter((x: any) => x.status === 'open').length;
  const exportRail = async (rail: string) => {
    const r = await act(() => rpc('accounting', 'export_payment_orders', { p_rail: rail }), 'Transfers exported');
    if (!r) return;
    if (r.rows.length === 0) return;
    downloadCsv(`${rail}-transfers-${r.batch}.csv`, [Object.keys(r.rows[0]), ...r.rows.map((x: any) => Object.values(x) as any)]);
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Compliance and payments" line="Member checks, money-laundering alerts, outgoing transfers, card and ATM files, and each member's own web page." />
      <div className="stats">
        <Stat label="Watchlist matches to review" value={openHits} />
        <Stat label="Open alerts" value={openAlerts} />
        <Stat label="Transfers waiting" value={data.orders.filter((o: any) => o.status === 'draft').length} />
      </div>
      {(openHits > 0 || openAlerts > 0 || waitingOrders > 0 || kc('none') > 0 || kc('review') > 0 || openRequests > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {openHits > 0 && <li><b>{openHits}</b> watchlist {openHits === 1 ? 'match needs' : 'matches need'} a decision. <button type="button" className="link" onClick={() => setTab('screening')}>Review</button></li>}
            {openAlerts > 0 && <li><b>{openAlerts}</b> money-laundering {openAlerts === 1 ? 'alert is' : 'alerts are'} open. <button type="button" className="link" onClick={() => setTab('screening')}>Review</button></li>}
            {waitingOrders > 0 && <li><b>{waitingOrders}</b> {waitingOrders === 1 ? 'transfer is' : 'transfers are'} waiting for approval. <button type="button" className="link" onClick={() => setTab('transfers')}>Show</button></li>}
            {kc('none') > 0 && <li><b>{kc('none')}</b> {kc('none') === 1 ? 'member has' : 'members have'} no KYC record. <button type="button" className="link" onClick={() => { setTab('members'); setKycFilter('none'); }}>Show</button></li>}
            {kc('review') > 0 && <li><b>{kc('review')}</b> KYC {kc('review') === 1 ? 'review is' : 'reviews are'} due. <button type="button" className="link" onClick={() => { setTab('members'); setKycFilter('review'); }}>Show</button></li>}
            {openRequests > 0 && <li><b>{openRequests}</b> member {openRequests === 1 ? 'request is' : 'requests are'} open. <button type="button" className="link" onClick={() => setTab('requests')}>Show</button></li>}
          </ul>
        </div>
      )}
      <Tabs value={tab} onChange={setTab} options={[['members', 'Members and KYC'], ['screening', 'Screening and alerts'], ['transfers', 'Transfers'], ['files', 'Card, ATM and settings'], ['requests', 'Member requests']]} />

      {tab === 'members' && <>
        {kyc && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); const { contact_id, name, ...rest } = kyc; act(() => rpc('accounting', 'save_kyc', { p_contact: contact_id, p_data: rest }), 'Saved').then((r) => r && setKyc(null)); }}>
            <h2>{kyc.name}</h2>
            <div className="form-grid">
              <label>Status<select value={kyc.status} onChange={(e) => setKyc({ ...kyc, status: e.target.value })}>
                <option value="pending">Waiting for documents</option><option value="verified">Verified</option><option value="rejected">Rejected</option><option value="expired">Expired, needs a new check</option></select></label>
              <label>Risk<select value={kyc.risk_rating} onChange={(e) => setKyc({ ...kyc, risk_rating: e.target.value })}><option value="low">Low</option><option value="medium">Medium</option><option value="high">High</option></select></label>
              <label>ID type<input value={kyc.id_type || ''} onChange={(e) => setKyc({ ...kyc, id_type: e.target.value })} placeholder="Passport, national ID…" /></label>
              <label>ID reference (last digits are enough)<input value={kyc.id_reference || ''} onChange={(e) => setKyc({ ...kyc, id_reference: e.target.value })} /></label>
              <label>ID expires<input type="date" value={kyc.id_expiry || ''} onChange={(e) => setKyc({ ...kyc, id_expiry: e.target.value })} /></label>
              <label>Source of funds<input value={kyc.source_of_funds || ''} onChange={(e) => setKyc({ ...kyc, source_of_funds: e.target.value })} /></label>
              <label className="row"><input type="checkbox" checked={!!kyc.pep} onChange={(e) => setKyc({ ...kyc, pep: e.target.checked })} /> Politically exposed person</label>
              <label>Notes<input value={kyc.notes || ''} onChange={(e) => setKyc({ ...kyc, notes: e.target.value })} /></label>
            </div>
            <div className="form-actions"><button type="button" onClick={() => setKyc(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        <div className="card table-wrap">
          <div className={k.listBar}>
            <label className={k.search}><span className="sr-only">Search members</span>
              <input type="search" placeholder="Search member or account number" value={q} onChange={(e) => setQ(e.target.value)} /></label>
            <Segmented label="Filter by KYC" size="sm" value={kycFilter} onChange={setKycFilter} options={[
              { value: 'all', label: `All ${kc('all')}` }, { value: 'none', label: `No KYC ${kc('none')}` }, { value: 'review', label: `Review due ${kc('review')}` }]} />
          </div>
          {members.length === 0 ? <EmptyState compact icon="search" title="No members match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setKycFilter('all'); } }} /> : (
          <table className={k.collapse}>
            <thead><tr><th>Member</th><th className={k.lo}>Accounts</th><th>KYC</th><th className={k.lo}>Next review</th><th className={k.lo}>Web page</th><th /></tr></thead>
            <tbody>{members.map((m: any) => (
              <tr key={m.contact_id}><td>{m.name}{m.open_hits > 0 && <strong> · {m.open_hits} match</strong>}</td>
                <td className={k.lo}>{(m.accounts || []).map((a: any) => `${a.number} (${money(a.balance)})`).join(', ') || '—'}</td>
                <td>{m.kyc ? `${m.kyc.status} · ${m.kyc.risk_rating} risk` : 'Not started'}</td>
                <td className={k.lo}>{m.kyc?.next_review ? formatDate(m.kyc.next_review) : '—'}</td>
                <td className={k.lo}>{m.link ? <button className="small" onClick={() => copyText(publicLink(`/member/${m.link}`))}>Copy link</button> : data.is_manager &&
                  <button className="small" onClick={() => act(() => rpc('accounting', 'member_link', { p_contact: m.contact_id, p_active: true }), 'Web page made')}>Make page</button>}
                  {m.link && data.is_manager && <button className="small" onClick={async () => (await confirmDialog(`Turn off ${m.name}'s web page? The current link stops working.`)) && act(() => rpc('accounting', 'member_link', { p_contact: m.contact_id, p_active: false }), 'Link turned off')}>Turn off</button>}</td>
                <td><button className="small" aria-label={`KYC for ${m.name}`} onClick={() => setKyc({ contact_id: m.contact_id, name: m.name, status: 'pending', risk_rating: 'medium', ...(m.kyc || {}) })}>KYC</button></td></tr>
            ))}</tbody>
          </table>
          )}
        </div>
      </>}

      {tab === 'screening' && <>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          {data.is_manager && <CsvButton label="Load a watchlist (CSV)" onRows={(rows) => act(async () => rpc('accounting', 'import_watchlist', { p_rows: rows, p_replace: (await confirmDialog('Replace the lists in this file? (Cancel adds to them)')) }), 'Watchlist loaded')} />}
          <button onClick={() => act(() => rpc('accounting', 'screen_members'), 'Members screened')}>Screen all members</button>
          <button onClick={() => act(() => rpc('accounting', 'aml_scan', { p_days: 90 }), 'Last 90 days checked')}>Check transactions</button>
        </div>
        <p className="muted small">Watchlist CSV columns: name, list_name, country, notes. Lists loaded: {data.watchlists.map((w: any) => `${w.list_name} (${w.names})`).join(', ') || 'none'}.</p>
        <div className="card table-wrap"><h2>Watchlist matches</h2>
          <table><thead><tr><th>Member</th><th>Matched</th><th>List</th><th className="num">Match</th><th>Status</th><th /></tr></thead>
            <tbody>{data.hits.map((h: any) => (
              <tr key={h.id}><td>{h.member}</td><td>{h.matched_name}</td><td>{h.list_name}<div className="muted small">{h.source}</div></td><td className="num">{h.score}%</td><td>{h.status}{h.note && <div className="muted small">{h.note}</div>}</td>
                <td>{data.is_manager && h.status === 'open' && <span className="row" style={{ gap: 6 }}>
                  <button className="small" onClick={() => { const n = window.prompt('Why is this not the same person?'); if (n) act(() => rpc('accounting', 'decide_screening_hit', { p_hit: h.id, p_status: 'cleared', p_note: n }), 'Match cleared'); }}>Not them</button>
                  <button className="small" onClick={() => { const n = window.prompt('Note what you confirmed'); if (n) act(() => rpc('accounting', 'decide_screening_hit', { p_hit: h.id, p_status: 'confirmed', p_note: n }), 'Match confirmed, member set to high risk'); }}>Confirm</button></span>}</td></tr>
            ))}</tbody></table>
        </div>
        <div className="card table-wrap"><h2>Alerts</h2>
          <table><thead><tr><th>Date</th><th>Member</th><th>What</th><th>Status</th><th /></tr></thead>
            <tbody>{data.alerts.map((a: any) => (
              <tr key={a.id}><td>{formatDate(a.created_at)}</td><td>{a.member || '—'}</td><td>{a.detail}</td><td>{a.status}{a.note && <div className="muted small">{a.note}</div>}</td>
                <td>{data.is_manager && a.status === 'open' && <span className="row" style={{ gap: 6 }}>
                  <button className="small" onClick={() => { const n = window.prompt('What did you find?'); if (n) act(() => rpc('accounting', 'decide_aml_alert', { p_alert: a.id, p_status: 'closed', p_note: n }), 'Alert closed'); }}>Close</button>
                  <button className="small" onClick={() => { const n = window.prompt('Report reference and note'); if (n) act(() => rpc('accounting', 'decide_aml_alert', { p_alert: a.id, p_status: 'reported', p_note: n }), 'Marked reported'); }}>Reported</button></span>}</td></tr>
            ))}</tbody></table>
        </div>
      </>}

      {tab === 'transfers' && <>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          <button onClick={() => setOrder({ rail: 'local' })}>New transfer</button>
          {data.is_manager && ['swift', 'local', 'ach'].map((r) => <button key={r} onClick={() => exportRail(r)}>Export approved {r.toUpperCase()}</button>)}
          {data.is_manager && <CsvButton label="Load bank results (CSV)" onRows={(rows) => act(() => rpc('accounting', 'import_payment_results', { p_rows: rows }), 'Results applied')} />}
        </div>
        <p className="muted small">Results CSV columns: reference (PO1, PO2…), status (settled or rejected), external_ref, reason. A rejected transfer puts the money back on the member's account.</p>
        {order && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); act(() => rpc('accounting', 'save_payment_order', { p_data: order }), 'Transfer saved for approval').then((r) => r && setOrder(null)); }}>
            <div className="form-grid">
              <label>From account<select required value={order.account_id || ''} onChange={(e) => setOrder({ ...order, account_id: e.target.value })}><option value="">Choose…</option>
                {data.members.flatMap((m: any) => (m.accounts || []).filter((a: any) => a.kind === 'savings').map((a: any) => <option key={a.id} value={a.id}>{a.number} · {m.name} ({money(a.balance)})</option>))}</select></label>
              <label>How<select value={order.rail} onChange={(e) => setOrder({ ...order, rail: e.target.value })}><option value="local">Local transfer</option><option value="ach">ACH</option><option value="swift">SWIFT (international)</option></select></label>
              <label>Pay to<input required value={order.beneficiary_name || ''} onChange={(e) => setOrder({ ...order, beneficiary_name: e.target.value })} /></label>
              <label>Their account or IBAN<input required value={order.beneficiary_account || ''} onChange={(e) => setOrder({ ...order, beneficiary_account: e.target.value })} /></label>
              <label>{order.rail === 'swift' ? 'SWIFT/BIC code' : 'Bank or sort code'}<input value={order.bank_code || ''} onChange={(e) => setOrder({ ...order, bank_code: e.target.value })} /></label>
              <label>Amount<input required type="number" min="0.01" step="0.01" value={order.amount || ''} onChange={(e) => setOrder({ ...order, amount: e.target.value })} /></label>
              <label>Purpose<input value={order.purpose || ''} onChange={(e) => setOrder({ ...order, purpose: e.target.value })} /></label>
            </div>
            <div className="form-actions"><button type="button" onClick={() => setOrder(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        <div className="card table-wrap">
          <table><thead><tr><th>#</th><th>From</th><th>To</th><th>How</th><th className="num">Amount</th><th>Status</th><th /></tr></thead>
            <tbody>{data.orders.map((o: any) => (
              <tr key={o.id}><td>PO{o.number}</td><td>{o.account} · {o.member}</td><td>{o.beneficiary_name}<div className="muted small">{o.beneficiary_account} {o.bank_code}</div></td>
                <td>{o.rail.toUpperCase()}</td><td className="num">{money(o.amount)}</td><td>{o.status}{o.reject_reason && <div className="muted small">{o.reject_reason}</div>}</td>
                <td>{data.is_manager && o.status === 'draft' && <span className="row" style={{ gap: 6 }}>
                  <button className="small" onClick={() => act(() => rpc('accounting', 'decide_payment_order', { p_order: o.id, p_approve: true }), 'Approved, money taken from the account')}>Approve</button>
                  <button className="small" onClick={async () => (await confirmDialog(`Cancel transfer PO${o.number} of ${money(o.amount)}?`)) && act(() => rpc('accounting', 'decide_payment_order', { p_order: o.id, p_approve: false }), 'Cancelled')}>Cancel</button></span>}</td></tr>
            ))}</tbody></table>
        </div>
      </>}

      {tab === 'files' && <>
        {data.is_manager && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); const f = Object.fromEntries(new FormData(e.currentTarget)); act(() => rpc('accounting', 'save_rail_settings', { p_data: f }), 'Settings saved'); }}>
            <h2>Settings</h2>
            <div className="form-grid">
              <label>Settlement bank account<select name="settlement_account_id" defaultValue={s.settlement_account_id || ''}><option value="">Choose…</option>{data.banks.map((b: any) => <option key={b.id} value={b.id}>{b.name}</option>)}</select></label>
              <label>Cash reporting threshold<input name="cash_threshold" type="number" step="0.01" defaultValue={s.cash_threshold} /></label>
              <label>Structuring window (hours)<input name="structuring_hours" type="number" defaultValue={s.structuring_hours} /></label>
              <label>Name match needed (%)<input name="match_score" type="number" min="50" max="100" defaultValue={s.match_score} /></label>
            </div>
            <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        <div className="card">
          <h2>Card switch and ATM settlement files</h2>
          <p className="muted small">CSV columns: channel (atm, card, pos), reference, account_number, kind (withdrawal or deposit), amount, date. Each reference posts once.</p>
          {data.is_manager && <CsvButton label="Load settlement file (CSV)" onRows={(rows) => act(() => rpc('accounting', 'import_external_txns', { p_rows: rows }), 'File loaded')} />}
          <h3>Webhook for a switch, payment rail or KYC provider</h3>
          {s.webhook_token ? <p className="small">POST to <code>{process.env.NEXT_PUBLIC_SUPABASE_URL}/rest/v1/rpc/fin_rail_webhook</code> with header <code>Content-Profile: accounting</code> and body <code>{'{"p_token": "…", "p_payload": {"type": "external_txns" | "payment_results" | "kyc", …}}'}</code>.
            <button className="small" onClick={() => copyText(s.webhook_token)}>Copy token</button></p> : <p className="muted small">No webhook token yet.</p>}
          {data.is_manager && <button onClick={() => act(() => rpc('accounting', 'save_rail_settings', { p_data: { new_webhook_token: true } }), 'New token made (the old one stops working)')}>{s.webhook_token ? 'Replace token' : 'Make a token'}</button>}
        </div>
        <div className="card table-wrap">
          <table><thead><tr><th>Date</th><th>Channel</th><th>Reference</th><th>Account</th><th className="num">Amount</th><th>Result</th></tr></thead>
            <tbody>{data.external.map((x: any) => <tr key={x.id}><td>{formatDate(x.txn_date)}</td><td>{x.channel}</td><td>{x.external_ref}</td><td>{x.account_number}</td>
              <td className="num">{x.kind === 'withdrawal' ? '−' : ''}{money(x.amount)}</td><td>{x.status}{x.error && <div className="muted small">{plainError(x.error)}</div>}</td></tr>)}</tbody></table>
        </div>
      </>}

      {tab === 'requests' && (
        <div className="card table-wrap">
          <table><thead><tr><th>Date</th><th>Member</th><th>Asked for</th><th>Message</th><th /></tr></thead>
            <tbody>{data.requests.map((r: any) => <tr key={r.id}><td>{formatDate(r.created_at)}</td><td>{r.member}</td><td>{r.kind}</td><td>{r.message}</td>
              <td>{r.status === 'open' ? <button className="small" onClick={() => act(() => rpc('accounting', 'close_member_request', { p_id: r.id }), 'Marked done')}>Done</button> : 'Done'}</td></tr>)}</tbody></table>
          {data.requests.length === 0 && <p className="muted">Requests members send from their web page show here.</p>}
        </div>
      )}
    </div>
  );
}
