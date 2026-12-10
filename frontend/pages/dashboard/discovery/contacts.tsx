import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { SortTh, useSort } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import { Facts, rowOpener } from '@/components/AccountingKit';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { ApiError } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Find the people at a prospect's company through your own Hunter.io account, check their
// email, and add the right ones to CRM contacts. You pay Hunter per lookup; ErpJoy adds nothing.

export default function DiscoveryContactsPage() {
  return <AppShell><DiscoveryContacts /></AppShell>;
}

type Connector = {
  connected: boolean; has_key: boolean; is_active: boolean; searches: number; verifications: number;
  last_used_at: string | null; last_error: string | null; can_manage: boolean;
};
type Person = {
  id: string; domain: string; company: string | null; name: string | null; title: string | null; email: string;
  confidence: number | null; verified: boolean | null; verify_status: string | null; linkedin: string | null; crm_contact_id: string | null;
};
type Target = { id: string; company: string; domain: string; score: number | null; people: number };

// Sort order for the email check column: safest to send first
const VERIFY_RANK: Record<string, number> = { valid: 0, accept_all: 1, webmail: 1, unknown: 2, disposable: 3, invalid: 3 };

const STATUS: Record<string, [string, string]> = {
  valid: ['active', 'Valid'],
  invalid: ['overdue', 'Bounces'],
  accept_all: ['new', 'Accepts all'],
  webmail: ['new', 'Personal email'],
  disposable: ['overdue', 'Throwaway'],
  unknown: ['archived', 'Unknown']
};

async function route<T = any>(body: Record<string, unknown>): Promise<T> {
  const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch('/api/discovery/contacts', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify({ tenant, ...body })
  }).catch(() => { throw new ApiError('We can’t reach ErpJoy right now. Check your connection and try again.', 0); });
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new ApiError(json?.error || 'That didn’t work. Please try again.', response.status);
  return json as T;
}

function DiscoveryContacts() {
  const account = useAccount();
  const router = useRouter();
  const canEdit = account?.canEdit !== false;
  const [connector, setConnector] = useState<Connector | null>(null);
  const [people, setPeople] = useState<Person[] | null>(null);
  const [targets, setTargets] = useState<Target[]>([]);
  const [domain, setDomain] = useState('');
  const [prospect, setProspect] = useState<string | null>(null);
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [keyInput, setKeyInput] = useState('');
  const [error, setError] = useState('');
  const [peek, setPeek] = useState<any>(null);
  const busy = useSubmit();

  const load = useCallback(async () => {
    try {
      const [c, list, t] = await Promise.all([
        rpc<Connector>('discovery', 'enrich_connector'),
        rpc<Person[]>('discovery', 'contacts_list', { p_domain: null }),
        rpc<Target[]>('discovery', 'lookup_targets')
      ]);
      setConnector(c); setPeople(list || []); setTargets(t || []); setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  // Opened from a prospect with ?domain=…&prospect=…
  useEffect(() => {
    if (typeof router.query.domain === 'string') setDomain(router.query.domain);
    if (typeof router.query.prospect === 'string') setProspect(router.query.prospect);
  }, [router.query.domain, router.query.prospect]);

  const saveKey = (event: FormEvent) => {
    event.preventDefault();
    busy.run(async () => {
      try {
        await rpc('discovery', 'save_enrich_connector', { p_secret: keyInput.trim(), p_active: true });
        setKeyInput('');
        toast.success('Hunter connected', { detail: 'Your key is stored encrypted. Only the server can read it.' });
        await load();
      } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    });
  };

  const disconnect = async () => {
    if (!(await confirmDialog('Remove the Hunter key? People you already found stay here.'))) return;
    busy.run(async () => {
      try { await rpc('discovery', 'save_enrich_connector', { p_secret: '', p_active: false }); toast.success('Hunter disconnected'); await load(); }
      catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
    });
  };

  const search = (event?: FormEvent, override?: { domain: string; prospect: string | null; company?: string }) => {
    event?.preventDefault();
    const target = override || { domain, prospect };
    busy.run(async () => {
      try {
        const out = await route<{ found: number; saved: number }>({ action: 'search', domain: target.domain, prospect: target.prospect, company: override?.company });
        if (out.found) toast.success(`${out.found} ${out.found === 1 ? 'person' : 'people'} found at ${target.domain}`, { detail: 'This used one Hunter search.' });
        else toast.info(`Hunter knows nobody at ${target.domain} yet`, { detail: 'Try the company’s main website.' });
        setDomain(target.domain);
        await load();
      } catch (err: any) { toast.error('Lookup didn’t work', { detail: err.message }); await load(); }
    });
  };

  const verify = (p: Person) => busy.run(async () => {
    try {
      const { contact } = await route<{ contact: Person }>({ action: 'verify', contact: p.id });
      toast.success(`${p.email}: ${STATUS[contact.verify_status || 'unknown']?.[1] || 'checked'}`, { detail: 'This used one Hunter verification.' });
      await load();
    } catch (err: any) { toast.error('Check didn’t work', { detail: err.message }); }
  });

  const addToCrm = () => busy.run(async () => {
    try {
      const out = await rpc<{ added: number; linked: number }>('discovery', 'contacts_to_crm', { p_contacts: Array.from(selected) });
      toast.success(`${out.added} added to CRM contacts`, { detail: out.linked ? `${out.linked} were already in CRM and are now linked.` : 'Each one sits under its company.' });
      setSelected(new Set());
      await load();
    } catch (err: any) { toast.error('Not added', { detail: err.message }); }
  });

  const words = domain.trim().toLowerCase().replace(/^https?:\/\//, '').replace(/^www\./, '').replace(/\/.*$/, '');
  const shown = (people || []).filter((p) => !words || p.domain.includes(words));
  const table = useSort(shown, (p, key) => (key === 'name' ? (p.name || p.email).toLowerCase()
    : key === 'confidence' ? p.confidence
      : key === 'check' ? (p.verify_status ? VERIFY_RANK[p.verify_status] ?? 2 : null)
        : (p.company || p.domain).toLowerCase()));
  if (error) return <div className="stack"><div className="card"><ErrorNotice title="Contacts didn’t load" message={error} onRetry={load} /></div></div>;

  const toggle = (id: string) => setSelected((cur) => { const next = new Set(cur); if (next.has(id)) next.delete(id); else next.add(id); return next; });

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Find people</h1>
          <p className="muted">Look up who works at a prospect’s company, check their email, and add them to CRM. Uses your own Hunter.io account, so you pay only for what you look up.</p>
        </div>
        <div className="row-actions"><Link href="/dashboard/discovery" className="button">Back to Discovery</Link></div>
      </div>

      {!connector ? <div role="status" aria-label="Loading Hunter connection"><Skeleton height={120} /></div> : !connector.connected ? (
        <div className="card">
          <h2>Connect Hunter.io to look people up</h2>
          <ol className="muted" style={{ paddingLeft: 18, lineHeight: 1.7 }}>
            <li>Sign in or sign up at <a href="https://hunter.io" target="_blank" rel="noopener noreferrer">hunter.io</a>. The free plan includes a few lookups a month.</li>
            <li>Open <a href="https://hunter.io/api-keys" target="_blank" rel="noopener noreferrer">API keys</a> and copy your key.</li>
            <li>Paste it below. It is stored encrypted and only our server can read it. Each search uses one Hunter search credit and each email check uses one verification.</li>
          </ol>
          {connector.can_manage ? (
            <form onSubmit={saveKey} className="row-actions" style={{ flexWrap: 'wrap' }}>
              <input type="password" autoComplete="off" aria-label="Hunter API key" placeholder="Hunter API key" required value={keyInput}
                onChange={(e) => setKeyInput(e.target.value)} style={{ minWidth: 280 }} />
              <button className="primary" disabled={busy.busy}>Connect</button>
            </form>
          ) : <p className="muted">Ask an owner or admin to connect it.</p>}
          <p className="muted" style={{ marginTop: 12 }}>ErpJoy never scrapes websites or LinkedIn. Everything comes from Hunter’s official API.</p>
        </div>
      ) : (
        <div className="card">
          <form onSubmit={(e) => search(e)} className="row-actions" style={{ flexWrap: 'wrap' }}>
            <input aria-label="Company website" placeholder="Company website, like acme.com" value={domain} onChange={(e) => { setDomain(e.target.value); setProspect(null); }} style={{ minWidth: 280 }} />
            {canEdit && <button className="primary" disabled={busy.busy || !words}>Find people</button>}
          </form>
          <p className="muted" style={{ marginTop: 8 }}>
            Connected to Hunter · {connector.searches.toLocaleString()} searches and {connector.verifications.toLocaleString()} email checks so far
            {connector.can_manage && <> · <button type="button" className="ghost small" onClick={disconnect} disabled={busy.busy}>Disconnect</button></>}
          </p>
          {connector.last_error && <ErrorNotice message={`Last lookup: ${connector.last_error}`} />}
          {targets.length > 0 && (
            <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, marginTop: 8 }}>
              <span className="muted">Your prospects:</span>
              {targets.slice(0, 12).map((t) => (
                <button key={t.id} type="button" className="ghost small" disabled={busy.busy || !canEdit}
                  onClick={() => t.people ? setDomain(t.domain) : search(undefined, { domain: t.domain, prospect: t.id, company: t.company })}>
                  {t.company} {t.people ? `· ${t.people}` : ''}
                </button>
              ))}
            </div>
          )}
        </div>
      )}

      {people === null ? <div role="status" aria-label="Loading people"><Skeleton height={200} /></div> : shown.length === 0 ? (
        <div className="card">
          <EmptyState icon="search" title={people.length ? 'Nobody saved for that website yet' : 'No people yet'}
            line={connector?.connected ? 'Enter a company website above, or pick one of your prospects.' : 'Connect Hunter, then look up a company.'} />
        </div>
      ) : (
        <div className="card table-wrap">
          {canEdit && (
            <div className="row-actions" style={{ marginBottom: 8 }}>
              <button className="primary" disabled={busy.busy || selected.size === 0} onClick={addToCrm}>Add {selected.size || ''} to CRM</button>
              <span className="muted" role="status" aria-live="polite">{shown.length.toLocaleString()} {shown.length === 1 ? 'person' : 'people'}</span>
            </div>
          )}
          <table>
            <thead>
              <tr>{canEdit && <th><span className="sr-only">Pick</span></th>}<SortTh sortKey="name" sort={table.sort} onSort={table.toggle}>Person</SortTh><th>Email</th><SortTh sortKey="confidence" sort={table.sort} onSort={table.toggle} numeric>Confidence</SortTh><SortTh sortKey="check" sort={table.sort} onSort={table.toggle}>Email check</SortTh><SortTh sortKey="company" sort={table.sort} onSort={table.toggle}>Company</SortTh></tr>
            </thead>
            <tbody>
              {table.sorted.map((p) => (
                <tr key={p.id} {...rowOpener(() => setPeek(p))} tabIndex={0} aria-label={`Open ${p.name || p.email}`} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setPeek(p); } }}>
                  {canEdit && (
                    <td><input type="checkbox" aria-label={`Pick ${p.name || p.email}`} disabled={!!p.crm_contact_id} checked={selected.has(p.id)} onChange={() => toggle(p.id)} /></td>
                  )}
                  <td className="wrap">
                    <strong>{p.name || 'Name not known'}</strong>
                    {p.title && <div className="muted">{p.title}</div>}
                    {p.linkedin && <div><a href={p.linkedin} target="_blank" rel="noopener noreferrer">LinkedIn</a></div>}
                  </td>
                  <td className="wrap">{p.email}</td>
                  <td className="num">{p.confidence != null ? `${p.confidence}%` : <span className="muted">·</span>}</td>
                  <td>
                    {p.verify_status ? <span className={`badge ${STATUS[p.verify_status]?.[0] || 'archived'}`}>{STATUS[p.verify_status]?.[1] || p.verify_status}</span>
                      : canEdit && connector?.connected ? <button type="button" className="ghost small" disabled={busy.busy} onClick={() => verify(p)}>Check email</button>
                        : <span className="muted">Not checked</span>}
                  </td>
                  <td className="wrap">
                    {p.company || p.domain}
                    {p.crm_contact_id && <div><Link href="/dashboard/crm/contacts" className="badge active">In CRM</Link></div>}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          <Drawer open={!!peek} title={peek?.name || 'Name not known'} subtitle={peek?.title} onClose={() => setPeek(null)}>
            {peek && <Facts items={[
              ['Email', peek.email],
              ['Confidence', peek.confidence != null ? `${peek.confidence}%` : null],
              ['Email check', peek.verify_status ? (STATUS[peek.verify_status]?.[1] || peek.verify_status) : 'Not checked'],
              ['Company', peek.company || peek.domain],
              ['LinkedIn', peek.linkedin ? <a href={peek.linkedin} target="_blank" rel="noopener noreferrer">Open profile</a> : null],
              ['CRM', peek.crm_contact_id ? <Link href="/dashboard/crm/contacts">In CRM</Link> : 'Not added yet'],
            ]} />}
          </Drawer>
        </div>
      )}
    </div>
  );
}
