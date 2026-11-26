import { FormEvent, useCallback, useEffect, useRef, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import MarketingNav from '@/components/MarketingNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// SMS campaigns through the company's own Twilio account. You pay Twilio per text; Get-ly adds nothing.
// Only numbers that agreed to texts get them, every text says how to stop, and STOP replies opt out.

export default function SmsPage() {
  return <AppShell><SmsApp /></AppShell>;
}

type Connection = {
  saved: boolean; mode: 'test' | 'live'; account_sid: string | null; from_number: string | null; messaging_service_sid: string | null;
  has_token: boolean; country_code: string | null; currency: string; rate: number | null;
};
type Campaign = {
  id: string; name: string; body: string; tag_id: string | null; status: 'draft' | 'sending' | 'sent'; mode: string | null; created_at: string;
  launched_at: string | null; total: number; queued: number; sent: number; delivered: number; failed: number; skipped: number; segments: number;
};
type Overview = {
  role: string; connection: Connection; consent: { opted_in: number; opted_out: number };
  campaigns: Campaign[]; tags: { id: string; name: string }[];
};
type Consent = { phone: string; name: string | null; status: 'opted_in' | 'opted_out'; source: string; changed_at: string };

const when = (value?: string | null) =>
  value ? new Date(value).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : '-';
const money = (value: number | null | undefined, currency: string) => {
  try { return new Intl.NumberFormat(undefined, { style: 'currency', currency, maximumFractionDigits: 4 }).format(Number(value || 0)); }
  catch { return `${Number(value || 0).toFixed(2)} ${currency}`; }
};

async function sendBatch() {
  const [{ data: session }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch('/api/sms/send', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session.session?.access_token || ''}` },
    body: JSON.stringify({ tenant })
  });
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new Error(json?.error || 'Sending didn’t start. Please try again.');
  return json as { sent: number; failed: number };
}

function SmsApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const admin = account?.isManager === true;
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Partial<Campaign> | null>(null);
  const [viewing, setViewing] = useState<string | null>(null);
  const [view, setView] = useState<'all' | 'draft' | 'sent'>('all');
  const { busy, run } = useSubmit();
  const sending = useRef(false);

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('marketing', 'sms_overview')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  // While a campaign is going out and this page is open, send a batch every few seconds.
  // pg_cron does the same every minute, so closing the page doesn't stop it.
  const active = !!data?.campaigns.some((c) => c.status === 'sending');
  useEffect(() => {
    if (!active) return undefined;
    const timer = setInterval(async () => {
      if (sending.current) return;
      sending.current = true;
      try { await sendBatch(); } catch { /* the cron job keeps going */ } finally { sending.current = false; load(); }
    }, 5000);
    return () => clearInterval(timer);
  }, [active, load]);

  const launch = (c: Campaign) => run(async () => {
    try {
      const a = await rpc<{ opted_in: number; estimate: number | null; currency: string }>('marketing', 'sms_audience', { p_tag: c.tag_id });
      const live = data?.connection.mode === 'live';
      const cost = a.estimate != null ? ` About ${money(a.estimate, a.currency)} at Twilio, more if a text is long enough to split.` : '';
      if (!(await confirmDialog(`${live ? 'Send' : 'Simulate'} "${c.name}" to ${a.opted_in} opted-in ${a.opted_in === 1 ? 'number' : 'numbers'}?${live ? cost : ' Test mode: nobody gets a text.'}`))) return;
      const r = await rpc<{ queued: number; mode: string }>('marketing', 'sms_launch_campaign', { p_id: c.id });
      toast.success(r.mode === 'live' ? 'Sending' : 'Simulating', { detail: `${r.queued} texts queued.` });
      sendBatch().catch(() => undefined).finally(load);
      load();
    } catch (err: any) { toast.error('Didn’t send', { detail: err.message }); }
  });

  const remove = (c: Campaign) => run(async () => {
    if (!(await confirmDialog(`Delete the draft "${c.name}"?`))) return;
    try { await rpc('marketing', 'sms_delete_campaign', { p_id: c.id }); toast.info('Draft deleted'); load(); }
    catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
  });

  const head = (
    <PageHead title="SMS" line="Text messages through your own Twilio account. You pay Twilio for each text you send.">
      {canEdit && data && <button className="primary" onClick={() => setEditing({})}>New text campaign</button>}
    </PageHead>
  );
  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="SMS didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonTable rows={5} columns={5} /></div>;

  const c = data.connection;
  const kindOf = (k: Campaign) => (k.status === 'draft' ? 'draft' : 'sent');
  const shown = data.campaigns.filter((k) => view === 'all' || kindOf(k) === view);
  const drafts = data.campaigns.filter((k) => k.status === 'draft').length;
  const sentTotal = data.campaigns.reduce((n, k) => n + (k.sent || 0), 0);
  const delivered = data.campaigns.reduce((n, k) => n + (k.delivered || 0), 0);
  const failing = data.campaigns.filter((k) => k.sent > 0 && k.failed / k.sent >= 0.05);
  const tagName = (id: string | null) => (id ? data.tags.find((t) => t.id === id)?.name || 'removed tag' : 'Everyone opted in');

  return (
    <div className="stack">
      <MarketingNav />
      {head}
      {c.mode !== 'live' && <p className="notice">Test mode: campaigns are simulated and nobody gets a text. {admin ? 'Connect Twilio below and switch to live when you are ready.' : 'An owner or admin can switch to live.'}</p>}

      <div className="stats">
        <Stat label="Opted in" value={data.consent.opted_in.toLocaleString()} note={`${data.consent.opted_out.toLocaleString()} opted out`} />
        <Stat label="Delivered" value={sentTotal ? `${Math.round((delivered / sentTotal) * 100)}%` : '-'} note={`${delivered.toLocaleString()} of ${sentTotal.toLocaleString()} sent`}
          tone={sentTotal ? (delivered / sentTotal < 0.9 ? 'warn' : 'good') : undefined} />
        <Stat label="Campaigns" value={data.campaigns.length.toLocaleString()} note={`${drafts} drafts`} />
        <Stat label="Price per text" value={c.rate != null ? money(c.rate, c.currency) : '-'} note={c.rate != null ? 'Set under Connection' : 'Add it under Connection to see costs'} />
      </div>

      {(failing.length > 0 || drafts > 0) && (
        <section className="card" aria-labelledby="sms-next">
          <h2 id="sms-next" className={m.title}>Needs your attention</h2>
          <ul className={m.attention}>
            {failing.map((k) => (
              <li key={k.id}><span><span className="badge warn">Failures</span> <strong>{k.name}</strong>: {k.failed.toLocaleString()} of {k.sent.toLocaleString()} texts failed.</span>
                <button type="button" className="ghost" onClick={() => setViewing(k.id)}>See why<span className="sr-only">: {k.name}</span></button></li>
            ))}
            {drafts > 0 && <li><span>{drafts} {drafts === 1 ? 'draft hasn’t' : 'drafts haven’t'} been sent yet.</span>
              <button type="button" className="ghost" onClick={() => setView('draft')}>Show drafts</button></li>}
          </ul>
        </section>
      )}

      <section className="card">
        <div className={m.row} style={{ justifyContent: 'space-between', marginBottom: 'var(--s-3)' }}>
          <h2 className={m.title} style={{ margin: 0 }}>Campaigns</h2>
          {data.campaigns.length > 0 && <Segmented label="Filter text campaigns" size="sm" value={view} onChange={setView} options={[
            { value: 'all', label: `All ${data.campaigns.length}` }, { value: 'draft', label: `Drafts ${drafts}` }, { value: 'sent', label: `Sent ${data.campaigns.length - drafts}` }
          ]} />}
        </div>
        <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'campaign' : 'campaigns'} shown</p>
        {data.campaigns.length === 0 ? (
          <EmptyState icon="chat" title="No text campaigns yet" line="Write a short message, pick who gets it, and send. Only opted-in numbers get it."
            action={canEdit ? { label: 'New text campaign', onClick: () => setEditing({}) } : undefined} compact />
        ) : shown.length === 0 ? (
          <EmptyState compact icon="chat" title="Nothing with this status" action={{ label: 'Clear filter', onClick: () => setView('all') }} />
        ) : (
          <div className="table-wrap">
            <table>
              <caption className="sr-only">Text campaigns</caption>
              <thead><tr><th scope="col">Campaign</th><th scope="col" className={m.hideSm}>Who</th><th scope="col">Status</th><th scope="col" className={`num ${m.hideSm}`}>Sent</th><th scope="col" className="num">Delivered</th><th scope="col" className={`num ${m.hideSm}`}>Failed</th><th scope="col" className={`num ${m.hideSm}`}>Parts</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {shown.map((k) => (
                  <tr key={k.id}>
                    <td className="wrap"><strong>{k.name}</strong><div className="muted small">{k.body.length > 80 ? `${k.body.slice(0, 80)}…` : k.body}</div></td>
                    <td className={`small ${m.hideSm}`}>{tagName(k.tag_id)}</td>
                    <td>
                      <span className={`badge ${k.status === 'sent' ? 'paid' : k.status === 'sending' ? 'pending' : ''}`}>{k.status === 'draft' ? 'Draft' : k.status === 'sending' ? `Sending, ${k.queued} left` : 'Sent'}</span>
                      {k.mode === 'test' && <span className="muted small"> simulated</span>}
                    </td>
                    <td className={`num ${m.hideSm}`}>{k.sent}</td>
                    <td className="num">{k.delivered}</td>
                    <td className={`num ${m.hideSm}`}>{k.failed}{k.skipped ? <span className="muted small"> +{k.skipped} skipped</span> : ''}</td>
                    <td className={`num ${m.hideSm}`}>{k.segments}</td>
                    <td className="row-actions">
                      {k.status === 'draft' && canEdit ? <>
                        <button className="small" disabled={busy} onClick={() => launch(k)} aria-label={`Send ${k.name}`}>Send</button>{' '}
                        <button className="small" onClick={() => setEditing(k)} aria-label={`Edit ${k.name}`}>Edit</button>{' '}
                        <button className="small ghost" disabled={busy} onClick={() => remove(k)} aria-label={`Delete ${k.name}`}>Delete</button>
                      </> : <button className="small" onClick={() => setViewing(k.id)} aria-label={`Details for ${k.name}`}>Details</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <div className={m.grid}>
        <ConsentCard canEdit={canEdit} admin={admin} onChanged={load} />
        <ConnectionCard connection={c} admin={admin} onSaved={load} />
      </div>

      {editing && <CampaignForm campaign={editing} tags={data.tags} onClose={() => setEditing(null)} onSaved={load} />}
      {viewing && <CampaignDetail id={viewing} onClose={() => setViewing(null)} />}
    </div>
  );
}

function CampaignForm({ campaign, tags, onClose, onSaved }: { campaign: Partial<Campaign>; tags: Overview['tags']; onClose: () => void; onSaved: () => void }) {
  const [name, setName] = useState(campaign.name || '');
  const [body, setBody] = useState(campaign.body || '');
  const [tag, setTag] = useState(campaign.tag_id || '');
  const [reach, setReach] = useState<number | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    let live = true;
    rpc<{ opted_in: number }>('marketing', 'sms_audience', { p_tag: tag || null }).then((a) => live && setReach(a.opted_in)).catch(() => live && setReach(null));
    return () => { live = false; };
  }, [tag]);
  const preview = `${body.trim().replace(/\{name\}/g, 'Sam')}${/\bstop\b/i.test(body) ? '' : '\nReply STOP to opt out'}`;
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('marketing', 'sms_save_campaign', { p_id: campaign.id || null, p_name: name, p_body: body, p_tag: tag || null });
        toast.success(campaign.id ? 'Saved' : 'Draft made', { detail: 'Press Send on the list when you are ready.' });
        onSaved(); onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={campaign.id ? `Edit ${campaign.name}` : 'New text campaign'} onClose={onClose}>
      <form onSubmit={submit} className={m.fields}>
        <label>Name<input required maxLength={120} value={name} onChange={(e) => setName(e.target.value)} placeholder="Only your team sees this" /></label>
        <label>Message
          <textarea required rows={4} maxLength={1000} value={body} onChange={(e) => setBody(e.target.value)} placeholder="Hi {name}, our winter sale starts today: 20% off everything." />
          <span className={m.hint}>Type {'{name}'} for the person’s first name. “Reply STOP to opt out” is added for you. {preview.length} characters.</span>
        </label>
        <label>Who gets it
          <select value={tag} onChange={(e) => setTag(e.target.value)}>
            <option value="">Everyone who opted in</option>
            {tags.map((t) => <option key={t.id} value={t.id}>CRM contacts tagged {t.name}</option>)}
          </select>
          <span className={m.hint}>{reach == null ? '' : `${reach} opted-in ${reach === 1 ? 'number' : 'numbers'}.`} Numbers that haven’t agreed to texts are never included.</span>
        </label>
        <div className="card" style={{ whiteSpace: 'pre-wrap', background: 'var(--surface-2, transparent)' }}><span className="muted small">Preview</span><br />{preview}</div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button className="primary" disabled={busy}>{campaign.id ? 'Save' : 'Make draft'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function CampaignDetail({ id, onClose }: { id: string; onClose: () => void }) {
  const [d, setD] = useState<any>(null);
  const [error, setError] = useState('');
  const fetchOne = () => { setError(''); rpc('marketing', 'sms_campaign', { p_id: id }).then(setD).catch((err) => setError(err.message)); };
  useEffect(fetchOne, [id]);
  return (
    <Modal title={d?.campaign?.name || 'Campaign'} onClose={onClose}>
      {error ? <ErrorNotice message={error} onRetry={fetchOne} /> : !d ? <SkeletonTable rows={4} columns={3} /> : (
        <div className="stack">
          <div className="card" style={{ whiteSpace: 'pre-wrap' }}>{d.preview}</div>
          <div className="table-wrap">
            <table>
              <thead><tr><th scope="col">Number</th><th scope="col">Status</th><th scope="col">Sent</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {d.messages.map((x: any) => (
                  <tr key={x.phone}>
                    <td>{x.phone}{x.name && <div className="muted small">{x.name}</div>}</td>
                    <td><span className={`badge ${x.status === 'delivered' ? 'paid' : x.status === 'failed' ? 'overdue' : x.status === 'skipped' ? 'void' : 'pending'}`}>{x.status}</span>{x.simulated && <span className="muted small"> simulated</span>}</td>
                    <td className="small">{when(x.sent_at)}</td>
                    <td className="wrap small muted">{x.error}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}
    </Modal>
  );
}

function ConsentCard({ canEdit, admin, onChanged }: { canEdit: boolean; admin: boolean; onChanged: () => void }) {
  const [rows, setRows] = useState<Consent[] | null>(null);
  const [search, setSearch] = useState('');
  const [phone, setPhone] = useState('');
  const [name, setName] = useState('');
  const [agreed, setAgreed] = useState(false);
  const [paste, setPaste] = useState('');
  const [importing, setImporting] = useState(false);
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try { setRows(await rpc<Consent[]>('marketing', 'sms_list_consents', { p_status: null, p_search: search || null })); } catch { setRows([]); }
  }, [search]);
  useEffect(() => { const t = setTimeout(load, 250); return () => clearTimeout(t); }, [load]);

  const add = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('marketing', 'sms_set_consent', { p_phone: phone, p_status: 'opted_in', p_name: name || null, p_source: 'manual' });
        toast.success('Added', { detail: 'This number can now get your texts.' });
        setPhone(''); setName(''); setAgreed(false); load(); onChanged();
      } catch (err: any) { toast.error('Not added', { detail: err.message }); }
    });
  };
  const setStatus = (r: Consent, status: 'opted_in' | 'opted_out') => run(async () => {
    try { await rpc('marketing', 'sms_set_consent', { p_phone: r.phone, p_status: status, p_name: null, p_source: 'manual' }); load(); onChanged(); }
    catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });
  const doImport = () => run(async () => {
    const list = paste.split(/\r?\n/).map((line) => line.trim()).filter(Boolean).map((line) => {
      const [p, ...rest] = line.split(/[,;\t]/);
      return { phone: p.trim(), name: rest.join(' ').trim() };
    });
    if (!list.length) return;
    try {
      const r = await rpc<{ saved: number; invalid: number; opt_outs_kept: number }>('marketing', 'sms_import_consents', { p_rows: list, p_source: 'import' });
      toast.success(`${r.saved} numbers saved`, { detail: [r.invalid ? `${r.invalid} weren’t valid numbers` : '', r.opt_outs_kept ? `${r.opt_outs_kept} had opted out and stay out` : ''].filter(Boolean).join('. ') || undefined });
      setPaste(''); setImporting(false); load(); onChanged();
    } catch (err: any) { toast.error('Import didn’t work', { detail: err.message }); }
  });

  return (
    <section className="card">
      <h3 className={m.title}>Who agreed to texts</h3>
      {canEdit && (
        <form onSubmit={add} className={m.fields}>
          <div className={m.row}>
            <label className={m.grow}>Phone<input required value={phone} onChange={(e) => setPhone(e.target.value)} placeholder="+1 415 555 0100" /></label>
            <label className={m.grow}>Name<input value={name} maxLength={200} onChange={(e) => setName(e.target.value)} placeholder="Optional" /></label>
          </div>
          <label className={m.check}><input type="checkbox" checked={agreed} onChange={(e) => setAgreed(e.target.checked)} /> This person agreed to get marketing texts from us</label>
          <div className="form-actions">
            <button className="primary" disabled={busy || !agreed}>Add number</button>
            <button type="button" onClick={() => setImporting(!importing)}>{importing ? 'Close import' : 'Import a list'}</button>
          </div>
        </form>
      )}
      {importing && (
        <div className={m.fields}>
          <label>One per line: phone, name
            <textarea rows={5} value={paste} onChange={(e) => setPaste(e.target.value)} placeholder={'+14155550100, Sam Smith\n+14155550101, Ann Lee'} />
            <span className={m.hint}>Only import people who agreed to texts. Numbers that opted out stay opted out.</span>
          </label>
          <div className="form-actions"><button className="primary" disabled={busy || !paste.trim()} onClick={doImport}>Import</button></div>
        </div>
      )}
      <input type="search" placeholder="Find a number or name" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Find a number" style={{ margin: '12px 0' }} />
      {rows && <p className="sr-only" role="status" aria-live="polite">{rows.length} {rows.length === 1 ? 'number' : 'numbers'} shown</p>}
      {!rows ? <SkeletonTable rows={3} columns={3} /> : rows.length === 0 ? <p className="muted small">No numbers yet.</p> : (
        <div className="table-wrap" style={{ maxHeight: 360, overflow: 'auto' }}>
          <table>
            <thead><tr><th scope="col">Number</th><th scope="col">Status</th><th scope="col">How</th>{canEdit && <th scope="col"><span className="sr-only">Actions</span></th>}</tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.phone}>
                  <td>{r.phone}{r.name && <div className="muted small">{r.name}</div>}</td>
                  <td><span className={`badge ${r.status === 'opted_in' ? 'paid' : 'void'}`}>{r.status === 'opted_in' ? 'Opted in' : 'Opted out'}</span></td>
                  <td className="small muted">{r.source === 'sms-stop' ? 'Replied STOP' : r.source === 'sms-start' ? 'Replied START' : r.source} · {when(r.changed_at)}</td>
                  {canEdit && (
                    <td className="row-actions">
                      {r.status === 'opted_in' ? <button className="small" disabled={busy} onClick={() => setStatus(r, 'opted_out')}>Opt out</button>
                        : admin && <button className="small" disabled={busy} onClick={async () => (await confirmDialog('Only do this if the person told you they want texts again. Opt them back in?')) && setStatus(r, 'opted_in')}>Opt back in</button>}
                    </td>
                  )}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </section>
  );
}

function ConnectionCard({ connection, admin, onSaved }: { connection: Connection; admin: boolean; onSaved: () => void }) {
  const [form, setForm] = useState({
    mode: connection.mode, account_sid: connection.account_sid || '', from_number: connection.from_number || '',
    messaging_service_sid: connection.messaging_service_sid || '', country_code: connection.country_code || '', currency: connection.currency || 'USD',
    rate: connection.rate == null ? '' : String(connection.rate)
  });
  const [token, setToken] = useState('');
  const [tenant, setTenant] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => { currentTenantId().then(setTenant).catch(() => undefined); }, []);
  const set = (k: keyof typeof form) => (e: { target: { value: string } }) => setForm({ ...form, [k]: e.target.value });
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('marketing', 'sms_save_connection', { p_data: form, p_token: token || null });
        setToken(''); setProblem('');
        toast.success('Saved', { detail: form.mode === 'live' ? 'Campaigns now send real texts.' : 'Test mode: sending is simulated.' });
        onSaved();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  const forget = () => run(async () => {
    if (!(await confirmDialog('Remove the saved auth token? Sending switches to test mode.'))) return;
    try { await rpc('marketing', 'sms_save_connection', { p_data: { ...form, mode: 'test' }, p_token: '' }); setForm({ ...form, mode: 'test' }); toast.success('Removed'); onSaved(); }
    catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
  });
  const origin = typeof window !== 'undefined' ? window.location.origin : 'https://api.get-ly.com';
  return (
    <section className="card">
      <h3 className={m.title}>Twilio connection</h3>
      <form onSubmit={save}>
        <fieldset className={m.fields} disabled={!admin || busy}>
          <label>Sending
            <select value={form.mode} onChange={set('mode')}>
              <option value="test">Test mode: simulate, nobody gets a text</option>
              <option value="live">Live: send real texts</option>
            </select>
          </label>
          <label>Account SID<input value={form.account_sid} placeholder="AC..." onChange={set('account_sid')} autoComplete="off" /></label>
          <label>Auth token
            <input type="password" autoComplete="off" value={token} placeholder={connection.has_token ? 'Saved. Type a new one to replace it.' : 'From the Twilio console'} onChange={(e) => setToken(e.target.value)} />
            <span className={m.hint}>Kept in an encrypted vault, read only by our server when it sends, and never shown again.</span>
            {connection.has_token && admin && <button type="button" className="small" onClick={forget}>Remove saved token</button>}
          </label>
          <div className={m.row}>
            <label className={m.grow}>Sending number<input value={form.from_number} placeholder="+14155550100" onChange={set('from_number')} /></label>
            <label className={m.grow}>or Messaging Service SID<input value={form.messaging_service_sid} placeholder="MG... (optional)" onChange={set('messaging_service_sid')} /></label>
          </div>
          <div className={m.row}>
            <label className={m.grow}>Country calling code<input value={form.country_code} inputMode="numeric" maxLength={4} placeholder="1" onChange={set('country_code')} /></label>
            <label className={m.grow}>Price per text<input value={form.rate} inputMode="decimal" placeholder="0.0079" onChange={set('rate')} /></label>
            <label style={{ width: 90 }}>Currency<input value={form.currency} maxLength={3} onChange={(e) => setForm({ ...form, currency: e.target.value.toUpperCase() })} /></label>
          </div>
          <span className={m.hint}>The country code is for numbers written the local way. The price is from Twilio’s pricing page and is only used for the estimate before you send.</span>
        </fieldset>
        {problem && <ErrorNotice message={problem} />}
        {admin ? <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div> : <p className="muted small">Only an owner or admin can change the connection.</p>}
      </form>
      <h4 style={{ marginBottom: 4 }}>STOP replies and delivery reports</h4>
      <p className="small" style={{ marginTop: 0 }}>In Twilio, open your number and set “A message comes in” to this webhook (HTTP POST):</p>
      <code style={{ wordBreak: 'break-all' }} className="small">{origin}/api/sms/webhook/{tenant || '…'}</code>
      <p className="muted small">Delivery reports use the same address automatically. Real sending through Twilio hasn’t been tried end to end on Get-ly yet, so send a small test campaign to your own number first.</p>
    </section>
  );
}
