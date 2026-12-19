import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import { rows, rpc } from '@/lib/db';

export default function FieldContractors() {
  return <AppShell><ContractorsApp /></AppShell>;
}

const OFFER: Record<string, string> = {
  offered: 'Waiting for answer', accepted: 'Accepted', declined: 'Turned down', on_the_way: 'On the way', on_site: 'On site',
  done: 'Done', withdrawn: 'Taken back', expired: 'No answer in time'
};
const BILL: Record<string, string> = { none: '', to_enter: 'Bill to enter', entered: 'Bill entered', rejected: 'Bill rejected' };
const EMPTY = { company: '', contact_name: '', phone: '', email: '', rate: '', rate_unit: 'hour', notes: '', active: true };

// Outside contractors, the jobs offered to them by private link, and private portal links for customers
function ContractorsApp() {
  const manager = !!useAccount()?.isManager;
  const [contractors, setContractors] = useState<any[] | null>(null);
  const [offers, setOffers] = useState<any[]>([]);
  const [links, setLinks] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any | null>(null);
  const [offering, setOffering] = useState<any | null>(null);
  const [jobs, setJobs] = useState<any[]>([]);
  const [customers, setCustomers] = useState<any[]>([]);
  const [linkFor, setLinkFor] = useState('');
  const [linkDays, setLinkDays] = useState('90');
  const [shown, setShown] = useState<{ title: string; link: string } | null>(null);
  const [busy, setBusy] = useState(false);

  const load = async () => {
    try {
      const [c, o] = await Promise.all([rpc('field', 'list_contractors'), rpc('field', 'list_offers')]);
      setContractors(c || []);
      setOffers(o || []);
      if (manager) setLinks((await rpc('field', 'list_portal_links')) || []);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [manager]);
  useEffect(() => {
    if (!manager) return;
    api.get('/api/accounting/customers').then(setCustomers).catch(() => setCustomers([]));
    rows('field', 'jobs', (q: any) => q.not('status', 'in', '(completed,cancelled)').order('created_at', { ascending: false }).limit(200))
      .then(setJobs).catch(() => setJobs([]));
  }, [manager]);

  const run = async (work: () => Promise<void>) => {
    setBusy(true);
    try { await work(); } catch (err: any) { toast.error(err.message); } finally { setBusy(false); }
  };

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      await rpc('field', 'save_contractor', { p_id: editing.id || null, p_data: editing });
      toast.success('Contractor saved');
      setEditing(null);
      await load();
    });
  };

  const offer = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      const result = await rpc('field', 'offer_job', {
        p_job: offering.job_id, p_contractor: offering.contractor_id,
        p_data: { rate: offering.rate, message: offering.message, days: offering.days }
      });
      setOffering(null);
      setShown({ title: `Send this link to ${result.contractor}`, link: `${window.location.origin}/contractor/${result.token}` });
      await load();
    });
  };

  const makeLink = (event: FormEvent) => {
    event.preventDefault();
    if (!linkFor) return;
    run(async () => {
      const result = await rpc('field', 'create_portal_link', { p_customer: linkFor, p_days: Number(linkDays) || 90 });
      setShown({ title: 'Send this link to the customer', link: `${window.location.origin}/portal/field/${result.token}` });
      await load();
    });
  };

  const copy = async (text: string) => {
    try { await navigator.clipboard.writeText(text); toast.success('Link copied'); } catch { toast.error('Copy the link by hand'); }
  };

  return (
    <>
      <FieldNav />
      <div className="page-header">
        <div><h1>Contractors and portals</h1><p className="muted">Offer jobs to outside contractors, and give customers a private page for their visits.</p></div>
        {manager && <button className="button" onClick={() => setEditing({ ...EMPTY })}>Add contractor</button>}
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}

      <section className="card">
        <h2>Contractors</h2>
        {!contractors ? <SkeletonTable rows={3} /> : contractors.length === 0 ? (
          <EmptyState icon="users" title="No contractors yet" line="Add an outside company you send work to." />
        ) : (
          <table className="table">
            <thead><tr><th>Company</th><th>Contact</th><th>Rate</th><th>Jobs done</th><th /></tr></thead>
            <tbody>
              {contractors.map((c) => (
                <tr key={c.id} style={{ opacity: c.active ? 1 : 0.55 }}>
                  <td><strong>{c.company}</strong>{!c.active && <span className="muted"> (not used)</span>}</td>
                  <td>{[c.contact_name, c.phone, c.email].filter(Boolean).join(' · ')}</td>
                  <td>{c.rate != null ? `${c.rate} per ${c.rate_unit}` : ''}</td>
                  <td>{c.jobs_done}</td>
                  <td style={{ textAlign: 'right' }}>
                    {manager && c.active && <button className="button small" onClick={() => setOffering({ contractor_id: c.id, job_id: '', rate: c.rate ?? '', message: '', days: '7' })}>Offer a job</button>}{' '}
                    {manager && <button className="button small ghost" onClick={() => setEditing({ ...c, rate: c.rate ?? '' })}>Edit</button>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>

      <section className="card">
        <h2>Jobs offered</h2>
        {offers.length === 0 ? <p className="muted">No jobs offered yet.</p> : (
          <table className="table">
            <thead><tr><th>Job</th><th>Contractor</th><th>Status</th><th>Their notes</th><th>Bill</th><th /></tr></thead>
            <tbody>
              {offers.map((o) => (
                <tr key={o.id}>
                  <td><strong>{o.job_number}</strong> {o.job_title}<div className="muted">{o.customer}</div></td>
                  <td>{o.contractor}</td>
                  <td>{OFFER[o.status] || o.status}</td>
                  <td>{o.completion_notes || o.reply_note || ''}</td>
                  <td>{o.bill_amount != null ? <>{o.bill_amount}{o.bill_reference ? ` (${o.bill_reference})` : ''}<div className="muted">{BILL[o.bill_status]}</div></> : ''}</td>
                  <td style={{ textAlign: 'right' }}>
                    {manager && ['offered', 'accepted', 'on_the_way', 'on_site', 'expired'].includes(o.status) && o.status !== 'expired' && (
                      <button className="button small ghost" disabled={busy} onClick={() => run(async () => { await rpc('field', 'withdraw_offer', { p_offer: o.id }); await load(); })}>Take back</button>
                    )}
                    {manager && o.bill_status === 'to_enter' && (
                      <>
                        <button className="button small" disabled={busy} onClick={() => run(async () => { await rpc('field', 'mark_contractor_bill', { p_offer: o.id, p_status: 'entered' }); await load(); })}>Mark entered</button>{' '}
                        <button className="button small ghost" disabled={busy} onClick={() => run(async () => { await rpc('field', 'mark_contractor_bill', { p_offer: o.id, p_status: 'rejected' }); await load(); })}>Reject</button>
                      </>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
        <p className="muted">Bills sent by contractors are not posted to the books by themselves. Enter each one as a supplier bill, then mark it entered here.</p>
      </section>

      {manager && (
        <section className="card">
          <h2>Customer portal links</h2>
          <p className="muted">A private page where a customer sees their equipment, visits and what is left on their service agreement, and can ask for a visit. The full link is shown only once.</p>
          <form onSubmit={makeLink} style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
            <label>Customer<select value={linkFor} onChange={(e) => setLinkFor(e.target.value)} required>
              <option value="">Choose a customer</option>
              {customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select></label>
            <label>Works for (days)<input type="number" min={1} max={365} value={linkDays} onChange={(e) => setLinkDays(e.target.value)} /></label>
            <button className="button" disabled={busy || !linkFor}>Make link</button>
          </form>
          {links.length > 0 && (
            <table className="table" style={{ marginTop: 12 }}>
              <thead><tr><th>Customer</th><th>Starts with</th><th>Works until</th><th>Last opened</th><th>State</th><th /></tr></thead>
              <tbody>
                {links.map((l) => (
                  <tr key={l.id}>
                    <td>{l.customer}</td><td><code>{l.hint}…</code></td><td>{formatDate(l.expires_at)}</td>
                    <td>{l.last_used_at ? formatDate(l.last_used_at) : 'Never'}</td>
                    <td>{l.state === 'live' ? 'Working' : l.state === 'off' ? 'Turned off' : 'Expired'}</td>
                    <td style={{ textAlign: 'right' }}>{l.state === 'live' && (
                      <button className="button small ghost" disabled={busy} onClick={() => run(async () => { await rpc('field', 'revoke_portal_link', { p_link: l.id }); await load(); })}>Turn off</button>
                    )}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </section>
      )}

      {editing && (
        <Modal title={editing.id ? 'Edit contractor' : 'Add contractor'} onClose={() => setEditing(null)}>
          <form onSubmit={save} style={{ display: 'grid', gap: 10 }}>
            <label>Company<input value={editing.company} maxLength={200} required onChange={(e) => setEditing({ ...editing, company: e.target.value })} /></label>
            <label>Contact name<input value={editing.contact_name || ''} maxLength={200} onChange={(e) => setEditing({ ...editing, contact_name: e.target.value })} /></label>
            <label>Phone<input value={editing.phone || ''} maxLength={40} onChange={(e) => setEditing({ ...editing, phone: e.target.value })} /></label>
            <label>Email<input type="email" value={editing.email || ''} maxLength={254} onChange={(e) => setEditing({ ...editing, email: e.target.value })} /></label>
            <div style={{ display: 'flex', gap: 8 }}>
              <label>Rate<input type="number" min={0} step="0.01" value={editing.rate} onChange={(e) => setEditing({ ...editing, rate: e.target.value })} /></label>
              <label>Per<select value={editing.rate_unit} onChange={(e) => setEditing({ ...editing, rate_unit: e.target.value })}><option value="hour">hour</option><option value="job">job</option></select></label>
            </div>
            <label>Notes<textarea value={editing.notes || ''} maxLength={2000} onChange={(e) => setEditing({ ...editing, notes: e.target.value })} /></label>
            {editing.id && <label><input type="checkbox" checked={editing.active} onChange={(e) => setEditing({ ...editing, active: e.target.checked })} /> Still used</label>}
            <button className="button" disabled={busy}>Save</button>
          </form>
        </Modal>
      )}

      {offering && (
        <Modal title="Offer a job" onClose={() => setOffering(null)}>
          <form onSubmit={offer} style={{ display: 'grid', gap: 10 }}>
            <label>Job<select value={offering.job_id} required onChange={(e) => setOffering({ ...offering, job_id: e.target.value })}>
              <option value="">Choose an open job</option>
              {jobs.map((j) => <option key={j.id} value={j.id}>{j.title} · {j.customer_name}</option>)}
            </select></label>
            <label>Rate<input type="number" min={0} step="0.01" value={offering.rate} onChange={(e) => setOffering({ ...offering, rate: e.target.value })} /></label>
            <label>Message<textarea maxLength={1000} value={offering.message} onChange={(e) => setOffering({ ...offering, message: e.target.value })} /></label>
            <label>Answer within (days)<input type="number" min={1} max={60} value={offering.days} onChange={(e) => setOffering({ ...offering, days: e.target.value })} /></label>
            <button className="button" disabled={busy}>Make offer link</button>
          </form>
        </Modal>
      )}

      {shown && (
        <Modal title={shown.title} onClose={() => setShown(null)}>
          <p className="muted">This link is shown only once. Anyone with it can open the page, so send it only to the right person.</p>
          <input readOnly value={shown.link} onFocus={(e) => e.target.select()} style={{ width: '100%' }} />
          <div style={{ marginTop: 10 }}><button className="button" onClick={() => copy(shown.link)}>Copy link</button></div>
        </Modal>
      )}
    </>
  );
}
