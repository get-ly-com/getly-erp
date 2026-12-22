import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import IntegrationsNav, { CodeBlock, IntegrationsLoading, ShowOnce, dateTime } from '@/components/IntegrationsNav';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { argLines, GUIDES, testKey } from '@/lib/mcp/screen';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/settings.module.css';

// AI connections (migrations 9070 to 9072): connect Claude, ChatGPT, Cursor and others to this company's records,
// approve the changes they ask for, and see or end every connection.

type Tool = { name: string; title: string; description: string; area: string; kind: 'read' | 'write' };
type Settings = { enabled: boolean; who: 'managers' | 'everyone'; write_mode: 'off' | 'approve' | 'direct'; disabled_tools: string[] };
type Connection = { id: string; name: string; kind: 'oauth' | 'key'; scope: 'read' | 'write'; mine: boolean; person: string; created_at: string; expires_at: string; last_used_at: string | null; calls_7d: number };
type Change = { id: string; title: string; tool: string; args: Record<string, unknown>; target: string | null; connection: string; status: string; error: string | null; created_at: string };
type Call = { at: string; tool: string; outcome: string; ms: number; connection: string; person: string };
type Overview = { is_manager: boolean; can_write: boolean; blocked: string | null; settings: Settings; tools: Tool[]; connections: Connection[]; requests: Change[]; calls: Call[] };
type Decide = (change: Change, approve: boolean) => void;

const WRITE_MODES = [
  { value: 'approve', label: 'Wait for approval' },
  { value: 'direct', label: 'Save straight away' },
  { value: 'off', label: 'Not allowed, read only' }
];
const OUTCOME: Record<string, { label: string; badge: string }> = {
  ok: { label: 'Worked', badge: 'done' }, waiting: { label: 'Asked for approval', badge: 'waiting' }, error: { label: 'Refused', badge: 'failed' }
};

export default function AiConnections() {
  return <AppShell><Screen /></AppShell>;
}

function Screen() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  // Decided cards stay where they are until the page is opened again, so a double click never lands on the next one
  const [settled, setSettled] = useState<Record<string, string>>({});
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Overview>('public', 'mcp_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  if (!data) return <div className="stack"><IntegrationsNav />{error ? <ErrorNotice message={error} onRetry={load} /> : <IntegrationsLoading />}</div>;

  const act = (task: () => Promise<void>) => run(async () => {
    try { await task(); await load(); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const save = (change: Partial<Settings>, said: string) => act(async () => {
    await rpc('public', 'mcp_settings_save', { p_data: change });
    toast.success(said);
  });
  const decide: Decide = (change, approve) => act(async () => {
    const out = await rpc<{ status: string; error?: string }>('public', 'mcp_decide', { p_request: change.id, p_approve: approve });
    setSettled((now) => ({ ...now, [change.id]: out.status === 'failed' ? 'Could not be saved' : approve ? 'Saved' : 'Rejected' }));
    if (out.status === 'failed') toast.error('Approved, but it could not be saved', { detail: out.error });
    else toast.success(approve ? 'Approved and saved' : 'Rejected', { detail: change.title });
  });
  const disconnect = (row: Connection) => act(async () => {
    if (!(await confirmDialog(`Disconnect ${row.name}? It stops working straight away.`, { confirmLabel: 'Disconnect' }))) return;
    await rpc('public', 'mcp_disconnect', { p_connection: row.id });
    toast.success('Disconnected', { detail: row.name });
  });

  const { settings, is_manager: manager } = data;
  const waiting = data.requests.filter((r) => r.status === 'pending' || settled[r.id]);
  const decided = data.requests.filter((r) => r.status !== 'pending' && !settled[r.id]).slice(0, 15);

  return (
    <div className="stack">
      <IntegrationsNav />
      <PageHead title="AI connections" line="Ask Claude, ChatGPT, Cursor or another AI tool about your records, and let it prepare changes for you.">
        {manager && settings.enabled && (
          <button disabled={busy} onClick={async () => {
            if (await confirmDialog('Switch off AI connections? Every connected tool stops working straight away.', { confirmLabel: 'Switch off' })) save({ enabled: false }, 'AI connections are off');
          }}>Switch off</button>
        )}
      </PageHead>
      <ErrorNotice message={error} onRetry={load} />

      {!settings.enabled && (
        <div className="card">
          <EmptyState icon="integrations" title="AI connections are off"
            line={manager
              ? 'When they are on, people you choose can connect their own AI tool. It sees only what that person can see. It can’t delete or pay anything, or send invoices and quotes, and changes wait for approval.'
              : 'Ask an owner or admin to switch them on for this company.'}
            action={manager ? { label: 'Switch on', onClick: () => save({ enabled: true }, 'AI connections are on') } : undefined} />
        </div>
      )}

      {waiting.length > 0 && <Waiting changes={waiting} settled={settled} busy={busy} decide={decide} />}
      {settings.enabled && data.blocked && <p className="notice">{data.blocked}.</p>}
      {settings.enabled && !data.blocked && <Connect canWrite={data.can_write} onMade={load} />}
      {(settings.enabled || data.connections.length > 0) && <Connections rows={data.connections} busy={busy} disconnect={disconnect} />}
      {manager && settings.enabled && <Rules settings={settings} tools={data.tools} busy={busy} save={save} />}
      {decided.length > 0 && <Decided changes={decided} />}
      {data.calls.length > 0 && <Log calls={data.calls} />}
    </div>
  );
}

function Args({ args }: { args: Record<string, unknown> }) {
  const lines = argLines(args);
  if (!lines.length) return null;
  return (
    <dl style={{ display: 'grid', gridTemplateColumns: 'max-content minmax(0, 1fr)', gap: '4px 16px', margin: '8px 0 0' }}>
      {lines.map(({ label, value }) => (
        <div key={label} style={{ display: 'contents' }}>
          <dt className="muted">{label}</dt>
          <dd style={{ margin: 0, whiteSpace: 'pre-wrap', overflowWrap: 'anywhere' }}>{value}</dd>
        </div>
      ))}
    </dl>
  );
}

function Waiting({ changes, settled, busy, decide }: { changes: Change[]; settled: Record<string, string>; busy: boolean; decide: Decide }) {
  return (
    <div className="card">
      <h2>Waiting for you ({changes.filter((c) => !settled[c.id]).length})</h2>
      <p className="muted small">Read each one before you approve: the AI tool wrote it, and it may have been misled by text in a record.</p>
      <ul className={s.list}>
        {changes.map((change) => (
          <li key={change.id} className={s.row} style={{ alignItems: 'flex-start', flexWrap: 'wrap' }}>
            <div style={{ flex: '1 1 320px', minWidth: 0 }}>
              <strong>{change.title}</strong>
              {change.target && <div>{change.target}</div>}
              <Args args={change.args} />
              <div className="muted small" style={{ marginTop: 6 }}>From {change.connection}, {dateTime(change.created_at)}</div>
            </div>
            <div className={s.rowActions}>
              {settled[change.id] ? <span className="muted" role="status">{settled[change.id]}</span> : (
                <>
                  <button className="small" disabled={busy} onClick={() => decide(change, false)}>Reject</button>
                  <button className="small primary" disabled={busy} onClick={() => decide(change, true)}>Approve</button>
                </>
              )}
            </div>
          </li>
        ))}
      </ul>
    </div>
  );
}

function Connect({ canWrite, onMade }: { canWrite: boolean; onMade: () => Promise<void> }) {
  const [guide, setGuide] = useState(GUIDES[0].name);
  const [name, setName] = useState('');
  const [scope, setScope] = useState('read');
  const [days, setDays] = useState('90');
  const [made, setMade] = useState<{ name: string; key: string; note: string } | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const address = `${window.location.origin}/api/mcp`;
  const chosen = GUIDES.find((g) => g.name === guide) || GUIDES[0];

  const make = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        setError('');
        const { key } = await rpc<{ key: string }>('public', 'mcp_key_create', { p_name: name, p_scope: canWrite ? scope : 'read', p_days: Number(days) });
        setMade({ name, key, note: await testKey(address, key) });
        setName('');
        await onMade();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <div className="card">
      <div className={s.section}>
        <div className={s.sectionText}>
          <h2>Connect a tool</h2>
          <p>Give your AI tool this address. It opens ErpJoy, where you sign in and choose what it can do.</p>
        </div>
        <div className={s.sectionBody}>
          <CodeBlock value={address} label="Address copied" />
          <label>Your tool
            <select value={guide} onChange={(event) => setGuide(event.target.value)}>
              {GUIDES.map((g) => <option key={g.name}>{g.name}</option>)}
            </select>
          </label>
          <ol style={{ margin: 0, paddingLeft: 20, display: 'grid', gap: 4 }}>{chosen.steps.map((step) => <li key={step}>{step}</li>)}</ol>
          {chosen.config && <CodeBlock value={chosen.config(address)} label="Set-up copied" />}
        </div>
      </div>
      <div className={s.section}>
        <div className={s.sectionText}>
          <h2>Or use a personal key</h2>
          <p>For tools that can&apos;t open a sign-in page. The key works as you, so never share it.</p>
        </div>
        <div className={s.sectionBody}>
          <form className={s.inline} onSubmit={make}>
            <label>Name<input required maxLength={80} placeholder="Like Office laptop" value={name} onChange={(e) => setName(e.target.value)} /></label>
            <label style={{ flex: '0 0 auto' }}>What it can do
              <select value={canWrite ? scope : 'read'} onChange={(e) => setScope(e.target.value)}>
                <option value="read">Read only</option>
                {canWrite && <option value="write">Read and make changes</option>}
              </select>
            </label>
            <label style={{ flex: '0 0 auto' }}>Works for
              <select value={days} onChange={(e) => setDays(e.target.value)}>
                <option value="30">30 days</option><option value="90">90 days</option><option value="365">1 year</option>
              </select>
            </label>
            <button className="primary" disabled={busy}>Make a key</button>
          </form>
          <ErrorNotice message={error} />
        </div>
      </div>
      {made && <ShowOnce title={`Key: ${made.name}`} value={made.key} note={made.note} onClose={() => setMade(null)} />}
    </div>
  );
}

function Connections({ rows, busy, disconnect }: { rows: Connection[]; busy: boolean; disconnect: (row: Connection) => void }) {
  return (
    <div className="card table-wrap">
      <h2>Connected tools</h2>
      <table>
        <thead><tr><th>Tool</th><th>Person</th><th>Can</th><th>Last used</th><th className="num">Uses in 7 days</th><th>Ends</th><th /></tr></thead>
        <tbody>
          {rows.length === 0 && <tr><td colSpan={7}><EmptyState compact icon="integrations" title="Nothing connected yet" line="Follow the steps above to connect your first tool." /></td></tr>}
          {rows.map((row) => (
            <tr key={row.id}>
              <td><strong>{row.name}</strong><div className="muted">{row.kind === 'key' ? 'Personal key' : 'Signed in'}, {dateTime(row.created_at)}</div></td>
              <td>{row.mine ? 'You' : row.person}</td>
              <td>{row.scope === 'write' ? 'Read and change' : 'Read only'}</td>
              <td>{row.last_used_at ? dateTime(row.last_used_at) : 'Never'}</td>
              <td className="num">{row.calls_7d}</td>
              <td>{new Date(row.expires_at).toLocaleDateString()}</td>
              <td><div className="row-actions"><button className="small ghost danger" disabled={busy} onClick={() => disconnect(row)}>Disconnect</button></div></td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Rules({ settings, tools, busy, save }: { settings: Settings; tools: Tool[]; busy: boolean; save: (change: Partial<Settings>, said: string) => void }) {
  const areas = Array.from(new Set(tools.map((t) => t.area)));
  const off = new Set(settings.disabled_tools);
  const saveMode = async (mode: Settings['write_mode']) => {
    if (mode === 'direct' && !(await confirmDialog('Let AI tools save changes without asking? Text in an email or ticket can trick an AI tool into making a wrong change, and nobody would check it first.', { confirmLabel: 'Save without asking' }))) return;
    save({ write_mode: mode }, 'Saved');
  };
  const toggle = (tool: Tool) => save({
    disabled_tools: off.has(tool.name) ? settings.disabled_tools.filter((n) => n !== tool.name) : [...settings.disabled_tools, tool.name]
  }, off.has(tool.name) ? `${tool.title} is on` : `${tool.title} is off`);

  return (
    <div className="card">
      <div className={s.section}>
        <div className={s.sectionText}><h2>Company rules</h2><p>For every AI tool connected to this company.</p></div>
        <div className={s.sectionBody}>
          <label>Who can connect a tool
            <select value={settings.who} disabled={busy} onChange={(e) => save({ who: e.target.value as Settings['who'] }, 'Saved')}>
              <option value="managers">Owners and admins</option>
              <option value="everyone">Everyone in the company</option>
            </select>
          </label>
          <label>Changes an AI tool makes
            <select value={settings.write_mode} disabled={busy} onChange={(e) => saveMode(e.target.value as Settings['write_mode'])}>
              {WRITE_MODES.map((m) => <option key={m.value} value={m.value}>{m.label}</option>)}
            </select>
          </label>
        </div>
      </div>
      {areas.map((area) => (
        <div key={area} className={s.section}>
          <div className={s.sectionText}><h2>{area}</h2></div>
          <ul className={s.list}>
            {tools.filter((t) => t.area === area).map((tool) => (
              <li key={tool.name} className={s.row}>
                <label style={{ display: 'flex', gap: 10, alignItems: 'center', margin: 0 }}>
                  <input type="checkbox" style={{ width: 'auto' }} checked={!off.has(tool.name)} disabled={busy} onChange={() => toggle(tool)} />
                  <span>{tool.title}{tool.kind === 'write' && <span className="muted"> (makes a change)</span>}</span>
                </label>
              </li>
            ))}
          </ul>
        </div>
      ))}
    </div>
  );
}

function Decided({ changes }: { changes: Change[] }) {
  return (
    <div className="card table-wrap">
      <h2>Your past changes</h2>
      <table>
        <thead><tr><th>Change</th><th>From</th><th>When</th><th>Result</th></tr></thead>
        <tbody>
          {changes.map((change) => (
            <tr key={change.id}>
              <td>{change.title}{change.target && <div className="muted">{change.target}</div>}<details><summary className="muted small">Details</summary><Args args={change.args} /></details></td>
              <td>{change.connection}</td>
              <td>{dateTime(change.created_at)}</td>
              <td><span className={`badge ${change.status}`}>{change.status === 'done' ? 'Saved' : change.status}</span>{change.error && <div className="muted">{change.error}</div>}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Log({ calls }: { calls: Call[] }) {
  return (
    <div className="card table-wrap">
      <h2>Recent use</h2>
      <p className="muted small">Which tool was used and how it went, kept for 90 days. What was asked and answered is not kept here.</p>
      <table>
        <thead><tr><th>When</th><th>Used</th><th>From</th><th>Person</th><th>Result</th></tr></thead>
        <tbody>
          {calls.map((call, n) => (
            <tr key={`${call.at}-${n}`}>
              <td>{dateTime(call.at)}</td><td>{call.tool}</td><td>{call.connection}</td><td>{call.person}</td>
              <td><span className={`badge ${OUTCOME[call.outcome]?.badge || ''}`}>{OUTCOME[call.outcome]?.label || call.outcome}</span></td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
