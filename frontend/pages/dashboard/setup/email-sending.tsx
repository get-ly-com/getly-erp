// Setup > Email sending: the company's own sending domain. Add the domain, publish the DNS records shown,
// check them, and once the email service has verified the domain every customer email (campaigns,
// reminders, receipts, booking and permit emails, team inbox replies) goes from that address.
// Tables and RPCs: core.email_domains, core.email_domain_* (migration 911).
import Link from 'next/link';
import { FormEvent, Fragment, useCallback, useEffect, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function EmailSending() {
  return <AppShell><EmailSendingApp /></AppShell>;
}

type Status = 'waiting_provider' | 'awaiting_dns' | 'dns_found' | 'verified' | 'failed';
type DnsRecord = {
  key: string; purpose: string; type: 'TXT' | 'MX'; name: string; fqdn: string; value: string | null; priority?: number;
  required: boolean; found: boolean; seen: string[]; checked_at: string | null; lookup_error?: string | null; checking: boolean;
};
type Domain = {
  id: string; domain: string; from_local: string; from_address: string; status: Status; paused: boolean; records: DnsRecord[];
  dns_ok: boolean; dns_checked_at: string | null; checking: boolean; last_error: string | null; provider_region: string;
  verified_at: string | null; in_use: boolean; created_at: string; updated_at: string;
};
type EventRow = { event: string; detail: string | null; created_at: string; by: string | null };
type Data = {
  domain: Domain | null; shared_address: string | null; sending_from: string | null; email_connected: boolean; demo: boolean;
  can_manage: boolean; platform_admin: boolean; events: EventRow[];
};
type AdminRow = Domain & { tenant_id: string; company: string; provider_domain_id: string | null; has_dkim: boolean };

const STATUS: Record<Status, { label: string; badge: string; line: string }> = {
  waiting_provider: { label: 'Waiting for Get-ly', badge: 'info', line: 'Get-ly is setting up your domain with the email service. The DKIM record appears below when that is done, usually within one working day. You can add the other records now.' },
  awaiting_dns: { label: 'Add DNS records', badge: 'waiting', line: 'Add every record below at the company that hosts your domain’s DNS, then check them here. Changes can take up to a few hours to show.' },
  dns_found: { label: 'Records found', badge: 'pending', line: 'Every record is in place. Get-ly is confirming with the email service, then your emails switch over on their own.' },
  verified: { label: 'Verified', badge: 'active', line: 'Your domain is verified. Emails to customers go from your address.' },
  failed: { label: 'Needs a fix', badge: 'failed', line: 'The email service couldn’t verify the domain. See the note below, fix the records and check again.' },
};
const STEPS: { key: Status; label: string }[] = [
  { key: 'waiting_provider', label: 'Get-ly sets it up' },
  { key: 'awaiting_dns', label: 'You add DNS records' },
  { key: 'dns_found', label: 'Records found' },
  { key: 'verified', label: 'Verified and in use' },
];
const EVENT_LABELS: Record<string, string> = {
  added: 'Domain added', domain_changed: 'Domain changed', address_changed: 'Address changed', dns_checked: 'DNS checked',
  provider_ready: 'Set up with the email service', status_dns_found: 'All records found', status_awaiting_dns: 'Waiting for DNS records',
  status_waiting_provider: 'Waiting for Get-ly', status_verified: 'Verified', status_failed: 'Verification failed', paused: 'Paused',
  resumed: 'Turned back on', test_sent: 'Test email', removed: 'Domain removed', reset: 'Reset by Get-ly',
};
const when = (v: string | null) => (v ? new Date(v).toLocaleString() : '');

function copy(text: string | null | undefined) {
  if (!text) return;
  navigator.clipboard?.writeText(text).then(() => toast.success('Copied'), () => toast.error('Couldn’t copy. Select the text and copy it instead'));
}

function EmailSendingApp() {
  const account = useAccount();
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState({ domain: '', from_local: 'hello' });
  const [formError, setFormError] = useState('');
  const { busy, run } = useSubmit();
  const polls = useRef(0);

  const take = (d: Data) => {
    setData(d);
    setForm({ domain: d.domain?.domain || '', from_local: d.domain?.from_local || 'hello' });
  };

  const load = useCallback(async () => {
    try { take(await rpc<Data>('core', 'email_domain_get')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account) load(); }, [account?.tenantId, load]);

  // DNS answers arrive a few seconds after a check: read them again while a check is running
  useEffect(() => {
    if (!data?.domain?.checking) { polls.current = 0; return; }
    if (polls.current >= 8) return;
    const timer = window.setTimeout(() => { polls.current += 1; load(); }, 2500);
    return () => window.clearTimeout(timer);
  }, [data, load]);

  const act = (fn: () => Promise<Data>, done?: string) => run(async () => {
    try { take(await fn()); if (done) toast.success(done); setFormError(''); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const changing = data?.domain && data.domain.domain !== form.domain.trim().toLowerCase();
        if (changing && !(await confirmDialog(`Change the domain to ${form.domain.trim()}? Setup starts again and emails go from the shared Get-ly address until the new domain is verified.`))) return;
        take(await rpc<Data>('core', 'email_domain_save', { p_data: form }));
        setFormError('');
        toast.success(data?.domain ? 'Saved' : 'Domain added', { detail: data?.domain ? undefined : 'Add the DNS records shown below.' });
      } catch (err: any) { setFormError(err.message); }
    });
  };

  const remove = async () => {
    if (!data?.domain) return;
    if (!(await confirmDialog(`Remove ${data.domain.domain}? Emails go from the shared Get-ly address straight away. You can add it again later.`))) return;
    act(() => rpc<Data>('core', 'email_domain_remove'), 'Domain removed');
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Email sending</h1>
        <p className="muted">Send customer emails from your own domain, so they come from your name and land in the inbox, not spam.</p>
      </div>
      <div className="actions">
        <Link href="/dashboard/marketing/topics" className="button ghost">Email topics</Link>
        <Link href="/dashboard/setup" className="button ghost">Back to setup</Link>
      </div>
    </div>
  );

  if (!data) {
    return (
      <div className="stack">
        {head}
        {error ? <ErrorNotice title="Email sending didn’t load" message={error} onRetry={load} /> : <div role="status" aria-label="Loading"><SkeletonTable rows={6} columns={3} /></div>}
      </div>
    );
  }

  const d = data.domain;
  const manage = data.can_manage;
  const stepIndex = d ? (d.status === 'failed' ? 1 : STEPS.findIndex((s) => s.key === d.status)) : -1;

  return (
    <div className="stack">
      {head}

      {data.demo && (
        <div className="card" role="note"><strong>This is a demo company</strong><p className="muted" style={{ margin: '4px 0 0' }}>Demo companies never send email, so nothing here changes what goes out.</p></div>
      )}
      {!data.email_connected && !data.demo && (
        <div className="card" role="note"><strong>Email isn&rsquo;t connected for Get-ly yet</strong><p className="muted" style={{ margin: '4px 0 0' }}>You can set up your domain now. Emails start once sending is switched on.</p></div>
      )}

      <section className="card stack">
        <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap', alignItems: 'center', justifyContent: 'space-between' }}>
          <div>
            <h3 style={{ margin: 0 }}>Customer emails go from</h3>
            <p style={{ margin: '4px 0 0', fontSize: 'var(--text-lg)', wordBreak: 'break-all' }}><strong>{data.sending_from || 'Not set'}</strong></p>
            <p className="muted small" style={{ margin: '4px 0 0' }}>
              {d?.in_use ? 'Your own domain. Replies still go to the reply-to address in each area’s settings.'
                : 'The shared Get-ly address, with your company name shown as the sender.'}
            </p>
          </div>
          {d && <span className={`badge ${d.paused ? 'inactive' : STATUS[d.status].badge}`}>{d.paused ? 'Paused' : STATUS[d.status].label}</span>}
        </div>
      </section>

      <section className="card stack">
        <h3 style={{ margin: 0 }}>{d ? 'Your domain' : 'Add your domain'}</h3>
        {!d && <p className="muted small" style={{ margin: 0 }}>Use a domain your company owns, like yourcompany.com. You&rsquo;ll add a few DNS records where the domain is managed (for example Namecheap, GoDaddy or Cloudflare).</p>}
        <form onSubmit={save} className="stack" noValidate>
          <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap', alignItems: 'flex-end' }}>
            <label style={{ flex: '1 1 160px' }}>
              Address before the @
              <input value={form.from_local} disabled={busy || !manage} maxLength={64} autoComplete="off"
                onChange={(e) => setForm({ ...form, from_local: e.target.value })} placeholder="hello" />
            </label>
            <label style={{ flex: '2 1 240px' }}>
              Domain
              <input value={form.domain} disabled={busy || !manage} maxLength={200} autoComplete="off" inputMode="url"
                onChange={(e) => setForm({ ...form, domain: e.target.value })} placeholder="yourcompany.com" />
            </label>
          </div>
          {form.domain.trim() && <p className="muted small" style={{ margin: 0 }}>Emails will come from {(form.from_local.trim() || 'hello').toLowerCase()}@{form.domain.trim().toLowerCase().replace(/^https?:\/\//, '').replace(/^www\./, '').replace(/\/.*$/, '')}</p>}
          {formError && <p className="error" role="alert" style={{ margin: 0 }}>{formError}</p>}
          {manage ? (
            <div className="form-actions">
              <button type="submit" className="primary" disabled={busy || !form.domain.trim()}>{busy ? 'Saving…' : d ? 'Save' : 'Add domain'}</button>
              {d && <button type="button" className="ghost" disabled={busy} onClick={remove}>Remove domain</button>}
            </div>
          ) : <p className="muted small" style={{ margin: 0 }}>Only an owner or admin can change this.</p>}
        </form>
      </section>

      {d && (
        <>
          <section className="card stack">
            <h3 style={{ margin: 0 }}>Where it&rsquo;s up to</h3>
            <ol style={{ display: 'flex', flexWrap: 'wrap', gap: 8, listStyle: 'none', margin: 0, padding: 0 }}>
              {STEPS.map((s, i) => (
                <li key={s.key} className={`badge ${i < stepIndex || d.status === 'verified' ? 'done' : i === stepIndex ? STATUS[d.status].badge : 'inactive'}`}
                  aria-current={i === stepIndex ? 'step' : undefined}>
                  {i + 1}. {s.label}
                </li>
              ))}
            </ol>
            <p style={{ margin: 0 }}>{STATUS[d.status].line}</p>
            {d.last_error && <p className="error small" role="status" style={{ margin: 0 }}>{d.last_error}</p>}
            {d.paused && <p className="small" style={{ margin: 0 }}>Sending from your domain is paused. Emails go from the shared Get-ly address until you turn it back on.</p>}
          </section>

          <section className="card stack">
            <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center', justifyContent: 'space-between' }}>
              <div>
                <h3 style={{ margin: 0 }}>DNS records to add</h3>
                <p className="muted small" style={{ margin: '4px 0 0' }}>
                  Add these where {d.domain}&rsquo;s DNS is managed. Some providers want the name without your domain on the end, like <code>send</code>.
                  {d.dns_checked_at ? ` Last checked ${when(d.dns_checked_at)}.` : ''}
                </p>
              </div>
              {manage && (
                <button type="button" className="primary small" disabled={busy || d.checking}
                  onClick={() => act(() => rpc<Data>('core', 'email_domain_check'))}>
                  {d.checking ? 'Checking…' : 'Check DNS now'}
                </button>
              )}
            </div>
            <div className="table-wrap">
              <table>
                <thead><tr><th scope="col">Type</th><th scope="col">Name</th><th scope="col">Value</th><th scope="col">Found</th></tr></thead>
                <tbody>
                  {d.records.map((r) => (
                    <tr key={r.key}>
                      <td>
                        <strong>{r.type}</strong>{r.priority ? <div className="muted small">Priority {r.priority}</div> : null}
                      </td>
                      <td style={{ wordBreak: 'break-all' }}>
                        <code>{r.name}</code>
                        <div className="muted small">{r.purpose}{r.required ? '' : ' (optional)'}</div>
                        <button type="button" className="link always small" onClick={() => copy(r.fqdn)}>Copy full name</button>
                      </td>
                      <td style={{ wordBreak: 'break-all', maxWidth: 360 }}>
                        {r.value ? (
                          <>
                            <code className="small">{r.value}</code>
                            <div><button type="button" className="link always small" onClick={() => copy(r.value)}>Copy value</button></div>
                          </>
                        ) : <span className="muted small">Shown here once Get-ly has set up your domain</span>}
                      </td>
                      <td>
                        {r.checking ? <span className="badge pending">Checking</span>
                          : !r.checked_at ? <span className="muted small">Not checked</span>
                          : r.found ? <span className="badge active">Found</span>
                          : <span className={`badge ${r.required ? 'failed' : 'inactive'}`}>{r.required ? 'Not found' : 'Not added'}</span>}
                        {r.lookup_error && <div className="muted small">{r.lookup_error}</div>}
                        {!r.found && r.checked_at && r.seen?.length > 0 && <div className="muted small" style={{ wordBreak: 'break-all' }}>Found instead: {r.seen[0]}</div>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <p className="muted small" style={{ margin: 0 }}>Already have an SPF record on {`send.${d.domain}`}? Add <code>include:amazonses.com</code> to it instead of making a second one.</p>
          </section>

          {manage && (
            <section className="card stack">
              <h3 style={{ margin: 0 }}>Test and control</h3>
              <div className="form-actions">
                <button type="button" disabled={busy || d.status !== 'verified' || d.paused || data.demo}
                  onClick={() => act(() => rpc<Data>('core', 'email_domain_send_test'), 'Test email on its way')}>Send me a test email</button>
                {d.status === 'verified' && (
                  <button type="button" className="ghost" disabled={busy}
                    onClick={() => act(() => rpc<Data>('core', 'email_domain_pause', { p_paused: !d.paused }), d.paused ? 'Sending from your domain again' : 'Paused')}>
                    {d.paused ? 'Turn back on' : 'Pause and use the Get-ly address'}
                  </button>
                )}
              </div>
              {d.status !== 'verified' && <p className="muted small" style={{ margin: 0 }}>The test email is available once the domain is verified.</p>}
            </section>
          )}
        </>
      )}

      {data.events.length > 0 && (
        <section className="card">
          <h3 style={{ marginTop: 0 }}>History</h3>
          <div className="table-wrap">
            <table>
              <thead><tr><th scope="col">When</th><th scope="col">What</th><th scope="col">By</th></tr></thead>
              <tbody>
                {data.events.map((e, i) => (
                  <tr key={`${e.created_at}-${i}`}>
                    <td style={{ whiteSpace: 'nowrap' }}>{when(e.created_at)}</td>
                    <td><strong>{EVENT_LABELS[e.event] || e.event}</strong>{e.detail && <div className="muted small">{e.detail}</div>}</td>
                    <td>{e.by || 'Automatic'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </section>
      )}

      {data.platform_admin && <TeamQueue onChange={load} />}
    </div>
  );
}

// Get-ly team only: domains waiting for the email service, across every company
function TeamQueue({ onChange }: { onChange: () => void }) {
  const [list, setList] = useState<AdminRow[] | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<string | null>(null);
  const [draft, setDraft] = useState({ dkim_value: '', region: 'us-east-1', provider_domain_id: '', note: '' });
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setList(await rpc<AdminRow[]>('core', 'email_domain_admin_list', {}, false)); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const step = (row: AdminRow, action: 'ready' | 'verified' | 'failed' | 'reset') => run(async () => {
    if (action === 'verified' && !(await confirmDialog(`Mark ${row.domain} as verified? Only do this once the email service shows it as verified. ${row.company}'s emails switch to it straight away.`))) return;
    try {
      setList(await rpc<AdminRow[]>('core', 'email_domain_admin_set', { p_id: row.id, p_data: { action, ...draft } }, false));
      toast.success('Saved');
      if (action !== 'failed') setOpen(null);
      onChange();
    } catch (err: any) { toast.error('That didn’t save', { detail: err.message }); }
  });

  return (
    <section className="card stack" aria-label="Get-ly team">
      <div>
        <h3 style={{ margin: 0 }}>Get-ly team: domain requests</h3>
        <p className="muted small" style={{ margin: '4px 0 0' }}>
          The email key Get-ly sends with can only send, so domains are added by hand: add the domain in the Resend dashboard,
          paste its DKIM value here, and mark it verified once Resend shows it as verified.
        </p>
      </div>
      {error ? <ErrorNotice title="Requests didn’t load" message={error} onRetry={load} />
        : !list ? <SkeletonTable rows={3} columns={3} />
        : list.length === 0 ? <p className="muted" style={{ margin: 0 }}>No company has added a domain yet.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th scope="col">Company</th><th scope="col">Domain</th><th scope="col">Status</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {list.map((row) => (
                  <Fragment key={row.id}>
                    <tr>
                      <td>{row.company}</td>
                      <td style={{ wordBreak: 'break-all' }}>{row.domain}<div className="muted small">{row.from_address}</div></td>
                      <td>
                        <span className={`badge ${STATUS[row.status].badge}`}>{STATUS[row.status].label}</span>
                        <div className="muted small">{row.dns_ok ? 'DNS all found' : row.dns_checked_at ? 'DNS incomplete' : 'DNS not checked'}</div>
                      </td>
                      <td>
                        <button type="button" className="ghost small" disabled={busy}
                          onClick={() => { setOpen(open === row.id ? null : row.id); setDraft({ dkim_value: '', region: row.provider_region, provider_domain_id: row.provider_domain_id || '', note: '' }); }}>
                          {open === row.id ? 'Close' : 'Manage'}
                        </button>
                      </td>
                    </tr>
                    {open === row.id && (
                      <tr>
                        <td colSpan={4}>
                          <div className="stack">
                            <label>
                              DKIM value from Resend (starts with p=){row.has_dkim ? ' (saved; paste again to replace)' : ''}
                              <textarea rows={3} value={draft.dkim_value} disabled={busy} onChange={(e) => setDraft({ ...draft, dkim_value: e.target.value })} />
                            </label>
                            <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
                              <label style={{ flex: '1 1 140px' }}>Region<input value={draft.region} disabled={busy} onChange={(e) => setDraft({ ...draft, region: e.target.value })} /></label>
                              <label style={{ flex: '2 1 200px' }}>Resend domain ID (optional)<input value={draft.provider_domain_id} disabled={busy} onChange={(e) => setDraft({ ...draft, provider_domain_id: e.target.value })} /></label>
                            </div>
                            <label>Note to the company (needed when marking failed)<input value={draft.note} disabled={busy} maxLength={300} onChange={(e) => setDraft({ ...draft, note: e.target.value })} /></label>
                            <div className="form-actions">
                              <button type="button" className="primary" disabled={busy || !draft.dkim_value.trim()} onClick={() => step(row, 'ready')}>Save DNS details</button>
                              <button type="button" disabled={busy || !row.has_dkim} onClick={() => step(row, 'verified')}>Mark verified</button>
                              <button type="button" className="ghost" disabled={busy || !draft.note.trim()} onClick={() => step(row, 'failed')}>Mark failed</button>
                              <button type="button" className="ghost" disabled={busy} onClick={() => step(row, 'reset')}>Reset</button>
                            </div>
                          </div>
                        </td>
                      </tr>
                    )}
                  </Fragment>
                ))}
              </tbody>
            </table>
          </div>
        )}
    </section>
  );
}
