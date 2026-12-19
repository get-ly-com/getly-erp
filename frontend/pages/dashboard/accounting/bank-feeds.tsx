import { ChangeEvent, useCallback, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import { gocardlessApi } from '@/lib/connectClient';
import { rpc } from '@/lib/db';
import { isMt940, isoDate, num, parseCsv, parseMt940, parseOfx, type Parsed } from '@/lib/statements';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function BankFeeds() {
  return <AppShell><Feeds /></AppShell>;
}

type Option = { id: string; label?: string; name?: string; rate?: number; type?: string; to_review?: number };
type Overview = {
  role: string; currency: string;
  cash_accounts: Option[]; post_accounts: Option[]; customers: Option[]; vendors: Option[]; tax_rates: Option[];
  connections: { id: string; account_id: string; account_label: string; provider: string; status: string; institution_name: string | null;
    account_mask: string | null; last_sync_at: string | null; last_result: any; last_error: string | null; has_token: boolean }[];
};
type Candidate = { kind: 'invoice' | 'bill'; target_id: string; label: string; owed: number; confidence: number };
type Line = { id: string; date: string; amount: number; description: string; counterparty: string | null; reference: string | null;
  source: string; status: string; rule: any; candidates: Candidate[] | null };
type Providers = { plaid: boolean; plaid_env: string; gocardless_bank_data: boolean; saltedge: boolean };

// ---------------------------------------------------------------- file parsers (run in the browser)

function parseCamt(text: string): Parsed[] {
  const doc = new DOMParser().parseFromString(text, 'application/xml');
  if (doc.getElementsByTagName('parsererror').length) throw new Error('The XML file could not be read');
  const all = (el: Element | Document, name: string) => Array.from(el.getElementsByTagNameNS('*', name));
  const first = (el: Element, name: string) => all(el, name)[0]?.textContent?.trim() || '';
  const entries = all(doc, 'Ntry');
  if (!entries.length) throw new Error('No entries (Ntry) were found. Is this a CAMT.053 statement?');
  return entries.filter((e) => !first(e, 'Sts') || /BOOK/i.test(first(e, 'Sts'))).map((e) => {
    const amtEl = all(e, 'Amt')[0];
    const sign = first(e, 'CdtDbtInd') === 'DBIT' ? -1 : 1;
    const bookg = all(e, 'BookgDt')[0];
    const date = bookg ? (first(bookg, 'Dt') || first(bookg, 'DtTm')) : first(e, 'ValDt');
    const debtor = all(e, 'Dbtr')[0]; const creditor = all(e, 'Cdtr')[0];
    const party = sign > 0 ? (debtor && first(debtor, 'Nm')) : (creditor && first(creditor, 'Nm'));
    const info = all(e, 'Ustrd').map((u) => u.textContent?.trim()).filter(Boolean).join(' ') || first(e, 'AddtlNtryInf');
    return { provider_txn_id: first(e, 'AcctSvcrRef') || first(e, 'NtryRef') || undefined, date: isoDate(date),
      amount: sign * Math.abs(num(amtEl?.textContent || '')), description: [party, info].filter(Boolean).join(' · ') || 'Bank entry',
      counterparty: party || undefined, reference: first(e, 'EndToEndId') || first(e, 'Ref') || undefined,
      currency: amtEl?.getAttribute('Ccy') || undefined };
  });
}

type FileSource = 'csv' | 'ofx' | 'camt053' | 'mt940' | 'mobile_money';

function parseFile(name: string, text: string): { source: FileSource; lines: Parsed[] } {
  const lower = name.toLowerCase();
  let source: FileSource;
  let lines: Parsed[];
  if (lower.endsWith('.xml') || /camt\.05[234]/i.test(text.slice(0, 2000))) { source = 'camt053'; lines = parseCamt(text); }
  else if (lower.endsWith('.ofx') || lower.endsWith('.qfx') || /<OFX>/i.test(text)) { source = 'ofx'; lines = parseOfx(text); }
  else if (/\.(sta|mt940|940|swi)$/.test(lower) || isMt940(text.slice(0, 5000))) { source = 'mt940'; lines = parseMt940(text); }
  else { const csv = parseCsv(text, name); source = csv.mobile ? 'mobile_money' : 'csv'; lines = csv.lines; }
  const valid = lines.filter((l) => l.date && l.description && Number.isFinite(l.amount) && l.amount !== 0)
    .map((l) => ({ ...l, amount: Math.round(l.amount * 100) / 100 }));
  // Two identical lines on one day are both real: number them so the hash keeps both
  const seen: Record<string, number> = {};
  for (const l of valid) {
    if (l.provider_txn_id) continue;
    const key = `${l.date}|${l.amount}|${l.description.toLowerCase()}`;
    seen[key] = (seen[key] || 0) + 1;
    l.occurrence = seen[key];
  }
  if (!valid.length) throw new Error('No usable lines were found in that file');
  return { source, lines: valid };
}

// ---------------------------------------------------------------- Plaid Link

const PLAID_SCRIPT = 'https://cdn.plaid.com/link/v2/stable/link-initialize.js';
const loadPlaid = () => new Promise<any>((resolve, reject) => {
  const w = window as any;
  if (w.Plaid) return resolve(w.Plaid);
  const tag = document.createElement('script');
  tag.src = PLAID_SCRIPT;
  tag.onload = () => (w.Plaid ? resolve(w.Plaid) : reject(new Error('Plaid did not load')));
  tag.onerror = () => reject(new Error('The Plaid connect screen could not load'));
  document.head.appendChild(tag);
});

const PROVIDER_LABEL: Record<string, string> = { plaid: 'Plaid', gocardless_bank_data: 'GoCardless Bank Data', saltedge: 'Salt Edge', file: 'File import' };

// ---------------------------------------------------------------- page

function Feeds() {
  const [data, setData] = useState<Overview | null>(null);
  const [providers, setProviders] = useState<Providers | null>(null);
  const [account, setAccount] = useState('');
  const [status, setStatus] = useState('review');
  const [lines, setLines] = useState<Line[] | null>(null);
  const [rules, setRules] = useState<any[]>([]);
  const [ruleDraft, setRuleDraft] = useState<any | null>(null);
  const [picks, setPicks] = useState<Record<string, { account?: string; tax?: string; memo?: string }>>({});
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const manager = data?.role === 'owner' || data?.role === 'admin';

  const loadOverview = useCallback(async () => {
    try {
      const d = await rpc<Overview>('accounting', 'feed_hub_overview');
      setData(d);
      setAccount((a) => a || d.cash_accounts[0]?.id || '');
      setRules(await rpc<any[]>('accounting', 'feed_rules_list'));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);

  const loadQueue = useCallback(async () => {
    if (!account) return;
    try { setLines(await rpc<Line[]>('accounting', 'feed_review_queue', { p_account: account, p_status: status })); }
    catch (err: any) { toast.error('Could not load the bank lines', { detail: err.message }); }
  }, [account, status]);

  useEffect(() => { loadOverview(); api.get('/api/accounting/bank-feeds/providers').then(setProviders).catch(() => setProviders(null)); }, [loadOverview]);
  useEffect(() => { setLines(null); loadQueue(); }, [loadQueue]);

  const refresh = async () => { await Promise.all([loadOverview(), loadQueue()]); };

  const onFile = (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = '';
    if (!file || !account) return;
    run(async () => {
      try {
        if (file.size > 5 * 1024 * 1024) throw new Error('Choose a file under 5 MB');
        const { source, lines: parsed } = parseFile(file.name, await file.text());
        if (parsed.length > 5000) throw new Error('Import at most 5,000 lines at a time');
        const r = await rpc<any>('accounting', 'ingest_feed_transactions', { p_account: account, p_connection: null, p_source: source, p_lines: parsed });
        toast.success(`${r.added} new ${r.added === 1 ? 'line' : 'lines'} imported`, {
          detail: `${r.skipped} already here or unreadable. ${r.auto_posted || 0} posted by your rules.`
        });
        await refresh();
      } catch (err: any) { toast.error('The file was not imported', { detail: err.message }); }
    });
  };

  const connectPlaid = () => run(async () => {
    try {
      const [Plaid, token] = await Promise.all([loadPlaid(), api.post('/api/accounting/bank-feeds/plaid/link-token', {})]);
      await new Promise<void>((resolve) => {
        const handler = Plaid.create({
          token: token.link_token,
          onSuccess: async (publicToken: string, meta: any) => {
            try {
              await api.post('/api/accounting/bank-feeds/plaid/exchange', {
                account_id: account, public_token: publicToken,
                institution_name: meta?.institution?.name, external_account_id: meta?.accounts?.[0]?.id
              });
              toast.success('Bank connected', { detail: 'Press Sync to bring in transactions.' });
              await refresh();
            } catch (err: any) { toast.error('The bank connected, but the link could not be saved', { detail: err.message }); }
            resolve();
          },
          onExit: () => resolve()
        });
        handler.open();
      });
    } catch (err: any) { toast.error('Could not open the bank connection', { detail: err.message }); }
  });

  // GoCardless Bank Account Data (EU and UK): pick a bank, consent at the bank, come back here
  const [gc, setGc] = useState<{ configured: boolean; sandbox_institution: string } | null>(null);
  const [gcCountry, setGcCountry] = useState('GB');
  const [gcBanks, setGcBanks] = useState<{ id: string; name: string; days: number }[] | null>(null);
  const [gcBank, setGcBank] = useState('');
  useEffect(() => { gocardlessApi('status').then(setGc).catch(() => setGc(null)); }, []);
  useEffect(() => {
    const back = new URLSearchParams(window.location.search).get('gc');
    if (!back) return;
    window.history.replaceState(null, '', window.location.pathname);
    run(async () => {
      try {
        const r = await gocardlessApi('finish', { connection_id: back });
        toast.success('Bank connected', { detail: `${r.account_name}. Press Sync to bring in transactions.` });
      } catch (err: any) { toast.error('The bank connection did not finish', { detail: err.message }); }
      await refresh();
    });
  }, []); // eslint-disable-line react-hooks/exhaustive-deps
  const loadGcBanks = (country: string) => run(async () => {
    setGcCountry(country); setGcBanks(null); setGcBank('');
    try { setGcBanks((await gocardlessApi('institutions', { country })).institutions); }
    catch (err: any) { toast.error('Could not list banks', { detail: err.message }); }
  });
  const connectGc = () => run(async () => {
    const bank = gcBanks?.find((b) => b.id === gcBank);
    try {
      const r = await gocardlessApi('start', { account_id: account, institution_id: gcBank, institution_name: bank?.name, days: bank?.days });
      window.location.assign(r.link);
    } catch (err: any) { toast.error('Could not open the bank connection', { detail: err.message }); }
  });

  const sync = (id: string, provider = 'plaid') => run(async () => {
    try {
      const r = provider === 'gocardless_bank_data'
        ? await gocardlessApi('sync', { connection_id: id })
        : await api.post(`/api/accounting/bank-feeds/${id}/sync`, {});
      toast.success(r.added ? `${r.added} new ${r.added === 1 ? 'line' : 'lines'} from the bank` : 'Up to date', {
        detail: r.auto_posted ? `${r.auto_posted} posted by your rules.` : undefined
      });
    } catch (err: any) { toast.error('Sync did not work', { detail: err.message }); }
    await refresh();
  });

  const disconnect = (id: string) => run(async () => {
    if (!(await confirmDialog('Stop this bank feed? Lines already imported stay in your books.'))) return;
    try { await rpc('accounting', 'disconnect_feed', { p_connection: id }); await refresh(); }
    catch (err: any) { toast.error('Not disconnected', { detail: err.message }); }
  });

  const offerRule = (line: Line, target: { account_id?: string; customer_id?: string; vendor_id?: string; tax_rate_id?: string; memo?: string }) => {
    if (!manager || line.rule) return;
    const words = (line.counterparty || line.description).split(/[\s·*#/]+/).filter((w) => w.length > 2 && !/\d{3,}/.test(w)).slice(0, 2).join(' ');
    setRuleDraft({ name: words || line.description.slice(0, 40), description_contains: words, direction: line.amount < 0 ? 'out' : 'in',
      bank_account_id: account, auto_post: false, ...target });
  };

  const accept = (line: Line, target: { account?: string; invoice?: string; bill?: string; tax?: string; memo?: string }) => run(async () => {
    try {
      await rpc('accounting', 'accept_feed_line', { p_txn: line.id, p_account: target.account || null, p_invoice: target.invoice || null,
        p_bill: target.bill || null, p_tax_rate: target.tax || null, p_memo: target.memo || null });
      toast.success(target.account ? 'Posted' : 'Matched and payment recorded');
      if (target.account) offerRule(line, { account_id: target.account, tax_rate_id: target.tax, memo: target.memo });
      await refresh();
    } catch (err: any) { toast.error('Not posted', { detail: err.message }); }
  });

  const ignore = (line: Line, on: boolean) => run(async () => {
    try { await rpc('accounting', 'ignore_feed_line', { p_txn: line.id, p_ignored: on }); await loadQueue(); }
    catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });

  const saveRule = () => run(async () => {
    try {
      await rpc('accounting', 'save_feed_rule', { p_id: ruleDraft.id || null, p_rule: ruleDraft });
      setRuleDraft(null);
      const r = await rpc<any>('accounting', 'apply_feed_rules', { p_account: account });
      toast.success('Rule saved', { detail: `It fits ${r.matched_rules} waiting ${r.matched_rules === 1 ? 'line' : 'lines'}; ${r.posted} posted.` });
      await refresh();
    } catch (err: any) { toast.error('Rule not saved', { detail: err.message }); }
  });

  const removeRule = (id: string) => run(async () => {
    if (!(await confirmDialog('Delete this rule? Lines it already posted stay posted.'))) return;
    try { await rpc('accounting', 'delete_feed_rule', { p_id: id }); await refresh(); }
    catch (err: any) { toast.error('Not deleted', { detail: err.message }); }
  });

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice message={error} onRetry={refresh} /> : <SkeletonTable rows={6} columns={5} />}</div>;
  if (!data.cash_accounts.length) {
    return <div className="stack"><AccountingNav /><p className="notice">Add a bank or cash account to your chart of accounts first.</p></div>;
  }
  const feeds = data.connections.filter((c) => c.account_id === account);
  const broken = data.connections.filter((c) => c.status === 'reconnect' || !!c.last_error);
  const waiting = data.cash_accounts.filter((a) => Number(a.to_review) > 0);
  const waitingTotal = waiting.reduce((n, a) => n + Number(a.to_review || 0), 0);
  const setPick = (id: string, patch: object) => setPicks((p) => ({ ...p, [id]: { ...p[id], ...patch } }));

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>Bank feeds</h1>
          <span className="muted">Bring in bank lines automatically or from a file, let your rules post the routine ones, and review the rest.</span>
        </div>
        <select aria-label="Bank account" value={account} onChange={(e) => setAccount(e.target.value)}>
          {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.label}{a.to_review ? ` (${a.to_review} to review)` : ''}</option>)}
        </select>
      </div>

      {(broken.length > 0 || waitingTotal > 0) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {broken.map((c) => <li key={c.id}>{c.account_label}: {c.status === 'reconnect' ? 'reconnect needed' : 'last sync failed'}{c.account_id !== account && <> <button type="button" className="small ghost" onClick={() => setAccount(c.account_id)}>Open</button></>}</li>)}
            {waitingTotal > 0 && <li>{waitingTotal} bank line{waitingTotal === 1 ? '' : 's'} to review across {waiting.length} account{waiting.length === 1 ? '' : 's'}{waiting.length === 1 && waiting[0].id !== account && <> <button type="button" className="small ghost" onClick={() => { setAccount(waiting[0].id); setStatus('review'); }}>Open</button></>}</li>}
          </ul>
        </div>
      )}

      <NightlyMatch manager={manager} onDone={refresh} />
      <SureMatches account={account} onDone={refresh} />

      <div className="card">
        <h2>Connections</h2>
        {feeds.length > 0 ? (
          <div className="table-wrap"><table>
            <thead><tr><th>Provider</th><th>Bank</th><th>Status</th><th>Last sync</th><th /></tr></thead>
            <tbody>{feeds.map((c) => (
              <tr key={c.id}>
                <td>{PROVIDER_LABEL[c.provider]}</td>
                <td>{c.institution_name || '—'} {c.account_mask && <span className="muted">··{c.account_mask}</span>}</td>
                <td>{c.status === 'reconnect' ? <span className="badge overdue">Reconnect needed</span> : c.last_error ? <span className="badge failed">Did not sync</span> : c.status}
                  {c.last_error && <div className="small muted">{c.last_error}</div>}</td>
                <td className="small">{c.last_sync_at ? formatDate(c.last_sync_at) : 'Not yet'}
                  {c.last_result && !c.last_error && <div className="muted">{c.last_result.added ?? 0} new of {c.last_result.received ?? 0}</div>}</td>
                <td><div className="row-actions">
                  {(c.provider === 'plaid' || c.provider === 'gocardless_bank_data') && c.has_token && manager && <button className="small" disabled={busy} onClick={() => sync(c.id, c.provider)}>Sync</button>}
                  {manager && <button className="small ghost" disabled={busy} onClick={() => disconnect(c.id)}>Disconnect</button>}
                </div></td>
              </tr>))}
            </tbody>
          </table></div>
        ) : <p className="muted">No live feed for this account yet.</p>}
        <div className="row-actions">
          {providers?.plaid
            ? manager && <button className="primary" disabled={busy} onClick={connectPlaid}>Connect with Plaid{providers.plaid_env !== 'production' ? ` (${providers.plaid_env})` : ''}</button>
            : <span className="notice">Plaid (US, Canada) needs keys: PLAID_CLIENT_ID, PLAID_SECRET.</span>}
          <label className="button">
            Import a statement (CSV, MT940, CAMT.053, OFX, M-Pesa or other mobile money)
            <input type="file" hidden accept=".csv,.txt,.sta,.mt940,.940,.ofx,.qfx,.xml,text/csv,text/plain,application/xml" disabled={busy} onChange={onFile} />
          </label>
        </div>
        {gc?.configured ? manager && (
          <div className="row-actions" style={{ flexWrap: 'wrap', alignItems: 'end' }}>
            <label className="small">Bank country (EU, UK)
              <select value={gcCountry} disabled={busy} onChange={(e) => loadGcBanks(e.target.value)}>
                {['GB', 'IE', 'DE', 'FR', 'ES', 'IT', 'NL', 'BE', 'AT', 'PT', 'FI', 'SE', 'DK', 'NO', 'PL', 'CZ', 'EE', 'LV', 'LT', 'LU', 'GR', 'HU', 'RO', 'BG', 'HR', 'SI', 'SK', 'IS', 'MT', 'CY'].map((c) => <option key={c} value={c}>{c}</option>)}
              </select>
            </label>
            {gcBanks ? (
              <label className="small">Bank
                <select value={gcBank} disabled={busy} onChange={(e) => setGcBank(e.target.value)}>
                  <option value="">Choose your bank</option>
                  <option value={gc.sandbox_institution}>Sandbox Finance (test bank)</option>
                  {gcBanks.map((b) => <option key={b.id} value={b.id}>{b.name}</option>)}
                </select>
              </label>
            ) : <button className="small" disabled={busy} onClick={() => loadGcBanks(gcCountry)}>Find my bank</button>}
            {gcBank && <button className="primary" disabled={busy || !account} onClick={connectGc}>Connect with GoCardless</button>}
          </div>
        ) : <p className="small muted">GoCardless Bank Data (EU, UK) needs keys: GOCARDLESS_SECRET_ID, GOCARDLESS_SECRET_KEY.</p>}
        <p className="small muted">Lines are deduplicated by the bank’s transaction id, or by date, amount and description, so importing the same file twice is safe.</p>
      </div>

      <div className="card">
        <div className="page-head">
          <h2>Review queue</h2>
          <Segmented label="Show" size="sm" value={status} onChange={setStatus}
            options={[{ value: 'review', label: 'To review' }, { value: 'posted', label: 'Posted' }, { value: 'matched', label: 'Matched' }, { value: 'ignored', label: 'Ignored' }]} />
        </div>
        {lines && <p className="sr-only" role="status" aria-live="polite">{`${lines.length} ${lines.length === 1 ? 'line' : 'lines'}`}</p>}
        {!lines ? <SkeletonTable rows={5} columns={4} /> : lines.length === 0 ? <EmptyState compact icon="inbox" title="Nothing here" line="No bank lines with this status." /> : (
          <div className="table-wrap"><table className={k.collapse}>
            <thead><tr><th>Date</th><th>Description</th><th className="num">Amount</th><th>What it is</th></tr></thead>
            <tbody>{lines.map((l) => {
              const p = picks[l.id] || {};
              const pickAccount = p.account ?? l.rule?.account_id ?? '';
              const pickTax = p.tax ?? l.rule?.tax_rate_id ?? '';
              return (
                <tr key={l.id}>
                  <td className="small">{formatDate(l.date)}</td>
                  <td>{l.description}{l.reference && <div className="small muted">Ref {l.reference}</div>}
                    {l.rule && <div className="small"><span className="badge">Rule: {l.rule.name}</span></div>}</td>
                  <td className="num">{money(l.amount)}</td>
                  <td>
                    {l.status !== 'review' ? (l.status === 'ignored'
                      ? <button className="small ghost" disabled={busy} onClick={() => ignore(l, false)}>Bring back</button>
                      : <span className="muted">{l.status === 'posted' ? 'Posted' : 'Matched'}</span>) : (
                      <div className="stack">
                        {(l.candidates || []).map((c) => (
                          <div key={c.target_id} className="row-actions">
                            <span className="small">{c.label} · owed {money(c.owed)} · <strong>{c.confidence}%</strong></span>
                            <button className="small" disabled={busy}
                              onClick={() => accept(l, c.kind === 'invoice' ? { invoice: c.target_id } : { bill: c.target_id })}>Match</button>
                          </div>
                        ))}
                        <div className="row-actions">
                          <select aria-label="Post to account" value={pickAccount} onChange={(e) => setPick(l.id, { account: e.target.value })}>
                            <option value="">Post to account…</option>
                            {data.post_accounts.filter((a) => !(l.amount < 0 && a.type === 'revenue') && !(l.amount > 0 && a.type === 'expense'))
                              .map((a) => <option key={a.id} value={a.id}>{a.label}</option>)}
                          </select>
                          {data.tax_rates.length > 0 && (
                            <select aria-label="Tax" value={pickTax} onChange={(e) => setPick(l.id, { tax: e.target.value })}>
                              <option value="">No tax</option>
                              {data.tax_rates.map((t) => <option key={t.id} value={t.id}>{t.name} ({t.rate}%)</option>)}
                            </select>
                          )}
                          <button className="small" disabled={busy || !pickAccount}
                            onClick={() => accept(l, { account: pickAccount, tax: pickTax || undefined, memo: l.rule?.memo })}>Post</button>
                          <button className="small ghost" disabled={busy} onClick={() => ignore(l, true)}>Ignore</button>
                          {manager && !l.rule && <button className="small ghost" disabled={busy}
                            onClick={() => offerRule(l, pickAccount ? { account_id: pickAccount, tax_rate_id: pickTax || undefined } : {})}>Make a rule</button>}
                        </div>
                      </div>
                    )}
                  </td>
                </tr>
              );
            })}</tbody>
          </table></div>
        )}
      </div>

      {ruleDraft && (
        <div className="card">
          <h2>{ruleDraft.id ? 'Edit rule' : 'Save a rule for lines like this'}</h2>
          <p className="small muted">Rules run on every new line. Fill in at least one condition. Turn on auto-post to skip the review queue.</p>
          <div className="form-grid">
            <label>Name<input value={ruleDraft.name || ''} onChange={(e) => setRuleDraft({ ...ruleDraft, name: e.target.value })} /></label>
            <label>Description contains<input value={ruleDraft.description_contains || ''} onChange={(e) => setRuleDraft({ ...ruleDraft, description_contains: e.target.value })} /></label>
            <label>Or matches pattern (regex)<input value={ruleDraft.description_regex || ''} onChange={(e) => setRuleDraft({ ...ruleDraft, description_regex: e.target.value })} /></label>
            <label>Counterparty contains<input value={ruleDraft.counterparty || ''} onChange={(e) => setRuleDraft({ ...ruleDraft, counterparty: e.target.value })} /></label>
            <label>Direction<select value={ruleDraft.direction} onChange={(e) => setRuleDraft({ ...ruleDraft, direction: e.target.value })}>
              <option value="any">Money in or out</option><option value="in">Money in</option><option value="out">Money out</option></select></label>
            <label>Amount from<input type="number" step="0.01" value={ruleDraft.min_amount ?? ''} onChange={(e) => setRuleDraft({ ...ruleDraft, min_amount: e.target.value })} /></label>
            <label>Amount to<input type="number" step="0.01" value={ruleDraft.max_amount ?? ''} onChange={(e) => setRuleDraft({ ...ruleDraft, max_amount: e.target.value })} /></label>
            <label>Post to account<select value={ruleDraft.account_id || ''} onChange={(e) => setRuleDraft({ ...ruleDraft, account_id: e.target.value, customer_id: '', vendor_id: '' })}>
              <option value="">—</option>{data.post_accounts.map((a) => <option key={a.id} value={a.id}>{a.label}</option>)}</select></label>
            <label>Or pay invoices of customer<select value={ruleDraft.customer_id || ''} onChange={(e) => setRuleDraft({ ...ruleDraft, customer_id: e.target.value, account_id: '', vendor_id: '' })}>
              <option value="">—</option>{data.customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
            <label>Or pay bills of vendor<select value={ruleDraft.vendor_id || ''} onChange={(e) => setRuleDraft({ ...ruleDraft, vendor_id: e.target.value, account_id: '', customer_id: '' })}>
              <option value="">—</option>{data.vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}</select></label>
            {data.tax_rates.length > 0 && <label>Tax<select value={ruleDraft.tax_rate_id || ''} onChange={(e) => setRuleDraft({ ...ruleDraft, tax_rate_id: e.target.value })}>
              <option value="">No tax</option>{data.tax_rates.map((t) => <option key={t.id} value={t.id}>{t.name} ({t.rate}%)</option>)}</select></label>}
            <label>Memo<input value={ruleDraft.memo || ''} onChange={(e) => setRuleDraft({ ...ruleDraft, memo: e.target.value })} /></label>
            <label><input type="checkbox" checked={!!ruleDraft.auto_post} onChange={(e) => setRuleDraft({ ...ruleDraft, auto_post: e.target.checked })} /> Auto-post without review</label>
          </div>
          <div className="row-actions">
            <button className="primary" disabled={busy} onClick={saveRule}>Save rule</button>
            <button className="ghost" disabled={busy} onClick={() => setRuleDraft(null)}>Not now</button>
          </div>
        </div>
      )}

      <div className="card">
        <h2>Rules</h2>
        {rules.length === 0 ? <EmptyState compact icon="inbox" title="No rules yet" line="Post a line and choose “Make a rule” to teach ErpJoy." /> : (
          <div className="table-wrap"><table>
            <thead><tr><th>Rule</th><th>When</th><th>Then</th><th className="num">Used</th><th /></tr></thead>
            <tbody>{rules.map((r) => (
              <tr key={r.id}>
                <td>{r.name}{!r.is_active && <span className="muted"> (off)</span>}</td>
                <td className="small">{[r.description_contains && `contains “${r.description_contains}”`, r.description_regex && `matches /${r.description_regex}/`,
                  r.counterparty && `from “${r.counterparty}”`, r.direction !== 'any' && (r.direction === 'in' ? 'money in' : 'money out'),
                  (r.min_amount != null || r.max_amount != null) && `amount ${r.min_amount ?? 0}–${r.max_amount ?? '∞'}`].filter(Boolean).join(', ')}</td>
                <td className="small">{r.target}{r.auto_post && <span className="badge">Auto-post</span>}</td>
                <td className="num">{r.times_applied}</td>
                <td>{manager && <div className="row-actions">
                  <button className="small ghost" disabled={busy} onClick={() => setRuleDraft({ ...r })}>Edit</button>
                  <button className="small ghost" disabled={busy} onClick={() => removeRule(r.id)}>Delete</button>
                </div>}</td>
              </tr>))}
            </tbody>
          </table></div>
        )}
      </div>
    </div>
  );
}

// Auto-Match (migration 5311): lines whose best match is certain (exact amount owed and the invoice or bill number
// in the bank text, no close second) are matched together. Each still goes through the normal payment posting.
type Sure = { txn_id: string; date: string; description: string; amount: number; kind: 'invoice' | 'bill'; label: string; confidence: number };
type Stats = { total: number; waiting: number; matched: number; posted: number; by_rule: number; done_pct: number | null };

function SureMatches({ account, onDone }: { account: string; onDone: () => Promise<void> }) {
  const [sure, setSure] = useState<Sure[]>([]);
  const [stats, setStats] = useState<Stats | null>(null);
  const [busy, setBusy] = useState(false);
  const load = useCallback(async () => {
    if (!account) return;
    try {
      const [s, st] = await Promise.all([
        rpc<Sure[]>('accounting', 'feed_sure_matches', { p_account: account }),
        rpc<Stats>('accounting', 'feed_match_stats')
      ]);
      setSure(s || []); setStats(st);
    } catch { setSure([]); }
  }, [account]);
  useEffect(() => { load(); }, [load]);

  const acceptAll = async () => {
    if (!(await confirmDialog(`Match ${sure.length} line${sure.length === 1 ? '' : 's'}? Each records the payment against the invoice or bill shown.`))) return;
    setBusy(true);
    try {
      const r = await rpc<{ matched: number; skipped: number; failed: { error: string }[] }>('accounting', 'feed_accept_sure', { p_txns: sure.map((x) => x.txn_id) });
      toast.success(`${r.matched} matched`, { detail: r.skipped || r.failed.length ? `${r.skipped} changed since the list was shown, ${r.failed.length} failed${r.failed[0] ? `: ${r.failed[0].error}` : ''}` : undefined });
      await onDone(); await load();
    } catch (err: any) { toast.error('Matching failed', { detail: err.message }); }
    finally { setBusy(false); }
  };

  if (!sure.length && !stats?.total) return null;
  return (
    <section className="card stack" aria-label="Sure matches">
      <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap', gap: 12 }}>
        <div>
          <strong>{sure.length ? `${sure.length} line${sure.length === 1 ? '' : 's'} with a sure match` : 'No sure matches waiting'}</strong>
          {stats && stats.total > 0 && (
            <p className="muted" style={{ margin: 0 }}>Last 90 days: {stats.done_pct ?? 0}% of lines dealt with ({stats.matched + stats.posted} of {stats.total} lines), {stats.by_rule} by your rules, {stats.waiting} waiting.</p>
          )}
        </div>
        {sure.length > 0 && <button type="button" className="primary" disabled={busy} onClick={acceptAll}>{busy ? 'Matching…' : 'Match all'}</button>}
      </div>
      {sure.length > 0 && (
        <ul style={{ margin: 0 }}>
          {sure.slice(0, 8).map((x) => <li key={x.txn_id}>{formatDate(x.date)} · {x.description} · {money(Math.abs(x.amount))} → {x.label}</li>)}
          {sure.length > 8 && <li className="muted">and {sure.length - 8} more</li>}
        </ul>
      )}
    </section>
  );
}

// Nightly auto-match (migration 8690): every night ErpJoy looks for sure matches. Suggestions are on by default;
// auto-confirm (match them for you, through the same posting as "Match all") stays off until a manager turns it on.
type AutoMatch = {
  suggest_on: boolean; auto_confirm: boolean; matched_7d: number;
  last_run: null | { ran_at: string; trigger: string; matched: number; suggestions: number; skipped: number; failed: number; error: string | null;
    lines: { txn_id: string; description: string; amount: number; label: string }[] };
};

function NightlyMatch({ manager, onDone }: { manager: boolean; onDone: () => Promise<void> }) {
  const [st, setSt] = useState<AutoMatch | null>(null);
  const [busy, setBusy] = useState(false);
  const load = useCallback(async () => {
    try { setSt(await rpc<AutoMatch>('accounting', 'bank_auto_match_get')); } catch { setSt(null); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = async (suggest: boolean, auto: boolean) => {
    if (auto && !st?.auto_confirm && !(await confirmDialog('Match sure lines automatically every night? Only lines with the exact amount and the invoice or bill number in the bank text, and no close second match, are matched. Your bank rules also run.'))) return;
    setBusy(true);
    try { setSt(await rpc<AutoMatch>('accounting', 'bank_auto_match_set', { p_suggest_on: suggest, p_auto_confirm: auto })); toast.success('Saved'); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    finally { setBusy(false); }
  };
  const runNow = async () => {
    setBusy(true);
    try {
      const r = await rpc<{ matched?: number; suggestions?: number; skipped?: string }>('accounting', 'bank_auto_match_run_now');
      toast.success(r.skipped === 'off' ? 'Auto-match is off' : `${r.matched ?? 0} matched, ${r.suggestions ?? 0} suggestions waiting`);
      await onDone(); await load();
    } catch (err: any) { toast.error('Run failed', { detail: err.message }); }
    finally { setBusy(false); }
  };

  if (!st) return null;
  const last = st.last_run;
  return (
    <section className="card stack" aria-label="Nightly matching">
      <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap', gap: 12 }}>
        <div>
          <strong>Nightly matching</strong>
          <p className="muted" style={{ margin: 0 }}>
            {last ? `Last run ${formatDate(last.ran_at)}: ${last.matched} matched, ${last.suggestions} suggestion${last.suggestions === 1 ? '' : 's'} waiting${last.failed ? `, ${last.failed} failed` : ''}${last.error ? ` (error: ${last.error})` : ''}. ${st.matched_7d} matched in the last 7 days.` : 'Has not run yet. It runs every night.'}
          </p>
        </div>
        <div className="row" style={{ gap: 12, flexWrap: 'wrap' }}>
          <label className="row" style={{ gap: 6 }}>
            <input type="checkbox" checked={st.suggest_on} disabled={!manager || busy} onChange={(e) => save(e.target.checked, st.auto_confirm)} /> Suggest matches
          </label>
          <label className="row" style={{ gap: 6 }}>
            <input type="checkbox" checked={st.auto_confirm} disabled={!manager || busy} onChange={(e) => save(st.suggest_on, e.target.checked)} /> Match sure lines for me
          </label>
          {manager && <button type="button" className="small" disabled={busy} onClick={runNow}>{busy ? 'Running…' : 'Run now'}</button>}
        </div>
      </div>
      {last && last.matched > 0 && last.lines.length > 0 && (
        <ul style={{ margin: 0 }}>
          {last.lines.slice(0, 5).map((x) => <li key={x.txn_id}>{x.description} · {money(Math.abs(x.amount))} → {x.label}</li>)}
          {last.lines.length > 5 && <li className="muted">and {last.lines.length - 5} more</li>}
        </ul>
      )}
    </section>
  );
}
