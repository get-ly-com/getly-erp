import { useMyRole } from '@/components/admin/RoleArea';
import { FormEvent, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import type { ShieldActions } from '@/components/shield/ShieldScreen';
import { formatDate } from '@/lib/api';
import { BROWSERS, RuleKind, SYSTEMS, Visit } from '@/lib/shield';
import { BLOCK_KINDS, KIND_LABEL, Rule, ruleText } from '@/lib/shieldScreen';

const HINT: Record<RuleKind, string> = {
  ip: 'One address per line, like 203.0.113.7',
  range: 'One range per line, like 203.0.113.0/24 or 203.0.113.10-203.0.113.50',
  isp: 'A network number like AS15169, or any address on that provider’s network. Its address list is downloaded and refreshed weekly.',
  referrer: 'One website per line, like example.com. Visitors who follow a link from there are stopped on the page they land on.',
  browser: 'Browsers say who they are, and that can be faked. Good for steering people, not for stopping an attacker.',
  os: 'Systems say who they are, and that can be faked. iPads often say they are a Mac.',
  allow: 'One address or range per line. These visitors are never blocked, whatever the other rules say.',
  country: ''
};
const PERIODS = [{ days: 0, label: 'Until I remove it' }, { days: 1, label: '1 day' }, { days: 7, label: '7 days' }, { days: 30, label: '30 days' }, { days: 365, label: '1 year' }];

export default function ShieldRules({ mode, rules, actions, me }: { mode: 'block' | 'allow'; rules: Rule[]; actions: ShieldActions; me: Visit | null }) {
  return (
    <div className="stack">
      <AddRule mode={mode} actions={actions} me={me} />
      <section className="card stack">
        <h2>{mode === 'allow' ? 'Always allowed' : 'Blocked'}</h2>
        <RuleTable rules={rules} actions={actions} empty={mode === 'allow'
          ? { title: 'No allowed addresses yet', line: 'Add your office address so a wide rule never stops your own team.' }
          : { title: 'No rules yet', line: 'Add an address, a browser, a provider or a website above.' }} />
      </section>
    </div>
  );
}

function AddRule({ mode, actions, me }: { mode: 'block' | 'allow'; actions: ShieldActions; me: Visit | null }) {
  const [kind, setKind] = useState<RuleKind>(mode === 'allow' ? 'allow' : 'ip');
  const [text, setText] = useState('');
  const [note, setNote] = useState('');
  const [redirect, setRedirect] = useState('');
  const owner = useMyRole().role === 'owner';   // always true on a company's own page
  const [days, setDays] = useState(0);
  const choices = kind === 'browser' ? BROWSERS : kind === 'os' ? SYSTEMS : null;

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    const values = choices || kind === 'isp' ? [text.trim()] : text.split(/[\n,;]+/).map((v) => v.trim()).filter(Boolean);
    if (await actions.add({ kind, values, note, redirect, days })) { setText(''); setNote(''); setRedirect(''); }
  };

  return (
    <form className="card stack" onSubmit={submit}>
      <h2>{mode === 'allow' ? 'Allow an address' : 'Add a block'}</h2>
      <div className="row" style={{ gap: 12, flexWrap: 'wrap', alignItems: 'flex-start' }}>
        {mode === 'block' && <label>Block by
          <select value={kind} onChange={(e) => { setKind(e.target.value as RuleKind); setText(''); }}>
            {BLOCK_KINDS.map((k) => <option key={k} value={k}>{KIND_LABEL[k]}</option>)}
          </select>
        </label>}
        <label>For how long
          <select value={days} onChange={(e) => setDays(Number(e.target.value))}>{PERIODS.map((p) => <option key={p.days} value={p.days}>{p.label}</option>)}</select>
        </label>
      </div>
      <label>{KIND_LABEL[kind]}
        {choices
          ? <select required value={text} onChange={(e) => setText(e.target.value)}><option value="">Choose one</option>{choices.map((c) => <option key={c}>{c}</option>)}</select>
          : kind === 'isp'
            ? <input required value={text} maxLength={60} onChange={(e) => setText(e.target.value)} />
            : <textarea required rows={3} value={text} onChange={(e) => setText(e.target.value)} />}
      </label>
      <p className="muted small" style={{ margin: 0 }}>{HINT[kind]}</p>
      {mode === 'block' && owner && <label>Send them to another page instead (optional)
        <input type="url" pattern="https://.*" title="Start with https://" placeholder="https://example.com/sorry" value={redirect} onChange={(e) => setRedirect(e.target.value)} />
      </label>}
      <label>Note (optional)<input maxLength={200} value={note} onChange={(e) => setNote(e.target.value)} /></label>
      <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
        <button type="submit" className="button primary" disabled={actions.busy || !text.trim()}>{mode === 'allow' ? 'Allow' : 'Block'}</button>
        {mode === 'allow' && me?.ip && <button type="button" className="button ghost" onClick={() => setText((t) => (t.trim() ? `${t.trim()}\n${me.ip}` : me.ip))}>Use my address ({me.ip})</button>}
      </div>
    </form>
  );
}

export function RuleTable({ rules, actions, empty }: { rules: Rule[]; actions: ShieldActions; empty: { title: string; line: string } }) {
  const [find, setFind] = useState('');
  if (!rules.length) return <EmptyState icon="governance" title={empty.title} line={empty.line} compact />;
  const wanted = find.trim().toLowerCase();
  const shown = rules.filter((r) => !wanted || `${ruleText(r.kind, r.value, r.name)} ${r.note || ''} ${KIND_LABEL[r.kind]}`.toLowerCase().includes(wanted));
  return (
    <>
      {rules.length > 10 && <label>Find a rule<input type="search" value={find} onChange={(e) => setFind(e.target.value)} /></label>}
      <div className="table-wrap"><table>
        <thead><tr><th>Type</th><th>What</th><th>Ends</th><th>Added</th><th>Status</th><th></th></tr></thead>
        <tbody>{shown.slice(0, 200).map((r) => (
          <tr key={r.id}>
            <td>{KIND_LABEL[r.kind]}</td>
            <td style={{ overflowWrap: 'anywhere' }}>{ruleText(r.kind, r.value, r.name)}
              {r.note && <div className="muted small">{r.note}</div>}
              {r.redirect_url && <div className="muted small">Sent to {r.redirect_url}</div>}
            </td>
            <td>{r.expires_at ? formatDate(r.expires_at) : 'No end date'}</td>
            <td>{formatDate(r.created_at)}{r.by && <div className="muted small">{r.by}</div>}</td>
            <td>{r.expired ? 'Ended' : r.active ? 'On' : 'Off'}</td>
            <td style={{ whiteSpace: 'nowrap' }}>
              <button type="button" className="small ghost" disabled={actions.busy} onClick={() => actions.toggle(r)}>{r.active && !r.expired ? 'Switch off' : 'Switch on'}</button>{' '}
              <button type="button" className="small ghost" disabled={actions.busy} onClick={() => actions.remove(r)}>Remove</button>
            </td>
          </tr>
        ))}</tbody>
      </table></div>
      {shown.length > 200 && <p className="muted small">Showing 200 of {shown.length}. Search to find the rest.</p>}
      {shown.length === 0 && <p className="muted">Nothing matches that search.</p>}
    </>
  );
}
