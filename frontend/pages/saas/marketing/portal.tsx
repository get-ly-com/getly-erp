import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import { PageHead, Facts, rowOpener } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { dateTimeText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

export default function PortalStaff() {
  return <AppShell><PortalApp /></AppShell>;
}

type User = { id: string; kind: 'customer' | 'supplier'; name: string; email: string; status: 'active' | 'disabled'; customer: string | null; contact: string | null; vendor: string | null; invited_at: string; invite_sent_at: string | null; last_login_at: string | null };
type Party = { id: string; name: string; email: string | null; customer_id?: string | null };
type Data = {
  settings: { key: string; enabled: boolean; welcome: string | null; url: string };
  email_connected: boolean; is_demo: boolean; role: string; users: User[]; customers: Party[]; contacts: Party[]; vendors: Party[];
};

function PortalApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [inviting, setInviting] = useState(false);
  const [peek, setPeek] = useState<any>(null);
  const [welcome, setWelcome] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Data>('marketing', 'portal_overview');
      setData(d);
      setWelcome(d.settings.welcome || '');
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const link = data ? `${typeof window !== 'undefined' ? window.location.origin : ''}/portal?c=${data.settings.key}` : '';

  const preview = (user: User) => run(async () => {
    // Opened first, so the browser doesn't treat it as a pop-up
    const tab = window.open('about:blank', '_blank');
    try {
      const token = await rpc<string>('marketing', 'portal_preview', { p_user: user.id });
      const url = `/portal/verify?t=${token}`;
      if (tab) tab.location.href = url; else window.location.href = url;
    } catch (err: any) {
      tab?.close();
      toast.error('Couldn’t open the preview', { detail: err.message });
    }
  });

  const setStatus = (user: User, status: 'active' | 'disabled') => run(async () => {
    try {
      await rpc('marketing', 'portal_set_status', { p_user: user.id, p_status: status });
      toast.info(status === 'disabled' ? 'Access turned off' : 'Access turned on', { detail: status === 'disabled' ? `${user.name} is signed out and can’t sign in.` : `${user.name} can sign in again.` });
      load();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  const resend = (user: User) => run(async () => {
    try {
      await rpc('marketing', 'portal_resend_invite', { p_user: user.id });
      toast.success('Invitation sent', { detail: `To ${user.email}` });
      load();
    } catch (err: any) { toast.error('The invitation didn’t go out', { detail: err.message }); }
  });

  const remove = (user: User) => run(async () => {
    if (!window.confirm(`Remove portal access for ${user.name}? Their invoices and records stay as they are.`)) return;
    try {
      await rpc('marketing', 'portal_remove', { p_user: user.id });
      toast.info('Removed');
      load();
    } catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
  });

  const saveSettings = (enabled: boolean) => run(async () => {
    try {
      await rpc('marketing', 'portal_save_settings', { p_data: { enabled, welcome } });
      toast.success(enabled ? 'Portal saved' : 'Portal turned off', { detail: enabled ? undefined : 'Everyone is signed out.' });
      load();
    } catch (err: any) { toast.error('Couldn’t save', { detail: err.message }); }
  });

  const copy = async () => {
    try {
      await navigator.clipboard.writeText(link);
      toast.success('Link copied');
    } catch {
      toast.info('Copy the link from the box');
    }
  };

  const head = (
    <PageHead title="Customer and supplier portal" line="Customers see their invoices and statements, pay online and ask for help. Suppliers see orders, bills and when they’ll be paid. They sign in with a one-time email link, no password.">
      {canEdit && <button className="primary" onClick={() => setInviting(true)}>New portal user</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<div className="card"><EmptyState icon="error" title="The portal didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div></div>;
  if (!data) return <div className="stack"><MarketingNav />{head}<SkeletonTable rows={4} columns={5} /></div>;

  return (
    <div className="stack">
      <MarketingNav />
      {head}
      {data.is_demo && <p className="notice">This is the demo account, so no emails go out. Use View as to see the portal exactly as that customer or supplier would.</p>}
      {!data.is_demo && !data.email_connected && <p className="notice">Email sending isn’t connected yet, so sign-in links can’t be emailed. View as still works.</p>}

      <div className={m.grid}>
        <section className="card">
          <h3 className={m.title}>Portal link <span className={`badge ${data.settings.enabled ? 'active' : 'inactive'}`}>{data.settings.enabled ? 'On' : 'Off'}</span></h3>
          <div className={m.linkBox}><code>{link}</code><button className="small" onClick={copy}><Icon name="copy" size={14} /> Copy</button></div>
          <p className={m.hint}>Put it on your website or invoices. People can only sign in if you’ve added them below.</p>
        </section>
        <section className="card">
          <h3 className={m.title}>Welcome note</h3>
          <fieldset disabled={!account?.isManager || busy} className={m.fields}>
            <textarea rows={3} maxLength={500} value={welcome} onChange={(e) => setWelcome(e.target.value)} placeholder="See your invoices and statements, pay online, and ask us anything." />
          </fieldset>
          {account?.isManager && (
            <div className="form-actions">
              <button className="primary" onClick={() => saveSettings(true)} disabled={busy}>Save</button>
              <button onClick={() => saveSettings(!data.settings.enabled)} disabled={busy}>{data.settings.enabled ? 'Turn portal off' : 'Turn portal on'}</button>
            </div>
          )}
        </section>
      </div>

      {data.users.length === 0 ? (
        <div className="card"><EmptyState icon="contact" title="Nobody has portal access yet" line="Add a customer or supplier. They get an email telling them how to sign in."
          action={canEdit ? { label: 'New portal user', onClick: () => setInviting(true) } : undefined} /></div>
      ) : (
        <><div className="card table-wrap"><table>
          <thead><tr><th>Person</th><th>Account</th><th>Status</th><th>Last signed in</th><th /></tr></thead>
          <tbody>{data.users.map((u) => (
            <tr key={u.id} {...rowOpener(() => setPeek(u))} tabIndex={0} aria-label={`Open ${u.name}`} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setPeek(u); } }}>
              <td><div className={m.who}><strong>{u.name}</strong><span>{u.email}</span></div></td>
              <td>{u.kind === 'supplier' ? <>Supplier · {u.vendor}</> : <>Customer · {u.customer || u.contact}</>}</td>
              <td><span className={`badge ${u.status === 'active' ? 'active' : 'inactive'}`}>{u.status === 'active' ? 'Can sign in' : 'Turned off'}</span>
                <div className="muted small">{u.invite_sent_at ? `Invited ${dateTimeText(u.invite_sent_at)}` : `Added ${dateTimeText(u.invited_at)}`}</div></td>
              <td>{u.last_login_at ? dateTimeText(u.last_login_at) : <span className="muted">Not yet</span>}</td>
              <td className="row-actions">
                <button className="small always" onClick={() => preview(u)} disabled={busy} title="A read-only look, without signing in as them">View as</button>
                {canEdit && u.status === 'active' && !data.is_demo && data.email_connected && <button className="small ghost" onClick={() => resend(u)} disabled={busy}>Invite again</button>}
                {canEdit && <button className="small ghost" onClick={() => setStatus(u, u.status === 'active' ? 'disabled' : 'active')} disabled={busy}>{u.status === 'active' ? 'Turn off' : 'Turn on'}</button>}
                {canEdit && <button className="small ghost" aria-label="Remove" onClick={() => remove(u)} disabled={busy}><Icon name="x" size={14} /></button>}
              </td>
            </tr>
          ))}</tbody>
        </table></div>
        <Drawer open={!!peek} title={peek?.name} subtitle={peek?.email} onClose={() => setPeek(null)}
          footer={peek ? <button className="primary" onClick={() => { preview(peek); setPeek(null); }} disabled={busy}>View as</button> : undefined}>
          {peek && <Facts items={[
            ['Account', peek.kind === 'supplier' ? `Supplier · ${peek.vendor}` : `Customer · ${peek.customer || peek.contact}`],
            ['Status', peek.status === 'active' ? 'Can sign in' : 'Turned off'],
            ['Invited', peek.invite_sent_at ? dateTimeText(peek.invite_sent_at) : null],
            ['Added', dateTimeText(peek.invited_at)],
            ['Last signed in', peek.last_login_at ? dateTimeText(peek.last_login_at) : 'Not yet'],
          ]} />}
        </Drawer></>
      )}

      {inviting && <InviteModal data={data} onClose={() => setInviting(false)} onDone={() => { setInviting(false); load(); }} />}
    </div>
  );
}

function InviteModal({ data, onClose, onDone }: { data: Data; onClose: () => void; onDone: () => void }) {
  const [kind, setKind] = useState<'customer' | 'supplier'>('customer');
  const [pick, setPick] = useState('');
  const [email, setEmail] = useState('');
  const [name, setName] = useState('');
  const [send, setSend] = useState(true);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const taken = useMemo(() => new Set(data.users.map((u) => u.email.toLowerCase())), [data.users]);

  const options = kind === 'supplier'
    ? data.vendors.map((v) => ({ value: `vendor:${v.id}`, label: v.name, email: v.email, name: v.name }))
    : [
      ...data.contacts.map((c) => ({ value: `contact:${c.id}`, label: `${c.name} (contact)`, email: c.email, name: c.name })),
      ...data.customers.map((c) => ({ value: `customer:${c.id}`, label: `${c.name} (customer account)`, email: c.email, name: c.name }))
    ];

  const choose = (value: string) => {
    setPick(value);
    const option = options.find((o) => o.value === value);
    setEmail(option?.email || '');
    setName(option?.name || '');
  };

  const submit = (e: FormEvent) => {
    e.preventDefault();
    const [type, id] = pick.split(':');
    run(async () => {
      try {
        const result = await rpc<{ emailed: boolean }>('marketing', 'portal_invite', {
          p_data: { kind, [`${type}_id`]: id, email, name, send }
        });
        toast.success('Portal access added', { detail: result.emailed ? `${email} has an email with the link.` : 'No email was sent. Share the portal link with them yourself, or use View as.' });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };

  const duplicate = email && taken.has(email.trim().toLowerCase());
  const linked = kind === 'customer' && pick.startsWith('contact:') && !data.contacts.find((c) => `contact:${c.id}` === pick)?.customer_id;

  return (
    <Modal title="New portal user" onClose={onClose}>
      <form onSubmit={submit} className={m.fields}>
        <div className={m.chips} role="group" aria-label="Kind">
          <button type="button" aria-pressed={kind === 'customer'} onClick={() => { setKind('customer'); setPick(''); setEmail(''); setName(''); }}>Customer</button>
          <button type="button" aria-pressed={kind === 'supplier'} onClick={() => { setKind('supplier'); setPick(''); setEmail(''); setName(''); }}>Supplier</button>
        </div>
        <label>{kind === 'supplier' ? 'Supplier' : 'Contact or customer'}
          <select value={pick} onChange={(e) => choose(e.target.value)} required>
            <option value="">Choose…</option>
            {options.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
          </select>
        </label>
        {linked && <span className={m.hint}>This contact isn’t linked to a customer account, so they’ll see their support requests but no invoices.</span>}
        <label>Signs in with<input type="email" required maxLength={254} value={email} onChange={(e) => setEmail(e.target.value)} aria-invalid={duplicate ? 'true' : undefined} />
          {duplicate && <span className={m.hint} style={{ color: 'var(--danger)' }}>This email already has portal access.</span>}</label>
        <label>Name<input maxLength={200} value={name} onChange={(e) => setName(e.target.value)} /></label>
        <label className={m.check}><input type="checkbox" checked={send} onChange={(e) => setSend(e.target.checked)} /> Email them the portal link</label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button className="primary" disabled={busy || !pick || Boolean(duplicate)}>Add</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
