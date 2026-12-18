import { CSSProperties, FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import ModelRouting from '@/components/ModelRouting';
import { Card, Stat } from '@/components/PlanningKit';
import { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import { useSort, SortTh } from '@/components/AccountingKit';
import { post } from '@/lib/connectClient';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Settings → AI (migration 928). AI is off by default; ErpJoy works on rules. A company can switch AI on for the
// few features that need it, with its own Anthropic key or with ErpJoy AI (claude-haiku-5-5 at 3x provider cost).

type Status = {
  mode: 'off' | 'own_key' | 'getly'; can_manage: boolean; has_key: boolean; key_last4: string | null;
  key_added_at: string | null; cap: number; terms_accepted_at: string | null; model: string;
  price: { input: number; output: number; provider_input: number; provider_output: number; markup: number };
  month: { calls: number; charge: number; provider_cost: number; counted: number };
  recent: { at: string; feature: string; mode: string; input: number; output: number; charge: number; provider_cost: number; by: string | null }[] | null;
  by_feature: Record<string, { calls: number; charge: number }> | null;
};
// Card and monthly bills (migration 1045): ErpJoy AI usage is charged to the Developer API card each month
type Billing = {
  live: boolean; card: { brand: string; last4: string; exp: string } | null; block: 'card' | 'failed' | null;
  bills: { month: string; calls: number; amount: number; status: string; url: string | null; error: string | null }[];
};
const BILL_STATUS: Record<string, string> = { paid: 'done', pending: 'pending', failed: 'overdue', waived: '' };

const FEATURES: Record<string, string> = {
  marketing_copy: 'Marketing: writing suggestions', marketing_assistant: 'Marketing: segment and journey assistant',
  meeting_notes: 'Meetings: notes and actions from a transcript', lead_scoring: 'Discovery: lead scoring', bank_matching: 'Banking: smart matching',
  kb_summarise: 'Knowledge base: page summary', kb_simplify: 'Knowledge base: explain simply', kb_ask: 'Knowledge base: ask a page', kb_draft: 'Knowledge base: draft from outline'
};
const OPTION_STYLE: CSSProperties = { display: 'grid', gridTemplateColumns: 'auto 1fr', gap: 10, cursor: 'pointer' };
const NOTE_STYLE: CSSProperties = { display: 'block', marginTop: 6 };
const TABLE_WRAP_STYLE: CSSProperties = { overflowX: 'auto', width: 0, minWidth: '100%' };
const usd = (v: number, d = 2) => new Intl.NumberFormat(undefined, { style: 'currency', currency: 'USD', minimumFractionDigits: d, maximumFractionDigits: Math.max(d, 4) }).format(Number(v) || 0);

export default function AiSettingsPage() {
  return <AppShell><AiSettings /></AppShell>;
}

function AiSettings() {
  const account = useAccount();
  const [s, setS] = useState<Status | null>(null);
  const [bill, setBill] = useState<Billing | null>(null);
  const [error, setError] = useState('');
  const [mode, setMode] = useState<Status['mode']>('off');
  const [cap, setCap] = useState('25');
  const [accept, setAccept] = useState(false);
  const [key, setKey] = useState('');
  const busy = useSubmit();

  const recent = s?.recent || [];
  const recentSort = useSort(recent, (r, k) => (k === 'feature' ? (FEATURES[r.feature] || r.feature) : (r as any)[k]));
  const load = useCallback(async () => {
    try {
      const [r, b] = await Promise.all([rpc<Status>('core', 'ai_status'), rpc<Billing>('core', 'ai_billing').catch(() => null)]);
      setS(r); setBill(b); setMode(r.mode); setCap(String(r.cap)); setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  const saveKey = (e: FormEvent) => {
    e.preventDefault();
    busy.run(async () => {
      try {
        const r = await post<{ last4: string }>('/api/ai/key', { key });
        setKey('');
        toast.success(`Key checked and saved (ends ${r.last4})`);
        await load();
      } catch (err: any) { toast.error('Key not saved', { detail: err.message }); }
    });
  };

  const removeKey = async () => {
    const stops = s?.mode === 'own_key';
    if (!(await confirmDialog(`Remove the key ending ${s?.key_last4 || ''}?${stops ? ' AI is set to use your own key, so AI features stop until you add a key or switch mode.' : ''} The key cannot be shown again; you would paste it in fresh.`, { confirmLabel: 'Remove key' }))) return;
    removeKeyNow();
  };
  const removeKeyNow = () => busy.run(async () => {
    try { await rpc('core', 'ai_remove_key'); toast.success('Key removed'); await load(); }
    catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  });

  const save = async () => {
    if (mode === 'getly' && s?.mode !== 'getly'
      && !(await confirmDialog(`Switch on ErpJoy AI? Usage costs ${s?.price.markup}x the provider price and is charged to your card after each month, up to ${usd(Number(cap) || 0, 0)} a month.`, { confirmLabel: 'Switch on ErpJoy AI' }))) return;
    if (s && Number(cap) > Number(s.cap) && mode === 'getly'
      && !(await confirmDialog(`Raise the monthly AI limit from ${usd(s.cap, 0)} to ${usd(Number(cap) || 0, 0)}? You could be charged up to the new amount.`, { confirmLabel: 'Raise limit' }))) return;
    saveNow();
  };
  const saveNow = () => busy.run(async () => {
    try {
      await rpc('core', 'ai_configure', { p_mode: mode, p_cap: Number(cap), p_accept_getly: mode === 'getly' && accept });
      toast.success(mode === 'off' ? 'AI is off' : mode === 'own_key' ? 'AI is on with your own key' : 'ErpJoy AI is on');
      setAccept(false);
      await load();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  if (error) return <div className="stack"><Head /><ErrorNotice message={error} onRetry={load} /></div>;
  if (!s) return <div className="stack"><Head /><div role="status" aria-label="Loading AI settings"><SkeletonStats /></div></div>;
  const canSave = s.can_manage && !busy.busy && (mode !== 'own_key' || s.has_key) && (mode !== 'getly' || accept || !!s.terms_accepted_at);
  const changed = mode !== s.mode || Number(cap) !== Number(s.cap);
  const per1k = (inTok: number, outTok: number, p = s.price) => (inTok * p.input + outTok * p.output) / 1_000_000;

  return (
    <div className="stack">
      <Head />

      <div className="stats">
        <Stat label="AI is" value={s.mode === 'off' ? 'Off' : s.mode === 'own_key' ? 'On, your key' : 'On, ErpJoy AI'} tone={s.mode === 'off' ? undefined : 'good'} />
        <Stat label="Calls this month" value={s.month.calls.toLocaleString()} />
        <Stat label="Owed to ErpJoy this month" value={usd(s.month.charge)} note={s.mode === 'own_key' ? 'Nothing: your key is billed by Anthropic' : bill?.live ? (bill.card ? `Charged to ${bill.card.brand} ••${bill.card.last4} after the month ends` : 'Charged to your card after the month ends') : 'Not charged to a card yet'} />
        <Stat label="Monthly limit" value={usd(s.cap, 0)} note={`${usd(Math.max(0, s.cap - s.month.counted))} left`} />
      </div>

      <Card title="How AI works for your company">
        <fieldset disabled={!s.can_manage || busy.busy} style={{ border: 0, padding: 0, margin: 0, display: 'grid', gap: 12 }}>
          <label className="card" style={OPTION_STYLE}>
            <input type="radio" name="mode" checked={mode === 'off'} onChange={() => setMode('off')} />
            <span><b>Off (recommended)</b><br /><span className="muted small">Everything that works on rules keeps working. Features that need AI say so and stay off.</span></span>
          </label>
          <label className="card" style={OPTION_STYLE}>
            <input type="radio" name="mode" checked={mode === 'own_key'} onChange={() => setMode('own_key')} />
            <span><b>Use your own Anthropic API key</b><br />
              <span className="muted small">Anthropic bills you directly at their price; ErpJoy charges nothing. Model: {s.model}. Your key is encrypted and never shown again.</span>
              {s.has_key ? <span className="small" style={NOTE_STYLE}>Key saved, ending <b>{s.key_last4}</b>.</span>
                : <span className="small" style={NOTE_STYLE}>Add your key below first.</span>}
            </span>
          </label>
          <label className="card" style={OPTION_STYLE}>
            <input type="radio" name="mode" checked={mode === 'getly'} onChange={() => setMode('getly')} />
            <span><b>Use ErpJoy AI</b><br />
              <span className="muted small">
                No key needed. Model {s.model}. Price: {usd(s.price.input)} per million input tokens and {usd(s.price.output)} per million output tokens,
                which is {s.price.markup}x what the same calls cost with your own key ({usd(s.price.provider_input)} / {usd(s.price.provider_output)}).
                A typical request (2,000 tokens in, 500 out) costs about {usd(per1k(2000, 500), 4)}.
              </span>
              {bill?.live && (bill.card
                ? <span className="small" style={NOTE_STYLE}>Billed monthly to the card on file, {bill.card.brand} ending <b>{bill.card.last4}</b>. <a href="/dashboard/api?tab=billing">Change card</a></span>
                : <span className="small" style={NOTE_STYLE}>Needs a card: usage is charged to it after each month. <a href="/dashboard/api?tab=billing">Add a card in Developer API → Billing</a></span>)}
              {bill?.block === 'failed' && <span className="badge overdue" style={{ display: 'inline-block', marginTop: 6 }}>Last bill could not be charged. Update the card to keep using ErpJoy AI.</span>}
            </span>
          </label>
          {mode === 'getly' && !s.terms_accepted_at && (
            <label className="small" style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
              <input type="checkbox" checked={accept} onChange={(e) => setAccept(e.target.checked)} />
              <span>I understand ErpJoy AI costs {s.price.markup}x what using our own key would, and that usage is charged to our card after each month, up to the monthly limit.</span>
            </label>
          )}
          <label className="small" style={{ maxWidth: 260 }}>Monthly limit (USD)
            <input type="number" inputMode="numeric" min={0} max={10000} step={1} value={cap} onChange={(e) => setCap(e.target.value)} />
            <span className="muted">AI stops for the rest of the month when this is reached.</span>
          </label>
          {s.can_manage ? (
            <div><button type="button" className="btn" disabled={!canSave || !changed} onClick={save}>{busy.busy ? 'Saving…' : 'Save'}</button></div>
          ) : <p className="muted small">Only the owner or an admin can change this.</p>}
        </fieldset>
      </Card>

      {s.can_manage && (
        <Card title="Your Anthropic API key">
          <form onSubmit={saveKey} style={{ display: 'grid', gap: 8, maxWidth: 520 }}>
            <label className="small">{s.has_key ? `Replace the key ending ${s.key_last4}` : 'API key'}
              <input type="password" autoComplete="off" spellCheck={false} placeholder="sk-ant-…" value={key} onChange={(e) => setKey(e.target.value)} />
            </label>
            <span className="muted small">We check the key with Anthropic (free), then store it encrypted. Create one at console.anthropic.com.</span>
            <div style={{ display: 'flex', gap: 8 }}>
              <button type="submit" className="btn" disabled={busy.busy || !key.trim()}>{busy.busy ? 'Checking…' : 'Check and save'}</button>
              {s.has_key && <button type="button" className="btn ghost" disabled={busy.busy} onClick={removeKey}>Remove key</button>}
            </div>
          </form>
        </Card>
      )}

      {s.can_manage && (
        <Card title="Usage this month" aside={<span className="muted small">{s.month.calls.toLocaleString()} calls</span>}>
          {s.by_feature && Object.keys(s.by_feature).length > 0 && (
            <ul className="plain" style={{ marginBottom: 12 }}>
              {Object.entries(s.by_feature).map(([f, v]) => <li key={f}>{FEATURES[f] || f}: {v.calls.toLocaleString()} calls, {usd(v.charge, 4)} owed</li>)}
            </ul>
          )}
          {recent.length === 0 ? <EmptyState compact icon="sparkle" title="No AI calls yet" line={s.mode === 'off' ? 'AI is off, so nothing is used or charged.' : 'Calls show here as soon as a feature uses AI.'} /> : (
            <div className="table-wrap" style={TABLE_WRAP_STYLE}><table>
              <thead><tr><SortTh sortKey="at" sort={recentSort.sort} onSort={recentSort.toggle}>When</SortTh><SortTh sortKey="feature" sort={recentSort.sort} onSort={recentSort.toggle}>Feature</SortTh><SortTh sortKey="by" sort={recentSort.sort} onSort={recentSort.toggle}>By</SortTh><SortTh numeric sortKey="input" sort={recentSort.sort} onSort={recentSort.toggle}>Tokens in</SortTh><SortTh numeric sortKey="output" sort={recentSort.sort} onSort={recentSort.toggle}>Tokens out</SortTh><SortTh numeric sortKey="charge" sort={recentSort.sort} onSort={recentSort.toggle}>Owed to ErpJoy</SortTh></tr></thead>
              <tbody>{recentSort.sorted.map((r, i) => (
                <tr key={i}><td>{new Date(r.at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}</td><td>{FEATURES[r.feature] || r.feature}</td><td className="muted small">{r.by || ''}</td>
                  <td className="num">{r.input.toLocaleString()}</td><td className="num">{r.output.toLocaleString()}</td><td className="num">{r.mode === 'getly' ? usd(r.charge, 4) : 'Your key'}</td></tr>
              ))}</tbody>
            </table></div>
          )}
        </Card>
      )}

      {s.can_manage && bill && bill.bills.length > 0 && (
        <Card title="ErpJoy AI bills">
          <div className="table-wrap" style={TABLE_WRAP_STYLE}><table>
            <thead><tr><th>Month</th><th className="num">Calls</th><th className="num">Amount</th><th>Status</th><th></th></tr></thead>
            <tbody>{bill.bills.map((b) => (
              <tr key={b.month}>
                <td>{new Date(`${b.month}T00:00:00Z`).toLocaleString(undefined, { month: 'long', year: 'numeric', timeZone: 'UTC' })}</td>
                <td className="num">{b.calls.toLocaleString()}</td><td className="num">{usd(b.amount)}</td>
                <td><span className={`badge ${BILL_STATUS[b.status] ?? ''}`} title={b.error || undefined}>{b.status === 'waived' ? 'Under 50¢, not charged' : b.status}</span></td>
                <td>{b.url && <a href={b.url} target="_blank" rel="noreferrer">Invoice</a>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        </Card>
      )}

      <ModelRouting />

      <Card title="Which features use AI">
        <ul className="plain">
          {Object.values(FEATURES).map((f) => <li key={f}>{f}</li>)}
        </ul>
        <p className="muted small" style={{ marginTop: 8 }}>Everything else in ErpJoy, including the CEO view’s explanations, decisions and reports, works on rules and never uses AI.</p>
      </Card>
    </div>
  );
}

function Head() {
  return (
    <div className="page-head"><div><h1>AI</h1><p className="muted">Off by default. Switch it on only for the features that need it, with your own key or ErpJoy AI.</p></div></div>
  );
}
