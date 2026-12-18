import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SecurityNav from '@/components/SecurityNav';
import Skeleton from '@/components/Skeleton';
import { PageHead } from '@/components/AccountingKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Send security logs to your own tools (migration 8710). Owner only.
// Splunk, Datadog and Microsoft Sentinel get batches from security.log_streams; a plain HTTPS webhook is an
// event-bus subscription to security.* (signed like every other ErpJoy webhook). Tokens are never sent back here.
export default function LogStream() {
  return <AppShell><LogStreamApp /></AppShell>;
}

type Kind = 'splunk' | 'datadog' | 'sentinel';
type Stream = {
  id: string; name: string; kind: Kind; endpoint: string; settings: Record<string, string>; event_types: string[];
  token_hint: string; status: 'active' | 'paused'; paused_reason: string | null; failures_in_row: number;
  last_success_at: string | null; last_failure_at: string | null; last_error: string | null; dropped_events: number;
  waiting: number; sent_7d: number; created_at: string;
};
type Batch = { id: string; stream_id: string; is_test: boolean; events: number; status: 'pending' | 'sending' | 'delivered' | 'failed';
  attempts: number; max_attempts: number; next_attempt_at: string | null; status_code: number | null; error: string | null; created_at: string };
type Hook = { subscription_id: string; name: string; event_types: string[]; enabled: boolean };
type Overview = { streams: Stream[]; batches: Batch[]; webhooks: Hook[] };
type LogEvent = { event_id?: string; event_type: string; occurred_at: string; tenant: { id: string; name: string | null };
  actor: { user_id: string | null; email: string | null }; ip: string | null; country: string | null; outcome: string | null;
  details: Record<string, unknown>; source: string; source_id: string };

const KINDS: { key: Kind; label: string; help: string }[] = [
  { key: 'splunk', label: 'Splunk (HTTP Event Collector)', help: 'In Splunk: Settings > Data inputs > HTTP Event Collector > New token. Use the address ending in /services/collector/event.' },
  { key: 'datadog', label: 'Datadog Logs', help: 'In Datadog: Organization settings > API keys. Pick the site your account is on.' },
  { key: 'sentinel', label: 'Microsoft Sentinel (Azure Monitor Logs Ingestion API)', help: 'Needs a data collection endpoint, a data collection rule with a custom stream, and an app registration with the Monitoring Metrics Publisher role. The older HTTP Data Collector API was retired by Microsoft in September 2026.' }
];
const TYPES: { key: string; label: string }[] = [
  { key: 'security.sign_in', label: 'Sign-ins (success and failure)' },
  { key: 'security.threat_alert', label: 'Threat alerts' },
  { key: 'security.ai_guard', label: 'AI guard flags and blocks' },
  { key: 'security.export', label: 'Data exports' },
  { key: 'security.access_change', label: 'Permission changes' },
  { key: 'security.role_change', label: 'Role changes' },
  { key: 'security.audit_entry', label: 'Audit log entries' }
];
const DD_SITES = ['datadoghq.com', 'us3.datadoghq.com', 'us5.datadoghq.com', 'datadoghq.eu', 'ap1.datadoghq.com', 'ap2.datadoghq.com', 'ddog-gov.com'];
const BATCH_STATUS: Record<Batch['status'], { text: string; badge: string }> = {
  pending: { text: 'Waiting to retry', badge: 'due' },
  sending: { text: 'Sent, waiting for answer', badge: 'due' },
  delivered: { text: 'Delivered', badge: 'paid' },
  failed: { text: 'Failed', badge: 'overdue' }
};
const kindLabel = (k: Kind) => KINDS.find((x) => x.key === k)?.label || k;

const EMPTY_FORM = { name: '', kind: 'datadog' as Kind, endpoint: '', token: '', types: [] as string[],
  site: 'datadoghq.com', service: '', index: '', sourcetype: '', dce: '', dcr_id: '', stream: '', azure_tenant_id: '', client_id: '' };

function LogStreamApp() {
  const account = useAccount();
  const head = (
    <>
      <PageHead title="Send logs to your tools" line="Send sign-ins, threat alerts, exports, role changes and audit entries to your SIEM as they happen, or download them." />
      <SecurityNav />
    </>
  );
  if (!account) return <div className="stack">{head}<Skeleton height={200} /></div>;
  if (account.role !== 'owner') {
    return <div className="stack">{head}<EmptyState icon="lock" title="Only the owner can set this up" line="Security logs include sign-in addresses and other people's activity, so only the company owner can send or download them." /></div>;
  }
  return <div className="stack">{head}<OwnerView /></div>;
}

function OwnerView() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState(EMPTY_FORM);
  const [editing, setEditing] = useState<string | null>(null);
  const [hook, setHook] = useState({ name: 'Security webhook', url: '' });
  const [newSecret, setNewSecret] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(() => {
    setError('');
    return rpc<Overview>('public', 'log_stream_overview')
      .then(setData)
      .catch((e) => setError(e.message || 'Your log tools did not load.'));
  }, []);
  useEffect(() => { load(); }, [load]);

  const settingsFor = (f: typeof EMPTY_FORM) =>
    f.kind === 'datadog' ? { site: f.site, service: f.service }
      : f.kind === 'splunk' ? { index: f.index, sourcetype: f.sourcetype }
        : { dce: f.dce, dcr_id: f.dcr_id, stream: f.stream, azure_tenant_id: f.azure_tenant_id, client_id: f.client_id };

  const save = () => run(async () => {
    try {
      await rpc('public', 'log_stream_save', {
        p_id: editing, p_name: form.name, p_kind: form.kind, p_endpoint: form.endpoint || null,
        p_settings: settingsFor(form), p_token: form.token || null, p_event_types: form.types
      });
      toast.success(editing ? 'Saved' : 'Connected', { detail: 'New security events are sent within a minute or two. Press "Send test" to check.' });
      setForm(EMPTY_FORM); setEditing(null); load();
    } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });

  const edit = (s: Stream) => {
    setEditing(s.id);
    setForm({ ...EMPTY_FORM, name: s.name, kind: s.kind, endpoint: s.kind === 'splunk' ? s.endpoint : '', types: s.event_types, ...s.settings });
  };

  const act = (label: string, fn: string, params: Record<string, unknown>, done: string, detail?: string) => run(async () => {
    try { await rpc('public', fn, params); toast.success(done, detail ? { detail } : undefined); load(); }
    catch (err: any) { toast.error(label, { detail: err.message }); }
  });

  const connectHook = () => run(async () => {
    try {
      const r = await rpc<{ secret?: string }>('public', 'log_stream_connect_webhook', { p_name: hook.name, p_url: hook.url });
      setNewSecret(r.secret || ''); setHook({ name: 'Security webhook', url: '' });
      toast.success('Webhook connected', { detail: 'Copy the signing secret now. It is shown only once.' });
      load();
    } catch (err: any) { toast.error('Could not connect the webhook', { detail: err.message }); }
  });

  if (error && !data) return <ErrorNotice title="Your log tools didn't load" message={error} onRetry={load} />;
  if (!data) return <div role="status" aria-label="Loading"><Skeleton height={200} /></div>;

  const kindHelp = KINDS.find((k) => k.key === form.kind)?.help;
  const set = (k: keyof typeof EMPTY_FORM) => (e: { target: { value: string } }) => setForm({ ...form, [k]: e.target.value });

  return (
    <>
      <section className="card stack" aria-labelledby="ls-list">
        <h2 id="ls-list">Your log tools</h2>
        {data.streams.length === 0 ? <EmptyState icon="send" title="Nothing connected yet" line="Add Splunk, Datadog or Microsoft Sentinel below." compact /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Name</th><th>Tool</th><th>Status</th><th>Sent, 7 days</th><th>Waiting</th><th>Token</th><th></th></tr></thead>
            <tbody>{data.streams.map((s) => (
              <tr key={s.id}>
                <td>{s.name}<div className="muted">{s.event_types.length ? `${s.event_types.length} event types` : 'All security events'}</div></td>
                <td>{kindLabel(s.kind)}</td>
                <td>
                  <span className={`badge ${s.status === 'active' ? (s.failures_in_row ? 'due' : 'paid') : 'overdue'}`}>{s.status === 'active' ? 'Sending' : 'Paused'}</span>
                  {s.paused_reason && <div className="muted">{s.paused_reason}</div>}
                  {!s.paused_reason && s.last_error && <div className="muted">{s.last_error}</div>}
                  {s.last_success_at && <div className="muted">Last delivered {formatDate(s.last_success_at)}</div>}
                  {s.dropped_events > 0 && <div className="muted">{s.dropped_events.toLocaleString()} events dropped after 7 days paused</div>}
                </td>
                <td>{Number(s.sent_7d).toLocaleString()}</td>
                <td>{Number(s.waiting).toLocaleString()}</td>
                <td className="muted">{s.token_hint}</td>
                <td style={{ whiteSpace: 'nowrap' }}>
                  <button type="button" className="btn small" disabled={busy} onClick={() => act('Could not send the test', 'log_stream_send_test', { p_id: s.id }, 'Test event sent', 'The answer shows under Recent deliveries within a minute.')}>Send test</button>{' '}
                  {s.status === 'active'
                    ? <button type="button" className="btn small ghost" disabled={busy} onClick={() => act('Could not pause', 'log_stream_set_paused', { p_id: s.id, p_paused: true }, 'Paused', 'Events are kept for 7 days.')}>Pause</button>
                    : <button type="button" className="btn small primary" disabled={busy} onClick={() => act('Could not resume', 'log_stream_set_paused', { p_id: s.id, p_paused: false }, 'Resumed')}>Resume</button>}{' '}
                  <button type="button" className="btn small ghost" disabled={busy} onClick={() => edit(s)}>Edit</button>{' '}
                  <button type="button" className="btn small ghost" disabled={busy} onClick={() => { if (window.confirm(`Stop sending to "${s.name}" and delete its token?`)) act('Could not delete', 'log_stream_delete', { p_id: s.id }, 'Deleted'); }}>Delete</button>
                </td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      <section className="card stack" aria-labelledby="ls-form">
        <h2 id="ls-form">{editing ? 'Change a log tool' : 'Add a log tool'}</h2>
        <fieldset className="stack" disabled={busy} style={{ border: 0, padding: 0, margin: 0 }}>
          <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
            <label className="stack" style={{ gap: 4 }}><span>Name</span><input value={form.name} maxLength={80} onChange={set('name')} placeholder="Security team Splunk" /></label>
            <label className="stack" style={{ gap: 4 }}><span>Tool</span>
              <select value={form.kind} disabled={!!editing} onChange={(e) => setForm({ ...form, kind: e.target.value as Kind })}>
                {KINDS.map((k) => <option key={k.key} value={k.key}>{k.label}</option>)}
              </select>
            </label>
          </div>
          {kindHelp && <p className="muted" style={{ margin: 0 }}>{kindHelp}</p>}
          {form.kind === 'datadog' && (
            <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
              <label className="stack" style={{ gap: 4 }}><span>Datadog site</span>
                <select value={form.site} onChange={set('site')}>{DD_SITES.map((s) => <option key={s} value={s}>{s}</option>)}</select>
              </label>
              <label className="stack" style={{ gap: 4 }}><span>Service name (optional)</span><input value={form.service} onChange={set('service')} placeholder="erpjoy" /></label>
            </div>
          )}
          {form.kind === 'splunk' && (
            <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
              <label className="stack" style={{ gap: 4, minWidth: 360 }}><span>Collector address</span><input value={form.endpoint} onChange={set('endpoint')} placeholder="https://http-inputs-acme.splunkcloud.com/services/collector/event" /></label>
              <label className="stack" style={{ gap: 4 }}><span>Index (optional)</span><input value={form.index} onChange={set('index')} /></label>
              <label className="stack" style={{ gap: 4 }}><span>Source type (optional)</span><input value={form.sourcetype} onChange={set('sourcetype')} placeholder="erpjoy:security" /></label>
            </div>
          )}
          {form.kind === 'sentinel' && (
            <>
              <p className="muted" style={{ margin: 0 }}><strong>Not sending yet:</strong> your settings are saved, but ErpJoy cannot sign in to Azure for you yet, so events wait (up to 7 days). Use the webhook or download below in the meantime.</p>
              <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
                <label className="stack" style={{ gap: 4, minWidth: 360 }}><span>Data collection endpoint</span><input value={form.dce} onChange={set('dce')} placeholder="https://my-dce-ab12.eastus-1.ingest.monitor.azure.com" /></label>
                <label className="stack" style={{ gap: 4 }}><span>Rule immutable ID</span><input value={form.dcr_id} onChange={set('dcr_id')} placeholder="dcr-..." /></label>
                <label className="stack" style={{ gap: 4 }}><span>Stream name</span><input value={form.stream} onChange={set('stream')} placeholder="Custom-ErpJoySecurity_CL" /></label>
                <label className="stack" style={{ gap: 4 }}><span>Directory (tenant) ID</span><input value={form.azure_tenant_id} onChange={set('azure_tenant_id')} /></label>
                <label className="stack" style={{ gap: 4 }}><span>App (client) ID</span><input value={form.client_id} onChange={set('client_id')} /></label>
              </div>
            </>
          )}
          <label className="stack" style={{ gap: 4, maxWidth: 420 }}>
            <span>{form.kind === 'datadog' ? 'API key' : form.kind === 'splunk' ? 'HEC token' : 'Client secret'}{editing ? ' (leave empty to keep the current one)' : ''}</span>
            <input type="password" autoComplete="off" value={form.token} onChange={set('token')} />
            <span className="muted">Kept encrypted in the secrets vault. It is never shown again, only its last 4 characters.</span>
          </label>
          <div>
            <strong>What to send</strong>
            <p className="muted" style={{ margin: '4px 0' }}>Tick nothing to send every security event.</p>
            <div style={{ display: 'flex', gap: 16, flexWrap: 'wrap' }}>
              {TYPES.map((t) => (
                <label key={t.key} style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                  <input type="checkbox" checked={form.types.includes(t.key)}
                    onChange={() => setForm({ ...form, types: form.types.includes(t.key) ? form.types.filter((x) => x !== t.key) : [...form.types, t.key] })} /> {t.label}
                </label>
              ))}
            </div>
          </div>
          <div style={{ display: 'flex', gap: 8 }}>
            <button type="button" className="btn primary" onClick={save}>{editing ? 'Save changes' : 'Connect'}</button>
            {editing && <button type="button" className="btn ghost" onClick={() => { setEditing(null); setForm(EMPTY_FORM); }}>Cancel</button>}
          </div>
        </fieldset>
      </section>

      <section className="card stack" aria-labelledby="ls-hook">
        <h2 id="ls-hook">Any other tool: HTTPS webhook</h2>
        <p className="muted" style={{ margin: 0 }}>
          For Cortex XSIAM, Elastic, QRadar, Sumo Logic or your own service. Each event is sent as one JSON POST, signed with
          HMAC-SHA256: header <code>X-Webhook-Signature: sha256=&lt;hex of HMAC(secret, timestamp + &quot;.&quot; + body)&gt;</code> and
          <code> X-Webhook-Timestamp</code>. Retries, delivery log and test are in Settings &gt; Integrations &gt; Outgoing events.
        </p>
        {data.webhooks.length > 0 && (
          <ul>{data.webhooks.map((h) => <li key={h.subscription_id}>{h.name} {h.enabled ? '' : '(off)'} <span className="muted">{h.event_types.join(', ')}</span></li>)}</ul>
        )}
        {newSecret && <p role="status"><strong>Signing secret (shown once):</strong> <code>{newSecret}</code></p>}
        <fieldset disabled={busy} style={{ border: 0, padding: 0, margin: 0, display: 'flex', gap: 16, flexWrap: 'wrap', alignItems: 'end' }}>
          <label className="stack" style={{ gap: 4 }}><span>Name</span><input value={hook.name} maxLength={80} onChange={(e) => setHook({ ...hook, name: e.target.value })} /></label>
          <label className="stack" style={{ gap: 4, minWidth: 360 }}><span>Address</span><input value={hook.url} onChange={(e) => setHook({ ...hook, url: e.target.value })} placeholder="https://collector.example.com/erpjoy" /></label>
          <button type="button" className="btn" onClick={connectHook}>Connect webhook</button>
        </fieldset>
      </section>

      <Deliveries batches={data.batches} streams={data.streams} />
      <Download />
      <Schema />
    </>
  );
}

function Deliveries({ batches, streams }: { batches: Batch[]; streams: Stream[] }) {
  const name = (id: string) => streams.find((s) => s.id === id)?.name || 'Deleted tool';
  return (
    <section className="card stack" aria-labelledby="ls-log">
      <h2 id="ls-log">Recent deliveries</h2>
      <p className="muted" style={{ margin: 0 }}>Events go out in batches every minute. A failed batch is tried again after 1 minute, 5 minutes, 30 minutes and 2 hours. After 5 failures in a row the tool is paused and owners and admins get an alert.</p>
      {batches.length === 0 ? <EmptyState icon="inbox" title="Nothing sent yet" compact /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>When</th><th>Tool</th><th>Events</th><th>Result</th><th>Tries</th><th>Next try</th></tr></thead>
          <tbody>{batches.map((b) => (
            <tr key={b.id}>
              <td>{formatDate(b.created_at)}</td>
              <td>{name(b.stream_id)}{b.is_test ? ' (test)' : ''}</td>
              <td>{b.events}</td>
              <td><span className={`badge ${BATCH_STATUS[b.status].badge}`}>{BATCH_STATUS[b.status].text}</span>
                {b.error && <div className="muted">{b.error}</div>}</td>
              <td>{b.attempts} of {b.max_attempts}</td>
              <td>{b.next_attempt_at ? formatDate(b.next_attempt_at) : '-'}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}

const csvCell = (v: unknown) => {
  const s = v === null || v === undefined ? '' : typeof v === 'string' ? v : JSON.stringify(v);
  return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
};

function saveFile(text: string, file: string, type: string) {
  const url = URL.createObjectURL(new Blob([text], { type }));
  const a = document.createElement('a');
  a.href = url; a.download = file; a.click();
  URL.revokeObjectURL(url);
}

function Download() {
  const today = new Date().toISOString().slice(0, 10);
  const weekAgo = new Date(Date.now() - 7 * 864e5).toISOString().slice(0, 10);
  const [from, setFrom] = useState(weekAgo);
  const [to, setTo] = useState(today);
  const [format, setFormat] = useState<'jsonl' | 'csv'>('jsonl');
  const { busy, run } = useSubmit();

  const download = () => run(async () => {
    try {
      const r = await rpc<{ events: LogEvent[]; count: number; capped: boolean }>('public', 'log_stream_download', { p_from: from, p_to: to, p_types: null });
      const name = `security-logs-${from}-to-${to}`;
      if (format === 'jsonl') {
        saveFile(r.events.map((e) => JSON.stringify(e)).join('\n') + '\n', `${name}.jsonl`, 'application/x-ndjson');
      } else {
        const cols = ['event_type', 'occurred_at', 'tenant_id', 'actor_user_id', 'actor_email', 'ip', 'country', 'outcome', 'details', 'source', 'source_id'];
        const lines = r.events.map((e) => [e.event_type, e.occurred_at, e.tenant?.id, e.actor?.user_id, e.actor?.email, e.ip, e.country, e.outcome, e.details, e.source, e.source_id].map(csvCell).join(','));
        saveFile([cols.join(','), ...lines].join('\n') + '\n', `${name}.csv`, 'text/csv');
      }
      toast.success(`${r.count.toLocaleString()} events downloaded`, r.capped ? { detail: 'Only the first 50,000 were included. Choose fewer days.' } : undefined);
    } catch (err: any) { toast.error('Could not download', { detail: err.message }); }
  });

  return (
    <section className="card stack" aria-labelledby="ls-dl">
      <h2 id="ls-dl">Download instead</h2>
      <p className="muted" style={{ margin: 0 }}>Up to 92 days and 50,000 events at a time. Downloads are recorded in the export log.</p>
      <fieldset disabled={busy} style={{ border: 0, padding: 0, margin: 0, display: 'flex', gap: 16, flexWrap: 'wrap', alignItems: 'end' }}>
        <label className="stack" style={{ gap: 4 }}><span>From</span><input type="date" value={from} max={to} onChange={(e) => setFrom(e.target.value)} /></label>
        <label className="stack" style={{ gap: 4 }}><span>To</span><input type="date" value={to} min={from} max={today} onChange={(e) => setTo(e.target.value)} /></label>
        <label className="stack" style={{ gap: 4 }}><span>Format</span>
          <select value={format} onChange={(e) => setFormat(e.target.value as 'jsonl' | 'csv')}>
            <option value="jsonl">JSON lines (one event per line)</option>
            <option value="csv">CSV</option>
          </select>
        </label>
        <button type="button" className="btn" onClick={download}>Download</button>
      </fieldset>
    </section>
  );
}

const SAMPLE = `{
  "schema": "erpjoy.security.v1",
  "event_id": "7f1c0c1e-...",
  "event_type": "security.sign_in",
  "occurred_at": "2026-12-18T09:14:03.120Z",
  "tenant": { "id": "c2a1...", "name": "Acme Trading" },
  "actor": { "user_id": "9b3e...", "email": "sam@acme.com" },
  "ip": "203.0.113.9",
  "country": "GB",
  "outcome": "failure",
  "details": { "reason": "bad password", "user_agent": "..." },
  "source": "security.login_events",
  "source_id": "48211"
}`;

function Schema() {
  return (
    <section className="card stack" aria-labelledby="ls-schema">
      <h2 id="ls-schema">Event format</h2>
      <p className="muted" style={{ margin: 0 }}>Every event is one JSON object with these fields. Names do not change; new details may be added.</p>
      <div className="table-wrap"><table>
        <thead><tr><th>Field</th><th>Meaning</th></tr></thead>
        <tbody>
          <tr><td><code>event_type</code></td><td>One of: {TYPES.map((t) => t.key).join(', ')}, security.test</td></tr>
          <tr><td><code>occurred_at</code></td><td>When it happened, ISO-8601 in UTC</td></tr>
          <tr><td><code>tenant</code></td><td>Your company: id and name</td></tr>
          <tr><td><code>actor</code></td><td>Who did it: user_id and email (empty for system actions)</td></tr>
          <tr><td><code>ip</code>, <code>country</code></td><td>Sign-ins only: address and two-letter country code</td></tr>
          <tr><td><code>outcome</code></td><td>success / failure (sign-in), alert, flagged / blocked (AI guard), allowed / masked / approved / needs_approval / blocked (export), changed, added / removed (roles), insert / update / delete (audit)</td></tr>
          <tr><td><code>details</code></td><td>Extra facts for that type, such as the threat rule and severity, or the audit table and changed fields. Passwords, tokens and card or bank numbers are removed.</td></tr>
          <tr><td><code>source</code>, <code>source_id</code></td><td>Where it was recorded in ErpJoy, to match events up</td></tr>
          <tr><td><code>event_id</code></td><td>Unique id; use it to ignore repeats after a retry</td></tr>
        </tbody>
      </table></div>
      <p className="muted" style={{ margin: 0 }}>Splunk gets each event inside <code>event</code> with sourcetype <code>erpjoy:security</code>. Datadog gets the same fields plus <code>ddsource: erpjoy</code>. Sentinel gets columns TimeGenerated, EventType, Outcome, TenantId, ActorUserId, ActorEmail, Ip, Country, Source, EventId, Details.</p>
      <pre style={{ overflowX: 'auto' }}><code>{SAMPLE}</code></pre>
    </section>
  );
}
