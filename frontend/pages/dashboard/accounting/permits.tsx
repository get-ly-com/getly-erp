import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { Amount, PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Permits and licences: applications, the fee invoice, approval, expiry and renewal reminders.
export default function Permits() {
  return <AppShell><PermitsApp /></AppShell>;
}

type View = 'all' | 'applied' | 'approved' | 'renewal' | 'closed';
const LABEL: Record<string, string> = { applied: 'Waiting for decision', approved: 'Approved', rejected: 'Refused', expired: 'Expired', renewed: 'Renewed', revoked: 'Revoked' };

function PermitsApp() {
  const [data, setData] = useState<any | null>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<View>('all');
  const [q, setQ] = useState('');
  const [applying, setApplying] = useState<any | null>(null);
  const [typeForm, setTypeForm] = useState<any | null>(null);
  const [deciding, setDeciding] = useState<any | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc('accounting', 'ps_permits_list')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const act = (label: string, fn: () => Promise<any>, done: string) => run(async () => {
    try { const result = await fn(); toast.success(done, result?.number ? { detail: result.number } : undefined); await load(); return result; }
    catch (err: any) { toast.error(label, { detail: err.message }); }
  });

  const apply = (event: FormEvent) => {
    event.preventDefault();
    act('Could not save the application', () => rpc('accounting', 'ps_permit_apply', { p_data: applying }), 'Application saved').then(() => setApplying(null));
  };
  const saveType = (event: FormEvent) => {
    event.preventDefault();
    act('Could not save the permit type', () => rpc('accounting', 'ps_permit_type_save', { p_data: typeForm }), 'Permit type saved').then(() => setTypeForm(null));
  };
  const decide = (event: FormEvent) => {
    event.preventDefault();
    act('Could not record the decision', () => rpc('accounting', 'ps_permit_decide', { p_permit: deciding.id, p_decision: deciding.decision, p_note: deciding.note || null, p_starts: deciding.starts_on || null }),
      deciding.decision === 'approve' ? 'Permit approved' : deciding.decision === 'reject' ? 'Application refused' : 'Permit revoked').then(() => setDeciding(null));
  };

  const remind = (rows: any[]) => {
    const withEmail = rows.filter((p) => p.email);
    if (withEmail.length === 0) { toast.error('None of these holders has an email address'); return; }
    const subject = encodeURIComponent('Your permit is due for renewal');
    const body = encodeURIComponent('Hello,\n\nYour permit is due to expire soon. Please contact us to renew it.\n\n' + withEmail.map((p) => `${p.number} ${p.type}${p.site ? `, ${p.site}` : ''}: expires ${formatDate(p.expires_on)}`).join('\n'));
    window.location.href = `mailto:?bcc=${encodeURIComponent(withEmail.map((p) => p.email).join(','))}&subject=${subject}&body=${body}`;
    act('Could not mark the reminders', () => rpc('accounting', 'ps_permit_mark_reminded', { p_ids: withEmail.map((p) => p.id) }), 'Reminders marked as sent');
  };

  const permits: any[] = data?.permits || [];
  const due = permits.filter((p) => p.due_for_renewal);
  const inView = (p: any, v: View) => v === 'all' ? true : v === 'renewal' ? p.due_for_renewal : v === 'closed' ? ['rejected', 'expired', 'renewed', 'revoked'].includes(p.status) : p.status === v;
  const vc = (v: View) => permits.filter((p) => inView(p, v)).length;
  const needle = q.trim().toLowerCase();
  const shown = permits.filter((p) => inView(p, view) && (!needle || [p.number, p.type, p.applicant, p.site].some((v) => String(v || '').toLowerCase().includes(needle))));
  const waiting = permits.filter((p) => p.status === 'applied').length;
  const uninvoiced = permits.filter((p) => !p.invoice_id && Number(p.fee) > 0 && !['rejected', 'revoked'].includes(p.status)).length;
  const activeTypes = (data?.types || []).filter((t: any) => t.is_active);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Permits and licences" line="Take applications, invoice the fee, approve or refuse, and see which permits are coming up for renewal.">
        {data?.can_edit && <button onClick={() => setTypeForm({ fee: '', valid_months: 12 })}>New permit type</button>}
        {activeTypes.length > 0 && data.customers.length > 0 && <button className="primary" onClick={() => setApplying({ type_id: activeTypes[0].id, customer_id: '', invoice: true })}>New application</button>}
      </PageHead>
      {error && <ErrorNotice title="Permits didn’t load" message={error} onRetry={load} />}

      {data && (due.length > 0 || waiting > 0 || uninvoiced > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {due.length > 0 && <li><b>{due.length}</b> permit{due.length === 1 ? '' : 's'} expire within {data.remind_days} days. <button type="button" className="link" onClick={() => remind(due)}>Email the holders</button> · <button type="button" className="link" onClick={() => setView('renewal')}>Show them</button></li>}
            {waiting > 0 && <li><b>{waiting}</b> {waiting === 1 ? 'application is' : 'applications are'} waiting for a decision. <button type="button" className="link" onClick={() => setView('applied')}>Show them</button></li>}
            {uninvoiced > 0 && <li><b>{uninvoiced}</b> {uninvoiced === 1 ? 'fee has' : 'fees have'} not been invoiced yet.</li>}
          </ul>
        </div>
      )}

      {!data ? (error ? null : <SkeletonTable rows={5} columns={7} />) : data.types.length === 0 ? (
        <div className="card"><EmptyState icon="docs" title="Set up your permit types" line="Add each kind of permit or licence you issue, with its fee and how long it lasts."
          action={data.can_edit ? { label: 'New permit type', onClick: () => setTypeForm({ fee: '', valid_months: 12 }) } : undefined} /></div>
      ) : (
        <>
          <div className="card table-wrap">
            <h2>Permit types</h2>
            <table>
              <thead><tr><th>Type</th><th>Fee</th><th>Renewal fee</th><th>Lasts</th><th>Fee goes to fund</th><th /></tr></thead>
              <tbody>{data.types.map((t: any) => (
                <tr key={t.id}><td><strong>{t.name}</strong>{!t.is_active && <span className="badge">Not offered</span>}</td><td><Amount value={t.fee} /></td><td><Amount value={t.renewal_fee ?? t.fee} /></td>
                  <td>{t.valid_months ? `${t.valid_months} months` : 'Does not expire'}</td><td>{data.funds.find((f: any) => f.id === t.fund_id)?.name || <span className="muted">General income</span>}</td>
                  <td>{data.can_edit && <button className="ghost" onClick={() => setTypeForm({ ...t })}>Edit</button>}</td></tr>
              ))}</tbody>
            </table>
          </div>

          <div className={k.listBar}>
            <label className={k.search}><span className="sr-only">Search permits</span>
              <input type="search" placeholder="Search number, type, holder or place" value={q} onChange={(e) => setQ(e.target.value)} /></label>
            <Segmented<View> label="Show permits" size="sm" value={view} onChange={setView} options={[
              { value: 'all', label: `All ${vc('all')}` }, { value: 'applied', label: `Waiting ${vc('applied')}` }, { value: 'approved', label: `Approved ${vc('approved')}` },
              { value: 'renewal', label: `Due for renewal ${vc('renewal')}` }, { value: 'closed', label: `Closed ${vc('closed')}` }]} />
          </div>

          {data.customers.length === 0 ? (
            <div className="card"><EmptyState icon="contact" title="Add the applicant first" line="Applicants are billed as customers, so the fee invoice and payments land in the books." action={{ label: 'Go to customers', href: '/dashboard/accounting/customers' }} /></div>
          ) : shown.length === 0 ? (
            <div className="card"><EmptyState compact icon="search" title="No permits match" line="Try another search or view." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} /></div>
          ) : (
            <div className="card table-wrap">
              <table className={k.collapse}>
                <thead><tr><th>Number</th><th className={k.lo}>Type</th><th>Holder</th><th>Status</th><th className={k.lo}>Valid</th><th className={k.lo}>Fee</th><th /></tr></thead>
                <tbody>{shown.map((p) => (
                  <tr key={p.id}>
                    <td><strong>{p.number}</strong><div className="muted small">Applied {formatDate(p.applied_on)}</div></td>
                    <td className={k.lo}>{p.type}{p.site && <div className="muted small">{p.site}</div>}</td>
                    <td>{p.applicant}</td>
                    <td><span className={`badge ${p.status === 'approved' ? (p.due_for_renewal ? 'warning' : 'success') : ['rejected', 'revoked', 'expired'].includes(p.status) ? 'danger' : ''}`}>{p.due_for_renewal && p.status === 'approved' ? 'Due for renewal' : LABEL[p.status]}</span>
                      {p.decision_note && <div className="muted small">{p.decision_note}</div>}{p.reminded_at && <div className="muted small">Reminded {formatDate(p.reminded_at)}</div>}</td>
                    <td className={`small ${k.lo}`}>{p.starts_on ? `${formatDate(p.starts_on)} to ${p.expires_on ? formatDate(p.expires_on) : 'no end'}` : '—'}</td>
                    <td className={k.lo}><Amount value={p.fee} />{p.invoice_number ? <div className="small"><Link href={`/dashboard/accounting/invoice/${p.invoice_id}`}>{p.invoice_number}</Link> <span className="muted">{p.invoice_status}</span></div> : Number(p.fee) > 0 && <div className="muted small">Not invoiced</div>}</td>
                    <td>{data.can_edit && (
                      <div className="actions">
                        {p.status === 'applied' && <button className="ghost" onClick={() => setDeciding({ id: p.id, number: p.number, decision: 'approve' })}>Decide</button>}
                        {!p.invoice_id && Number(p.fee) > 0 && <button className="ghost" disabled={busy} onClick={() => act('Could not invoice the fee', () => rpc('accounting', 'ps_permit_invoice', { p_permit: p.id }), 'Fee invoiced')}>Invoice fee</button>}
                        {['approved', 'expired'].includes(p.status) && p.expires_on && <button className="ghost" disabled={busy} onClick={() => act('Could not renew', () => rpc('accounting', 'ps_permit_renew', { p_permit: p.id }), 'Permit renewed')}>Renew</button>}
                        {p.status === 'approved' && <button className="ghost" onClick={() => setDeciding({ id: p.id, number: p.number, decision: 'revoke' })}>Revoke</button>}
                      </div>
                    )}</td>
                  </tr>
                ))}</tbody>
              </table>
            </div>
          )}
        </>
      )}

      {applying && data && (
        <Modal title="New application" onClose={() => setApplying(null)}>
          <form className="stack" onSubmit={apply}>
            <label>Permit type<select required value={applying.type_id} onChange={(e) => setApplying({ ...applying, type_id: e.target.value })}>{activeTypes.map((t: any) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></label>
            <label>Applicant<select required value={applying.customer_id} onChange={(e) => setApplying({ ...applying, customer_id: e.target.value })}><option value="">Pick the applicant</option>{data.customers.map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
            <label>Address or place<input value={applying.site || ''} onChange={(e) => setApplying({ ...applying, site: e.target.value })} /></label>
            <label>Details<textarea value={applying.details || ''} onChange={(e) => setApplying({ ...applying, details: e.target.value })} /></label>
            {data.can_edit && <label className="checkbox"><input type="checkbox" checked={applying.invoice !== false} onChange={(e) => setApplying({ ...applying, invoice: e.target.checked })} /> Invoice the application fee now</label>}
            <div className="actions"><button type="button" onClick={() => setApplying(null)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save application'}</button></div>
          </form>
        </Modal>
      )}

      {typeForm && data && (
        <Modal title={typeForm.id ? `Edit ${typeForm.name}` : 'New permit type'} onClose={() => setTypeForm(null)}>
          <form className="stack" onSubmit={saveType}>
            <label>Name<input required autoFocus value={typeForm.name || ''} onChange={(e) => setTypeForm({ ...typeForm, name: e.target.value })} placeholder="Street trading licence" /></label>
            <div className="form-grid">
              <label>Fee<input type="number" min="0" step="0.01" value={typeForm.fee ?? ''} onChange={(e) => setTypeForm({ ...typeForm, fee: e.target.value })} /></label>
              <label>Renewal fee<input type="number" min="0" step="0.01" value={typeForm.renewal_fee ?? ''} onChange={(e) => setTypeForm({ ...typeForm, renewal_fee: e.target.value })} placeholder="Same as fee" /></label>
              <label>Lasts (months)<input type="number" min="1" max="600" value={typeForm.valid_months ?? ''} onChange={(e) => setTypeForm({ ...typeForm, valid_months: e.target.value })} placeholder="Leave empty if it does not expire" /></label>
              <label>Fee goes to fund<select value={typeForm.fund_id || ''} onChange={(e) => setTypeForm({ ...typeForm, fund_id: e.target.value })}><option value="">General income</option>{data.funds.map((f: any) => <option key={f.id} value={f.id}>{f.name}</option>)}</select></label>
            </div>
            <label>Standard conditions<textarea value={typeForm.conditions || ''} onChange={(e) => setTypeForm({ ...typeForm, conditions: e.target.value })} /></label>
            {typeForm.id && <label className="checkbox"><input type="checkbox" checked={typeForm.is_active !== false} onChange={(e) => setTypeForm({ ...typeForm, is_active: e.target.checked })} /> Still offered</label>}
            <p className="muted small">Fees and terms are the ones your organisation sets. Getly does not apply any law for you.</p>
            <div className="actions"><button type="button" onClick={() => setTypeForm(null)}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></div>
          </form>
        </Modal>
      )}

      {deciding && (
        <Modal title={deciding.decision === 'revoke' ? `Revoke ${deciding.number}` : `Decide ${deciding.number}`} onClose={() => setDeciding(null)}>
          <form className="stack" onSubmit={decide}>
            {deciding.decision !== 'revoke' && (
              <label>Decision<select value={deciding.decision} onChange={(e) => setDeciding({ ...deciding, decision: e.target.value })}><option value="approve">Approve</option><option value="reject">Refuse</option></select></label>
            )}
            {deciding.decision === 'approve' && <label>Valid from<input type="date" value={deciding.starts_on || ''} onChange={(e) => setDeciding({ ...deciding, starts_on: e.target.value })} /></label>}
            <label>{deciding.decision === 'approve' ? 'Note (optional)' : 'Reason'}<textarea required={deciding.decision !== 'approve'} value={deciding.note || ''} onChange={(e) => setDeciding({ ...deciding, note: e.target.value })} /></label>
            <div className="actions"><button type="button" onClick={() => setDeciding(null)}>Cancel</button><button className="primary" disabled={busy}>{deciding.decision === 'approve' ? 'Approve' : deciding.decision === 'reject' ? 'Refuse' : 'Revoke'}</button></div>
          </form>
        </Modal>
      )}
    </div>
  );
}
