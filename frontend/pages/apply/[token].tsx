import { FormEvent, useState } from 'react';
import { fmtDate, fmtMoney, publicRpc, PublicShell, usePublicData } from '@/components/PublicPage';

// Online permit and licence applications, with the fee paid online, and a status check.
export default function ApplyPage() {
  const { token, data, error } = usePublicData<any>('ps_permit_portal');
  const [form, setForm] = useState<any>({});
  const [done, setDone] = useState<any | null>(null);
  const [check, setCheck] = useState<any>({});
  const [status, setStatus] = useState<any | null>(null);
  const [note, setNote] = useState('');
  const type = data?.types.find((t: any) => t.id === form.type_id);

  const apply = async (e: FormEvent) => {
    e.preventDefault();
    try { setDone(await publicRpc('ps_permit_portal_apply', { p_token: token, p_data: form })); setNote(''); } catch (err: any) { setNote(err.message); }
  };
  const lookup = async (e: FormEvent) => {
    e.preventDefault();
    try { setStatus(await publicRpc('ps_permit_portal_status', { p_token: token, p_number: check.number, p_email: check.email })); setNote(''); } catch (err: any) { setNote(err.message); }
  };
  const STATUS: Record<string, string> = { applied: 'Received, waiting for a decision', approved: 'Approved', rejected: 'Refused', expired: 'Expired', renewed: 'Renewed', revoked: 'Revoked' };

  return (
    <PublicShell title={data ? `${data.organisation}: apply for a permit` : 'Apply for a permit'} error={error} loading={!data}>
      {data && (
        <div className="stack">
          <header><p className="muted small">{data.organisation}</p><h1>Apply for a permit or licence</h1></header>
          {done ? (
            <div className="card">
              <h2>Application {done.number} received</h2>
              <p>Keep this number. You can check progress below with it and your email.</p>
              {Number(done.fee) > 0 && (done.pay_token
                ? <a className="button primary" href={`/pay/${done.pay_token}`}>Pay the fee of {fmtMoney(done.fee, data.currency)} now</a>
                : <p className="small">The fee of {fmtMoney(done.fee, data.currency)} is on invoice {done.invoice}. We will send it to you.</p>)}
            </div>
          ) : (
            <form className="card" onSubmit={apply}>
              <label>What do you need?<select required value={form.type_id || ''} onChange={(e) => setForm({ ...form, type_id: e.target.value })}><option value="">Choose…</option>
                {data.types.map((t: any) => <option key={t.id} value={t.id}>{t.name} · {Number(t.fee) > 0 ? fmtMoney(t.fee, data.currency) : 'no fee'}</option>)}</select></label>
              {type && <p className="small muted">{type.valid_months ? `Valid for ${type.valid_months} months. ` : ''}{type.conditions}</p>}
              <label>Your name<input required value={form.name || ''} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
              <label>Email<input required type="email" value={form.email || ''} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>
              <label>Phone<input value={form.phone || ''} onChange={(e) => setForm({ ...form, phone: e.target.value })} /></label>
              <label>Your address<input value={form.address || ''} onChange={(e) => setForm({ ...form, address: e.target.value })} /></label>
              <label>Address or place the permit is for<input required value={form.site || ''} onChange={(e) => setForm({ ...form, site: e.target.value })} /></label>
              <label>Details<textarea rows={4} value={form.details || ''} onChange={(e) => setForm({ ...form, details: e.target.value })} /></label>
              <button className="primary">Apply</button>
            </form>
          )}
          <form className="card" onSubmit={lookup}>
            <h2>Check an application</h2>
            <div className="form-grid">
              <label>Application number<input required value={check.number || ''} onChange={(e) => setCheck({ ...check, number: e.target.value })} placeholder="PMT-00012" /></label>
              <label>Email<input required type="email" value={check.email || ''} onChange={(e) => setCheck({ ...check, email: e.target.value })} /></label>
            </div>
            <button>Check</button>
            {status && (
              <div className="small">
                <p><strong>{status.number} · {status.type}</strong> · {STATUS[status.status] || status.status}</p>
                {status.expires_on && <p>Valid {fmtDate(status.starts_on)} to {fmtDate(status.expires_on)}</p>}
                {status.note && <p>{status.note}</p>}
                {status.inspections.map((i: any, k: number) => <p key={k}>{i.kind}: {fmtDate(i.scheduled_on)} ({i.status})</p>)}
                {!status.paid && status.pay_token && <a className="button primary small" href={`/pay/${status.pay_token}`}>Pay the fee</a>}
              </div>
            )}
          </form>
          {note && <p className="error">{note}</p>}
        </div>
      )}
    </PublicShell>
  );
}
