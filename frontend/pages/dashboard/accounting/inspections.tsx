import { plainError } from '../../../lib/plainError';
import { useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { copyText, publicLink, Tabs, useAccountingData, useAction } from '@/components/IndustryKit';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { confirmDialog } from '@/components/ConfirmDialog';

// Permits online: the public application page, automatic renewal reminder emails, and inspections.
export default function Inspections() {
  return <AppShell><InspectionsApp /></AppShell>;
}

const STATUS: Record<string, string> = { scheduled: 'Booked', passed: 'Passed', failed: 'Failed', cancelled: 'Cancelled' };

function InspectionsApp() {
  const { data, error, reload } = useAccountingData<any>('ps_inspections_list');
  const { busy, act } = useAction(reload);
  const [tab, setTab] = useState<'visits' | 'online'>('visits');
  const [form, setForm] = useState<any | null>(null);
  const [result, setResult] = useState<any | null>(null);

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Inspections didn’t load" message={error} onRetry={reload} /> : <SkeletonTable rows={5} columns={6} />}</div>;
  const online = data.online || { auto_remind: false, remind_days: 30, permit_portal_token: null };

  const late = data.inspections.filter((i: any) => i.status === 'scheduled' && i.scheduled_on < today());
  const bounced = data.emails.filter((m: any) => m.error);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Inspections and online permits" line="Book site visits against permits, take applications and fees online, and send renewal reminders automatically." />
      {(late.length > 0 || bounced.length > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {late.length > 0 && <li>{late.length} past visit{late.length === 1 ? '' : 's'} still waiting for a result</li>}
            {bounced.length > 0 && <li>{bounced.length} reminder email{bounced.length === 1 ? '' : 's'} failed to send</li>}
          </ul>
        </div>
      )}
      <Tabs value={tab} onChange={setTab} options={[['visits', 'Inspections'], ['online', 'Online applications and reminders']]} />

      {tab === 'visits' && <>
        <button onClick={() => setForm({ scheduled_on: today(), kind: 'Site visit' })}>Book a visit</button>
        {form && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); act(() => rpc('accounting', 'ps_inspection_save', { p_data: form }), 'Visit booked').then((r) => r && setForm(null)); }}>
            <div className="form-grid">
              <label>Permit<select required value={form.permit_id || ''} onChange={(e) => setForm({ ...form, permit_id: e.target.value })}><option value="">Choose…</option>
                {data.permits.map((p: any) => <option key={p.id} value={p.id}>{p.number} · {p.type}{p.site ? ` · ${p.site}` : ''}</option>)}</select></label>
              <label>Kind of visit<input value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })} /></label>
              <label>Date<input type="date" required value={form.scheduled_on} onChange={(e) => setForm({ ...form, scheduled_on: e.target.value })} /></label>
              <label>Inspector<input value={form.inspector || ''} onChange={(e) => setForm({ ...form, inspector: e.target.value })} /></label>
            </div>
            <div className="form-actions"><button type="button" onClick={() => setForm(null)}>Cancel</button><button className="primary" disabled={busy}>Book</button></div>
          </form>
        )}
        {result && (
          <form className="card" onSubmit={(e) => { e.preventDefault(); act(() => rpc('accounting', 'ps_inspection_result', { p_id: result.id, p_result: result.result, p_findings: result.findings || null, p_follow_up: result.result === 'failed' && result.follow_up ? result.follow_up : null }), 'Result recorded').then((r) => r && setResult(null)); }}>
            <h2>Result for {result.permit}</h2>
            <div className="form-grid">
              <label>Outcome<select value={result.result} onChange={(e) => setResult({ ...result, result: e.target.value })}><option value="passed">Passed</option><option value="failed">Failed</option></select></label>
              <label>Findings<textarea rows={3} value={result.findings || ''} onChange={(e) => setResult({ ...result, findings: e.target.value })} /></label>
              {result.result === 'failed' && <label>Book a follow-up visit on<input type="date" min={today()} value={result.follow_up || ''} onChange={(e) => setResult({ ...result, follow_up: e.target.value })} /></label>}
            </div>
            <div className="form-actions"><button type="button" onClick={() => setResult(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        )}
        <div className="card table-wrap">
          <table className={k.collapse}><thead><tr><th>Date</th><th>Permit</th><th className={k.lo}>Visit</th><th className={k.lo}>Inspector</th><th>Status</th><th /></tr></thead>
            <tbody>{data.inspections.map((i: any) => (
              <tr key={i.id}><td>{formatDate(i.scheduled_on)}</td><td>{i.permit}<div className="muted small">{i.site}</div></td><td className={k.lo}>{i.kind}</td><td className={k.lo}>{i.inspector || '—'}</td>
                <td>{STATUS[i.status]}{i.findings && <div className="muted small">{i.findings}</div>}</td>
                <td>{i.status === 'scheduled' && <span className="row" style={{ gap: 6 }}>
                  <button className="small" onClick={() => setResult({ id: i.id, permit: i.permit, result: 'passed' })}>Record result</button>
                  <button className="small" onClick={async () => (await confirmDialog(`Cancel the ${i.kind} for ${i.permit}?`)) && act(() => rpc('accounting', 'ps_inspection_save', { p_data: { id: i.id, scheduled_on: i.scheduled_on, kind: i.kind, inspector: i.inspector, status: 'cancelled' } }), 'Visit cancelled')}>Cancel</button></span>}</td></tr>
            ))}</tbody></table>
          {data.inspections.length === 0 && <p className="muted">No visits booked yet.</p>}
        </div>
      </>}

      {tab === 'online' && <>
        <div className="card">
          <h2>Online application page</h2>
          <p className="muted small">Residents pick a permit type, fill in their details and apply. The fee invoice is raised at once; with card payments on they can pay straight away. They can come back to check the status.</p>
          {online.permit_portal_token ? <button className="small" onClick={() => copyText(publicLink(`/apply/${online.permit_portal_token}`))}>Copy the link</button> : <p className="muted">Not published.</p>}
          {data.can_edit && <button onClick={() => act(() => rpc('accounting', 'ps_permit_online_save', { p_data: { publish: !online.permit_portal_token } }), online.permit_portal_token ? 'Page taken down' : 'Page published')}>
            {online.permit_portal_token ? 'Take the page down' : 'Publish the page'}</button>}
        </div>
        <form className="card" onSubmit={(e) => { e.preventDefault(); const f = new FormData(e.currentTarget);
          act(() => rpc('accounting', 'ps_permit_online_save', { p_data: { auto_remind: f.get('auto_remind') === 'on', remind_days: f.get('remind_days'), remind_reply_to: f.get('remind_reply_to') } }), 'Reminder settings saved'); }}>
          <h2>Renewal reminder emails</h2>
          {!data.email_connected && <p className="error small">Email isn’t connected yet, so nothing will be sent.</p>}
          <div className="form-grid">
            <label className="row"><input type="checkbox" name="auto_remind" defaultChecked={online.auto_remind} disabled={!data.can_edit} /> Email permit holders before their permit expires</label>
            <label>Days before expiry<input name="remind_days" type="number" min="1" max="365" defaultValue={online.remind_days} disabled={!data.can_edit} /></label>
            <label>Replies go to<input name="remind_reply_to" type="email" defaultValue={online.remind_reply_to || ''} disabled={!data.can_edit} /></label>
          </div>
          <p className="muted small">Checked every morning. Each permit gets one reminder per expiry date.</p>
          {data.can_edit && <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div>}
        </form>
        <div className="card table-wrap"><h2>Reminders sent</h2>
          <table><thead><tr><th>Date</th><th>Permit</th><th>To</th><th>Status</th></tr></thead>
            <tbody>{data.emails.map((m: any, i: number) => <tr key={i}><td>{formatDate(m.created_at)}</td><td>{m.permit}</td><td>{m.to}</td><td>{m.status}{m.error && <div className="muted small">{plainError(m.error)}</div>}</td></tr>)}</tbody></table>
          {data.emails.length === 0 && <p className="muted">None yet.</p>}
        </div>
      </>}
    </div>
  );
}
