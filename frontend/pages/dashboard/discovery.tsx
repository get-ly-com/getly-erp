import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Card } from '@/components/PlanningKit';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { route } from '@/lib/discoveryClient';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';
import { CheckQuestions, CheckResults, passesAll } from '@/components/discovery/Checks';
import FindCompanies from '@/components/discovery/FindCompanies';
import ReplyList from '@/components/discovery/ReplyList';
import Segments from '@/components/discovery/Segments';
import SiteSetup from '@/components/discovery/SiteSetup';
import { type Finder, message } from '@/components/discovery/types';

// Discovery finds companies showing a buying signal in public feeds and, with Research, on the public
// web (Claude with Anthropic's web search and fetch tools, see /api/discovery/research). It scores
// them against your ideal customer and sends the ones you pick to CRM leads. Nothing is emailed from here.
// Research rules: public pages only (robots.txt respected by the web tools), never LinkedIn or Facebook,
// B2B company information only, no personal emails, every claim linked to its source, and the
// search and spend caps are enforced by the database.

export default function DiscoveryPage() {
  return <AppShell><Discovery /></AppShell>;
}

type Source = {
  id: string; name: string; kind: 'rss' | 'json'; url: string; items_path: string; fields: Record<string, string>; active: boolean;
  last_pulled_at: string | null; last_found: number | null; last_error: string | null; prospects: number; added: number;
};
type Prospect = {
  id: string; company: string; website: string | null; signal: string | null; link: string | null; status: 'new' | 'scored' | 'added';
  score: number | null; reason: string | null; lead_id: string | null; created_at: string; source: string | null;
};
type Data = {
  role: string;
  profile: { ideal_customer: string; offer: string; min_score: number } | null;
  sources: Source[];
  prospects: Prospect[];
  counts: { new: number; scored: number; hot: number; added: number; dismissed: number };
};

type Evidence = { claim: string; url: string; title: string | null; fetched_at: string };
type Extra = {
  domain: string | null; country: string | null; city: string | null; industry: string | null; size_hint: string | null; opener: string | null;
  watched: boolean; new_signal: boolean; last_checked_at: string | null; in_crm: 'company' | 'contact' | 'lead' | null; researched: boolean; evidence: Evidence[];
  email?: string | null; phone?: string | null; contact_source?: string | null; opened_on?: string | null;
};
type Run = {
  id: string; mode: 'research' | 'watch' | 'new' | 'ask' | 'similar' | 'setup' | 'check'; trigger: 'manual' | 'nightly'; status: 'running' | 'done' | 'failed' | 'skipped'; queries: string[];
  max_searches: number; searches_used: number; fetches_used: number; cost_estimate: number; found: number; added: number; merged: number;
  in_crm: number; dropped: number; error: string | null; started_at: string; finished_at: string | null;
};
type ResearchSettings = { countries: string[]; languages: string[]; daily_search_cap: number; monthly_spend_cap: number; run_searches: number; nightly: boolean };
type Research = {
  demo: boolean; settings: ResearchSettings;
  budget: { daily_search_cap: number; searches_today: number; monthly_spend_cap: number; spent_this_month: number; run_searches: number; searches_left: number };
  runs: Run[]; prospects: Record<string, Extra>; sequences: { id: string; name: string }[];
};

const RULES = 'Research reads public web pages only, through Anthropic’s web tools, which respect robots.txt. It never uses LinkedIn or Facebook, collects business information only (no personal emails), and links every claim to its source. Your search and spend caps are always enforced.';
const CRM_LABEL: Record<string, string> = { company: 'Already in CRM', contact: 'Already in CRM (contact)', lead: 'Already a lead' };
const RUN_LABEL: Record<Run['mode'], string> = {
  research: 'Research', watch: 'Watch list', new: 'New companies', ask: 'Search in your words', similar: 'Similar companies', setup: 'Your website', check: 'Website checks'
};
const money = (v: number) => `$${Number(v || 0).toFixed(2)}`;
const hostOf = (u: string) => { try { return new URL(u).hostname.replace(/^www\./, ''); } catch { return u.slice(0, 30); } };

const SUGGESTED = [
  { name: 'Show HN launches', kind: 'rss' as const, url: 'https://hnrss.org/show', line: 'New products founders just launched on Hacker News' },
  { name: 'Product Hunt', kind: 'rss' as const, url: 'https://www.producthunt.com/feed', line: 'Products launching today' }
];

const when = (v: string) => new Date(v).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: 'numeric', minute: '2-digit' });

function Discovery() {
  const account = useAccount();
  const manager = account?.role === 'owner' || account?.role === 'admin';
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'prospects' | 'segments' | 'replies' | 'trades' | 'research' | 'sources' | 'ideal'>('prospects');
  const [research, setResearch] = useState<Research | null>(null);
  const [researching, setResearching] = useState(false);
  const [checking, setChecking] = useState(false);
  const [outreachSeq, setOutreachSeq] = useState('');
  const [outreachMin, setOutreachMin] = useState('');
  const [finder, setFinder] = useState<Finder | null>(null);
  const [show, setShow] = useState<'hot' | 'all' | 'added' | 'last' | 'pass'>('all');
  const busy = useSubmit();

  const load = useCallback(async () => {
    try {
      const [d, r, f] = await Promise.all([rpc<Data>('discovery', 'overview'), rpc<Research>('discovery', 'research_overview').catch(() => null),
        rpc<Finder>('discovery', 'finder').catch(() => null)]);
      setData(d); setResearch(r); setFinder(f); setError('');
      setOutreachMin((m) => m || String(d?.profile?.min_score ?? 60));
    }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account?.tenantId) load(); }, [account?.tenantId, load]);

  useEffect(() => {
    if (data && !data.profile?.ideal_customer) setTab('ideal');
    else if (data && !data.sources.length && !finder) setTab('sources');
  }, [data === null]); // eslint-disable-line react-hooks/exhaustive-deps

  if (error) return <div className="stack"><div className="card"><ErrorNotice title="Discovery didn’t load" message={error} onRetry={load} /></div></div>;

  const min = data?.profile?.min_score ?? 60;

  const pullAll = () => busy.run(async () => {
    const active = (data?.sources || []).filter((s) => s.active);
    if (!active.length) { toast.info('Add a source first', { detail: 'Discovery reads public feeds to find companies.' }); setTab('sources'); return; }
    let added = 0; const failed: string[] = [];
    for (const s of active) {
      try { added += (await route<{ added: number }>('pull', { source: s.id })).added; }
      catch { failed.push(s.name); }
    }
    let scored = 0;
    if (added && data?.profile?.ideal_customer) {
      try { scored = (await route<{ scored: number }>('score')).scored; } catch (err: any) { toast.error('Found companies, but scoring didn’t work', { detail: err.message }); }
    }
    if (added) toast.success(`${added} new ${added === 1 ? 'company' : 'companies'} found`, { detail: scored ? `${scored} scored against your ideal customer.` : undefined });
    else if (!failed.length) toast.info('Nothing new', { detail: 'Every company in your feeds has been seen already.' });
    if (failed.length) toast.error(`Couldn’t read ${failed.join(', ')}`, { detail: 'See Sources for what went wrong.' });
    await load();
  });

  const score = () => busy.run(async () => {
    try {
      const { scored } = await route<{ scored: number }>('score');
      if (scored) toast.success(`${scored} scored`); else toast.info('Nothing waiting to be scored');
      await load();
    } catch (err: any) { toast.error('Scoring didn’t work', { detail: err.message }); }
  });

  const addToCrm = (p: Prospect) => busy.run(async () => {
    try {
      await rpc('discovery', 'add_to_crm', { p_prospect: p.id });
      toast.success(`${p.company} is now a lead`, { detail: 'Find it in CRM leads.' });
      await load();
    } catch (err: any) { toast.error('Not added', { detail: err.message }); }
  });

  const runResearch = (mode: 'research' | 'watch' | 'new' = 'research') => busy.run(async () => {
    if (!data?.profile?.ideal_customer) { toast.info('Describe your ideal customer first', { detail: 'Research uses it to decide what to look for.' }); setTab('ideal'); return; }
    if (research?.demo) { toast.info('Research is switched off in the demo company', { detail: 'In your own company, this searches the public web for real prospects.' }); return; }
    setResearching(true);
    try {
      const r = await route<any>('research', { mode });
      if (r.skipped) toast.info('Nothing searched', { detail: r.message });
      else if (r.added || r.merged) toast.success(mode === 'watch' ? `${r.merged} watched ${r.merged === 1 ? 'company has' : 'companies have'} news` : `${r.added} new ${r.added === 1 ? 'company' : 'companies'} found`, {
        detail: `${r.searches} ${r.searches === 1 ? 'search' : 'searches'}, about ${money(r.cost)}.${r.in_crm ? ` ${r.in_crm} already in CRM.` : ''}`
      });
      else toast.info(mode === 'watch' ? 'No news on your watch list' : 'No new companies this time', { detail: `${r.searches} searches, about ${money(r.cost)}. Try widening your ideal customer or countries.` });
    } catch (err: any) { toast.error('Research didn’t finish', { detail: err.message }); }
    finally { setResearching(false); await load(); }
  });

  // Companies that match a request in plain words, resemble a customer's website, or belong to a segment
  const find = (ask: string, segment: string | null) => busy.run(async () => {
    setResearching(true); setTab('prospects');
    try {
      const r = await route<{ skipped?: boolean; message?: string; added: number; hits: number; searches: number; cost: number }>('find', { ask, segment });
      if (r.skipped) toast.info('Nothing searched', { detail: r.message });
      else if (r.hits) {
        setShow('last');
        toast.success(`${r.hits} ${r.hits === 1 ? 'company' : 'companies'} found`, { detail: `${r.added} new. ${r.searches} ${r.searches === 1 ? 'search' : 'searches'}, about ${money(r.cost)}.` });
      } else toast.info('No companies found this time', { detail: `About ${money(r.cost)}. Try fewer conditions or a wider area.` });
    } catch (err) { toast.error('Search didn’t finish', { detail: message(err) }); }
    finally { setResearching(false); await load(); }
  });

  const checkSites = () => busy.run(async () => {
    setChecking(true);
    try {
      const r = await route<{ skipped?: boolean; message?: string; checked: number; unread: number; left: number; stopped: string | null; cost: number }>('check');
      if (r.skipped) toast.info('Nothing checked', { detail: r.message });
      else if (r.stopped || r.left) toast.info(`${r.checked} checked, ${r.left} still to do`, { detail: r.stopped || 'The websites were slow. Press the button again to carry on.' });
      else toast[r.checked ? 'success' : 'info'](`${r.checked} ${r.checked === 1 ? 'website' : 'websites'} checked`, { detail: `${r.unread ? `${r.unread} couldn’t be read. ` : ''}About ${money(r.cost)}.` });
    } catch (err) { toast.error('Check didn’t finish', { detail: message(err) }); }
    finally { setChecking(false); await load(); }
  });

  // Newly registered companies from public registries; a small model reads each one's website
  const runRegistry = () => busy.run(async () => {
    if (!data?.profile?.ideal_customer) { toast.info('Describe your ideal customer first', { detail: 'It decides which new companies fit.' }); setTab('ideal'); return; }
    if (research?.demo) { toast.info('Registry research is switched off in the demo company'); return; }
    setResearching(true);
    try {
      const r = await route<any>('registry', { days: 90, max: 30 });
      if (r.skipped) toast.info('Nothing searched', { detail: r.message });
      else toast[r.added ? 'success' : 'info'](r.added ? `${r.added} newly registered ${r.added === 1 ? 'company' : 'companies'} found` : 'No new fits this time', {
        detail: `${r.checked} of ${r.listed} checked, about ${money(r.cost)}.${r.waitlist?.waiting_total ? ` ${r.waitlist.waiting_total} without a website yet will be checked again in 3 weeks.` : ''} ${(r.sources || []).join(' · ')}` });
    } catch (err: any) { toast.error('Registry research didn’t finish', { detail: err.message }); }
    finally { setResearching(false); await load(); }
  });

  // One step: research new companies, keep the ones that fit and have a work email,
  // and put them in a sequence. Emails still wait in the CRM outbox to be sent.
  const findAndEmail = () => busy.run(async () => {
    if (!data?.profile?.ideal_customer) { toast.info('Describe your ideal customer first'); setTab('ideal'); return; }
    const seqId = outreachSeq || research?.sequences[0]?.id;
    if (!seqId) { toast.info('Pick a sequence first', { detail: 'Set one up in CRM, Sequences.' }); return; }
    setResearching(true);
    let found = 0;
    try {
      if (!research?.demo) {
        for (const mode of ['research', 'new'] as const) {
          try { const r = await route<any>('research', { mode }); found += r?.added || 0; }
          catch (err: any) { toast.error('Research didn’t finish', { detail: err.message }); }
        }
        try { const r = await route<any>('registry', { days: 90, max: 30 }); found += r?.added || 0; }
        catch (err: any) { toast.error('Registry research didn’t finish', { detail: err.message }); }
      }
      const r = await rpc<{ companies: number; added: number; min_score: number; skipped: { name: string; reason: string }[] }>(
        'discovery', 'auto_outreach', { p_sequence: seqId, p_min_score: Number(outreachMin) || null });
      const why = (r.skipped || []).slice(0, 3).map((x) => `${x.name || 'Someone'}: ${x.reason}`).join(' · ');
      if (r.added) toast.success(`${r.companies} ${r.companies === 1 ? 'company' : 'companies'} added to the sequence`, {
        detail: `${found} new found. Their first emails are waiting in CRM, Sequences, for you to send.${why ? ` Skipped: ${why}` : ''}` });
      else toast.info(`No one new to email (${found} new found)`, { detail: why || `Nothing scored ${r.min_score}+ with a work email yet.` });
    } catch (err: any) { toast.error('Didn’t finish', { detail: err.message }); }
    finally { setResearching(false); await load(); }
  });

  const toggleWatch = (p: Prospect, on: boolean) => busy.run(async () => {
    try {
      await rpc('discovery', 'set_watch', { p_prospect: p.id, p_on: on });
      toast.success(on ? `Watching ${p.company}` : `Stopped watching ${p.company}`, { detail: on ? 'The nightly run checks it for new signals.' : undefined });
      await load();
    } catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });

  const toSequence = (p: Prospect, sequence: string) => busy.run(async () => {
    if (!sequence) return;
    try {
      const r = await rpc<{ added: number; skipped: { name: string; reason: string }[] }>('discovery', 'prospect_to_sequence', { p_prospect: p.id, p_sequence: sequence });
      const skipped = r.skipped || [];
      const why = skipped.slice(0, 3).map((s) => `${s.name || 'Someone'}: ${s.reason}`).join(' · ');
      if (r.added) toast.success(`${r.added} ${r.added === 1 ? 'person' : 'people'} from ${p.company} added to the sequence`,
        skipped.length ? { detail: `${skipped.length} skipped. ${why}` } : undefined);
      else toast.info('No one was added', { detail: why || undefined });
    } catch (err: any) { toast.error('Not added', { detail: err.message }); }
  });

  const dismiss = (p: Prospect) => busy.run(async () => {
    try { await rpc('discovery', 'dismiss', { p_prospect: p.id }); await load(); }
    catch (err: any) { toast.error('Not dismissed', { detail: err.message }); }
  });

  const lastHits = new Set(finder?.last_search?.prospects || []);
  const checks = finder?.checks || [];
  const segmentName = (id: string) => finder?.segments.find((s) => s.id && s.id === finder.prospect_segments[id])?.name;
  const listed = new Set((data?.prospects || []).map((p) => p.id));
  const further = show === 'last' ? (finder?.last_search?.rows || []).filter((p) => !listed.has(p.id)) : [];
  const list: Prospect[] = [...(data?.prospects || []), ...further].filter((p) =>
    show === 'last' ? lastHits.has(p.id) : show === 'pass' ? p.status !== 'added' && passesAll(checks, finder?.answers[p.id]) :
    show === 'added' ? p.status === 'added' : show === 'hot' ? p.status === 'scored' && (p.score ?? 0) >= min : p.status !== 'added');

  return (
    <div className="stack" style={{ gridTemplateColumns: 'minmax(0, 1fr)' }}>
      <div className="page-head">
        <div>
          <h1>Discovery</h1>
          <p className="muted">Companies showing a buying signal, scored against your ideal customer. Pick the good ones and they become CRM leads.</p>
        </div>
        {canEdit && (
          <div className="row-actions">
            <Link className="button" href="/dashboard/discovery/sources">Sources</Link>
            <Link className="button" href="/dashboard/discovery/contacts">Find people</Link>
            <Link className="button" href="/dashboard/discovery/savings">Savings calculator</Link>
            <button disabled={busy.busy || !data} onClick={pullAll}>Read feeds</button>
            <button disabled={busy.busy || !data} onClick={() => runResearch('new')} title="Search public sources for companies that opened in the last few months">Find new companies</button>
            <button disabled={busy.busy || !data} onClick={runRegistry} title="Companies registered in the last 90 days in your countries, from public company registries. A small AI model reads each one's website for its email and a first line. About 1 cent a company.">New in registries</button>
            {!!research?.sequences.length && (
              <>
                <select style={{ maxWidth: 220 }} aria-label="Sequence for Find and email" value={outreachSeq || research.sequences[0].id} onChange={(e) => setOutreachSeq(e.target.value)}>
                  {research.sequences.map((q) => <option key={q.id} value={q.id}>{q.name}</option>)}
                </select>
                <input aria-label="Lowest score to email" type="number" min={0} max={100} style={{ width: 64 }} value={outreachMin} onChange={(e) => setOutreachMin(e.target.value)} title="Only companies scoring at least this much" />
                <button disabled={busy.busy || !data} onClick={findAndEmail}
                  title="Research new companies, keep the ones that fit and have a work email, and add them to the sequence. Emails wait in CRM for you to send.">Find and email</button>
              </>
            )}
            <button className="primary" disabled={busy.busy || !data} onClick={() => runResearch('research')} title={RULES}>
              {researching ? 'Researching…' : 'Research now'}
            </button>
          </div>
        )}
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Hot (score {min}+)</div><div className="stat-value">{data ? data.counts.hot : '·'}</div></div>
        <div className="card"><div className="stat-label">Waiting to be scored</div><div className="stat-value">{data ? data.counts.new : '·'}</div></div>
        <div className="card"><div className="stat-label">Sent to CRM</div><div className="stat-value">{data ? data.counts.added : '·'}</div></div>
        <div className="card"><div className="stat-label">Research this month</div><div className="stat-value">{research ? money(research.budget.spent_this_month) : '·'}</div>
          {research && <div className="muted small">of {money(research.budget.monthly_spend_cap)} · {research.budget.searches_today}/{research.budget.daily_search_cap} searches today</div>}</div>
      </div>

      <div className="tabs" role="tablist">
        <button className={tab === 'prospects' ? 'active' : ''} onClick={() => setTab('prospects')}>Prospects</button>
        {finder && <button className={tab === 'segments' ? 'active' : ''} onClick={() => setTab('segments')}>Segments</button>}
        {finder && <button className={tab === 'replies' ? 'active' : ''} onClick={() => setTab('replies')}>Replies</button>}
        <button className={tab === 'trades' ? 'active' : ''} onClick={() => setTab('trades')}>Trades</button>
        <button className={tab === 'research' ? 'active' : ''} onClick={() => setTab('research')}>Research</button>
        <button className={tab === 'sources' ? 'active' : ''} onClick={() => setTab('sources')}>Sources</button>
        <button className={tab === 'ideal' ? 'active' : ''} onClick={() => setTab('ideal')}>Ideal customer</button>
      </div>

      {!data && <Skeleton height={160} />}

      {data && tab === 'prospects' && finder && canEdit && (
        <FindCompanies segments={finder.segments} busy={busy.busy} searching={researching} onFind={find} />
      )}

      {data && tab === 'prospects' && (
        <Card title="Prospects" aside={
          <span className="row-actions">
            <select aria-label="Show" value={show} style={{ width: 'auto' }} onChange={(e) => setShow(e.target.value as any)}>
              <option value="all">To review</option>
              <option value="hot">Hot only</option>
              <option value="added">Sent to CRM</option>
              {finder?.last_search && <option value="last">From the last search</option>}
              {checks.length > 0 && <option value="pass">Yes to every question</option>}
            </select>
            {canEdit && checks.length > 0 && finder.unchecked > 0 && (
              <button className="small" disabled={busy.busy} onClick={checkSites} title="Reads the websites of the next 8 companies and answers your questions">
                {checking ? 'Checking…' : `Check websites (${finder.unchecked} left)`}
              </button>
            )}
            {canEdit && data.counts.new > 0 && <button className="small" disabled={busy.busy} onClick={score}>Score {data.counts.new} new</button>}
          </span>
        }>
          {researching && <p className="notice" style={{ marginTop: 0 }}>Research is searching the public web. This usually takes one to three minutes.</p>}
          {show === 'last' && finder?.last_search && <p className="muted small" style={{ marginTop: 0 }}>{finder.last_search.mode === 'similar' ? 'Similar to' : 'Search'}: {finder.last_search.ask}</p>}
          {list.length === 0 && (show === 'last' || show === 'pass') ? (
            <EmptyState compact icon="search" title={show === 'pass' ? 'No company has a yes to every question yet' : 'Nothing left from the last search'}
              line="Choose “To review” to see the rest." />
          ) : list.length === 0 ? (
            <EmptyState compact icon="lead" title={show === 'added' ? 'Nothing sent to CRM yet' : 'No prospects to review'}
              line={show === 'added' ? 'Prospects you send to CRM show here.' : 'Press “Research now” to search the public web for companies like your ideal customer, or read your feeds.'}
              action={show === 'added' || !canEdit ? undefined : { label: 'Research now', onClick: () => runResearch('research') }} />
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Company</th><th>Signal</th><th className="num">Fit</th><th /></tr></thead>
                <tbody>
                  {list.map((p) => { const x = research?.prospects[p.id]; return (
                    <tr key={p.id}>
                      <td>
                        <strong>{p.company}</strong>
                        {x?.new_signal && <> <span className="badge approved">New since last week</span></>}
                        {x?.in_crm && <> <span className="badge pending" title="Matched by website, email domain or name">{CRM_LABEL[x.in_crm]}</span></>}
                        {x?.watched && <> <span className="badge">Watching</span></>}
                        {segmentName(p.id) && <> <span className="badge">{segmentName(p.id)}</span></>}
                        {p.website && <div className="small"><a href={p.website} target="_blank" rel="noopener noreferrer nofollow">{p.website.replace(/^https?:\/\//, '').slice(0, 48)}</a></div>}
                        {x && (x.industry || x.country || x.size_hint) && <div className="muted small">{[x.industry, [x.city, x.country].filter(Boolean).join(', '), x.size_hint].filter(Boolean).join(' · ')}</div>}
                        {x?.opened_on && <div className="small"><span className="badge approved" title="When this company opened or was incorporated">Opened {new Date(x.opened_on).toLocaleDateString(undefined, { month: 'short', year: 'numeric' })}</span></div>}
                        {x && (x.email || x.phone) && (
                          <div className="small">
                            {x.email && <a href={`mailto:${x.email}`}>{x.email}</a>}
                            {x.email && x.phone && ' · '}
                            {x.phone && <a href={`tel:${x.phone.replace(/[^0-9+]/g, '')}`}>{x.phone}</a>}
                            {x.contact_source && <> <a className="badge" href={x.contact_source} target="_blank" rel="noopener noreferrer nofollow" title="Where this contact was found">{hostOf(x.contact_source)}</a></>}
                          </div>
                        )}
                        <div className="muted small">{p.source || (x?.researched ? 'Research' : 'Feed')} · {when(p.created_at)}</div>
                      </td>
                      <td className="wrap small">
                        {x?.evidence?.length ? (
                          <div className="stack" style={{ gap: 4 }}>
                            {x.evidence.slice(0, 4).map((e, i) => (
                              <div key={i}>{e.claim} <a className="badge" href={e.url} target="_blank" rel="noopener noreferrer nofollow" title={e.title || e.url}>{hostOf(e.url)}</a></div>
                            ))}
                          </div>
                        ) : p.signal}
                        {p.reason && <div className="muted">{p.reason}</div>}
                        <CheckResults checks={checks} answers={finder?.answers[p.id]} />
                        {x?.opener && <div style={{ marginTop: 4 }}><span className="muted">Opener:</span> “{x.opener}”</div>}
                      </td>
                      <td className="num">
                        {p.score === null ? <span className="badge">Not scored</span> : <span className={`badge ${p.score >= min ? 'approved' : p.score >= 40 ? 'pending' : 'inactive'}`}>{p.score}</span>}
                      </td>
                      <td><div className="row-actions" style={{ flexWrap: 'wrap' }}>
                        {p.status === 'added' ? (
                          p.lead_id && <Link className="button small" href={`/dashboard/crm/lead/${p.lead_id}`}>Open lead</Link>
                        ) : canEdit && (
                          <>
                            {!x?.in_crm && <button className="small primary" disabled={busy.busy} onClick={() => addToCrm(p)}>Add to CRM</button>}
                            <button className="small ghost" disabled={busy.busy} onClick={() => dismiss(p)}>Not a fit</button>
                          </>
                        )}
                        {p.website && (
                          <Link className="button small ghost" href={`/dashboard/discovery/contacts?domain=${encodeURIComponent(p.website.replace(/^https?:\/\//, '').replace(/^www\./, '').split('/')[0])}&prospect=${p.id}`}>Find people</Link>
                        )}
                        {canEdit && x && <button className="small ghost" disabled={busy.busy} onClick={() => toggleWatch(p, !x.watched)}>{x.watched ? 'Stop watching' : 'Watch'}</button>}
                        {canEdit && !!research?.sequences.length && (
                          <select aria-label={`Add ${p.company} to a sequence`} className="small" value="" disabled={busy.busy} onChange={(e) => toSequence(p, e.target.value)}>
                            <option value="">Add to sequence…</option>
                            {research.sequences.map((q) => <option key={q.id} value={q.id}>{q.name}</option>)}
                          </select>
                        )}
                        {canEdit && research && !research.sequences.length && (
                          <Link className="button small ghost" href="/dashboard/crm/sequences">Set up outreach</Link>
                        )}
                      </div></td>
                    </tr>
                  ); })}
                </tbody>
              </table>
            </div>
          )}
        </Card>
      )}

      {data && tab === 'research' && (research
        ? <ResearchTab research={research} manager={manager} canEdit={canEdit} busy={busy.busy} onRun={runResearch} onSaved={load} />
        : <Card title="Research"><EmptyState compact icon="error" title="Research didn’t load" line="Try again in a moment." action={{ label: 'Try again', onClick: load }} /></Card>)}
      {data && finder && tab === 'segments' && <Segments segments={finder.segments} canEdit={canEdit} busy={busy.busy} onFind={find} onChanged={load} />}
      {data && finder && tab === 'replies' && <ReplyList canEdit={canEdit} onChanged={load} />}
      {data && tab === 'trades' && <Trades sequences={research?.sequences || []} canEdit={canEdit} />}
      {data && tab === 'sources' && <Sources data={data} manager={manager} onChanged={load} />}
      {data && finder && canEdit && tab === 'ideal' && <SiteSetup minScore={min} hasProfile={Boolean(data.profile?.ideal_customer)} onSaved={load} />}
      {data && tab === 'ideal' && <Ideal key={`${data.profile?.ideal_customer || ''}|${data.profile?.offer || ''}`} data={data} canEdit={canEdit} onSaved={() => { load(); setTab(data.sources.length || finder ? 'prospects' : 'sources'); }} />}
      {data && finder && tab === 'ideal' && <CheckQuestions key={checks.map((c) => c.id).join()} checks={checks} canEdit={canEdit} onSaved={load} />}
    </div>
  );
}

function Ideal({ data, canEdit, onSaved }: { data: Data; canEdit: boolean; onSaved: () => void }) {
  const [ideal, setIdeal] = useState(data.profile?.ideal_customer || '');
  const [offer, setOffer] = useState(data.profile?.offer || '');
  const [min, setMin] = useState(String(data.profile?.min_score ?? 60));
  const saving = useSubmit();
  const save = () => saving.run(async () => {
    try {
      await rpc('discovery', 'save_profile', { p_ideal: ideal, p_offer: offer, p_min_score: Number(min) || 60 });
      toast.success('Saved', { detail: 'New prospects are scored against this.' });
      onSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  return (
    <Card title="Your ideal customer" aside="Scores are measured against this">
      <div className="stack" style={{ gap: 12 }}>
        <label>What you sell
          <textarea rows={2} maxLength={1000} value={offer} disabled={!canEdit} onChange={(e) => setOffer(e.target.value)} placeholder="Bookkeeping and payroll software for small businesses" />
        </label>
        <label>Who buys it, and what tells you they need it now
          <textarea rows={5} maxLength={2000} value={ideal} disabled={!canEdit} onChange={(e) => setIdeal(e.target.value)}
            placeholder="Companies with 5 to 50 staff that just launched, raised money or started hiring. They still run finance on spreadsheets. Not agencies or enterprises." />
        </label>
        <label style={{ maxWidth: 220 }}>Hot from this score
          <input inputMode="numeric" value={min} disabled={!canEdit} onChange={(e) => setMin(e.target.value.replace(/\D/g, '').slice(0, 3))} />
        </label>
        {canEdit && <div className="form-actions"><button className="primary" disabled={saving.busy || !ideal.trim()} onClick={save}>Save</button></div>}
      </div>
    </Card>
  );
}

function Sources({ data, manager, onChanged }: { data: Data; manager: boolean; onChanged: () => void }) {
  const [form, setForm] = useState<{ name: string; kind: 'rss' | 'json'; url: string; items_path: string; company: string; website: string; signal: string; link: string; id: string } | null>(null);
  const busy = useSubmit();
  const taken = new Set(data.sources.map((s) => s.url));

  const save = (input: { name: string; kind: 'rss' | 'json'; url: string; items_path?: string; fields?: Record<string, string> }, id: string | null = null) => busy.run(async () => {
    try {
      await rpc('discovery', 'save_source', { p_source: id, p_data: input });
      toast.success('Source saved', { detail: 'Press “Find companies now” to read it.' });
      setForm(null); onChanged();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  const toggle = (s: Source) => busy.run(async () => {
    try { await rpc('discovery', 'save_source', { p_source: s.id, p_data: { ...s, active: !s.active } }); onChanged(); }
    catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });

  const remove = (s: Source) => busy.run(async () => {
    if (!(await confirmDialog(`Remove ${s.name}? Prospects you haven’t sent to CRM are removed with it.`))) return;
    try { await rpc('discovery', 'delete_source', { p_source: s.id }); onChanged(); }
    catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  });

  return (
    <>
      <Card title="Sources" aside="Public feeds that need no login">
        {!manager && <p className="notice" style={{ marginTop: 0 }}>Only owners and admins can add or change sources.</p>}
        {data.sources.length === 0 ? <EmptyState compact icon="search" title="No sources yet" line="Start with a suggestion below, or add any public RSS feed or JSON API." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Source</th><th>Last read</th><th className="num">Found</th><th className="num">Sent to CRM</th><th /></tr></thead>
              <tbody>
                {data.sources.map((s) => (
                  <tr key={s.id}>
                    <td><strong>{s.name}</strong> {!s.active && <span className="badge inactive">Paused</span>}<div className="muted small">{s.kind.toUpperCase()} · {s.url}</div></td>
                    <td className="small">{s.last_error ? <span className="badge failed" title={s.last_error}>Didn’t work</span> : s.last_pulled_at ? when(s.last_pulled_at) : <span className="muted">Not yet</span>}
                      {s.last_error && <div className="muted small">{s.last_error}</div>}</td>
                    <td className="num">{s.prospects}</td>
                    <td className="num">{s.added}</td>
                    <td className="row-actions">{manager && <>
                      <button className="small ghost" disabled={busy.busy} onClick={() => toggle(s)}>{s.active ? 'Pause' : 'Resume'}</button>
                      <button className="small ghost" disabled={busy.busy} onClick={() => remove(s)}>Remove</button>
                    </>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        {manager && !form && <div className="form-actions"><button onClick={() => setForm({ name: '', kind: 'rss', url: '', items_path: '', company: '', website: '', signal: '', link: '', id: '' })}>Add a source</button></div>}
        {manager && form && (
          <div className="stack" style={{ gap: 12, marginTop: 12 }}>
            <div className="form-grid">
              <label>Name<input maxLength={80} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
              <label>Kind
                <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value as any })}><option value="rss">RSS or Atom feed</option><option value="json">JSON API</option></select>
              </label>
              <label style={{ gridColumn: '1 / -1' }}>Address<input maxLength={500} placeholder="https://" value={form.url} onChange={(e) => setForm({ ...form, url: e.target.value })} /></label>
              {form.kind === 'json' && <>
                <label>Path to the list<input placeholder="data.items" value={form.items_path} onChange={(e) => setForm({ ...form, items_path: e.target.value })} /></label>
                <label>Company name field<input placeholder="name" value={form.company} onChange={(e) => setForm({ ...form, company: e.target.value })} /></label>
                <label>ID field<input placeholder="id" value={form.id} onChange={(e) => setForm({ ...form, id: e.target.value })} /></label>
                <label>Website field<input placeholder="url" value={form.website} onChange={(e) => setForm({ ...form, website: e.target.value })} /></label>
                <label>Signal field<input placeholder="description" value={form.signal} onChange={(e) => setForm({ ...form, signal: e.target.value })} /></label>
                <label>Link field<input placeholder="link" value={form.link} onChange={(e) => setForm({ ...form, link: e.target.value })} /></label>
              </>}
            </div>
            <p className="muted small" style={{ margin: 0 }}>Only use feeds whose terms allow automated reading. Discovery never logs in or reads private pages.</p>
            <div className="form-actions">
              <button className="primary" disabled={busy.busy} onClick={() => save({
                name: form.name, kind: form.kind, url: form.url, items_path: form.items_path,
                fields: form.kind === 'json' ? { id: form.id, company: form.company, website: form.website, signal: form.signal, link: form.link } : {}
              })}>Save source</button>
              <button className="ghost" onClick={() => setForm(null)}>Cancel</button>
            </div>
          </div>
        )}
      </Card>

      {manager && SUGGESTED.some((s) => !taken.has(s.url)) && (
        <Card title="Suggested sources">
          <div className="stack" style={{ gap: 8 }}>
            {SUGGESTED.filter((s) => !taken.has(s.url)).map((s) => (
              <div key={s.url} className="row-actions" style={{ justifyContent: 'space-between' }}>
                <span><strong>{s.name}</strong> <span className="muted small">{s.line}</span></span>
                <button className="small" disabled={busy.busy} onClick={() => save({ name: s.name, kind: s.kind, url: s.url })}>Add</button>
              </div>
            ))}
          </div>
        </Card>
      )}
    </>
  );
}

function ResearchTab({ research, manager, canEdit, busy, onRun, onSaved }: {
  research: Research; manager: boolean; canEdit: boolean; busy: boolean; onRun: (mode: 'research' | 'watch' | 'new') => void; onSaved: () => void;
}) {
  const st = research.settings;
  const [countries, setCountries] = useState(st.countries.join(', '));
  const [languages, setLanguages] = useState(st.languages.join(', '));
  const [daily, setDaily] = useState(String(st.daily_search_cap));
  const [monthly, setMonthly] = useState(String(st.monthly_spend_cap));
  const [perRun, setPerRun] = useState(String(st.run_searches));
  const [nightly, setNightly] = useState(st.nightly);
  const saving = useSubmit();
  const watching = Object.values(research.prospects).filter((p) => p.watched).length;
  const list = (v: string) => v.split(',').map((x) => x.trim()).filter(Boolean);

  const save = () => saving.run(async () => {
    try {
      await rpc('discovery', 'save_research_settings', { p_data: {
        countries: list(countries), languages: list(languages), daily_search_cap: daily || '0', monthly_spend_cap: monthly || '0', run_searches: perRun || '1', nightly
      } });
      toast.success('Research settings saved', { detail: nightly ? 'Research runs by itself every night.' : undefined });
      onSaved();
    } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });

  return (
    <>
      <Card title="Research on the public web" aside={research.demo ? 'Off in the demo company' : `${research.budget.searches_left} searches left today`}>
        <p className="muted" style={{ marginTop: 0 }}>{RULES}</p>
        {research.demo && <p className="notice">This is the demo company, so research doesn’t search the web here. In your own company it finds real prospects.</p>}
        {canEdit && (
          <div className="row-actions">
            <button className="primary" disabled={busy || research.demo} onClick={() => onRun('research')}>Research now</button>
            <button disabled={busy || research.demo || !watching} onClick={() => onRun('watch')}>Check {watching} watched {watching === 1 ? 'company' : 'companies'}</button>
          </div>
        )}
      </Card>

      <Card title="Where to look and how much to spend" aside={manager ? undefined : 'Only owners and admins can change these'}>
        <div className="form-grid">
          <label>Countries<input value={countries} disabled={!manager} onChange={(e) => setCountries(e.target.value)} placeholder="UAE, Saudi Arabia, Pakistan" /></label>
          <label>Languages<input value={languages} disabled={!manager} onChange={(e) => setLanguages(e.target.value)} placeholder="English, Arabic" /></label>
          <label>Searches per run<input inputMode="numeric" value={perRun} disabled={!manager} onChange={(e) => setPerRun(e.target.value.replace(/\D/g, '').slice(0, 2))} /></label>
          <label>Searches a day, at most<input inputMode="numeric" value={daily} disabled={!manager} onChange={(e) => setDaily(e.target.value.replace(/\D/g, '').slice(0, 3))} /></label>
          <label>Spend a month, at most ($)<input inputMode="decimal" value={monthly} disabled={!manager} onChange={(e) => setMonthly(e.target.value.replace(/[^\d.]/g, '').slice(0, 7))} /></label>
          <label className="check"><input type="checkbox" checked={nightly} disabled={!manager} onChange={(e) => setNightly(e.target.checked)} /> Run every night, and re-check watched companies</label>
        </div>
        <p className="muted small">Each search costs about $0.01, plus the pages Claude reads. A run stops before it can go over your caps. This month: {money(research.budget.spent_this_month)} of {money(research.budget.monthly_spend_cap)}.</p>
        {manager && <div className="form-actions"><button className="primary" disabled={saving.busy} onClick={save}>Save</button></div>}
      </Card>

      <Card title="Run history" aside="Last 25 runs">
        {research.runs.length === 0 ? <EmptyState compact icon="search" title="No research yet" line="Press “Research now” to run the first one." /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>Run</th><th>Searches</th><th>Result</th><th className="num">Cost</th></tr></thead>
              <tbody>
                {research.runs.map((r) => (
                  <tr key={r.id}>
                    <td className="small">{when(r.started_at)}</td>
                    <td className="small">{RUN_LABEL[r.mode]} · {r.trigger === 'nightly' ? 'Nightly' : 'By hand'}
                      {r.queries?.length > 0 && <div className="muted small" title={r.queries.join('\n')}>{r.queries.slice(0, 2).join(' · ')}{r.queries.length > 2 ? ` +${r.queries.length - 2}` : ''}</div>}</td>
                    <td className="small">{r.searches_used} of {r.max_searches}{r.fetches_used ? ` · ${r.fetches_used} pages read` : ''}</td>
                    <td className="small">
                      {r.status === 'running' ? <span className="badge pending">Running</span>
                        : r.status === 'failed' ? <><span className="badge failed">Didn’t finish</span>{r.error && <div className="muted small">{r.error}</div>}</>
                          : r.status === 'skipped' ? <><span className="badge inactive">Skipped</span>{r.error && <div className="muted small">{r.error}</div>}</>
                            : <>{r.added} new{r.merged ? `, ${r.merged} updated` : ''}{r.in_crm ? `, ${r.in_crm} already in CRM` : ''}{r.dropped ? <span className="muted"> · {r.dropped} dropped without a source</span> : ''}</>}
                    </td>
                    <td className="num">{money(r.cost_estimate)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>
    </>
  );
}

// Each trade group can send its prospects to its own sequence; groups without one use the sequence picked for Find and email
type TradeGroup = { code: string; name: string; prospects: number; with_email: number; sequence_id: string | null; sequence: string | null };
function Trades({ sequences, canEdit }: { sequences: { id: string; name: string }[]; canEdit: boolean }) {
  const [groups, setGroups] = useState<TradeGroup[] | null>(null);
  const [all, setAll] = useState(false);
  const load = useCallback(async () => {
    try { setGroups(await rpc<TradeGroup[]>('discovery', 'trade_groups')); }
    catch (err: any) { toast.error('Couldn’t load trades', { detail: err.message }); setGroups([]); }
  }, []);
  useEffect(() => { load(); }, [load]);
  const pick = async (g: TradeGroup, id: string) => {
    try { await rpc('discovery', 'set_trade_sequence', { p_group: g.code, p_sequence: id || null }); await load(); }
    catch (err: any) { toast.error('Couldn’t save', { detail: err.message }); }
  };
  if (!groups) return <p className="muted">Loading…</p>;
  const shown = all ? groups : groups.filter((g) => g.prospects > 0 || g.sequence_id);
  return (
    <section className="card">
      <p className="muted">New companies are matched to one of ErpJoy’s trades from their registry industry code or their website. Give a trade group its own sequence so its emails speak to that trade.</p>
      <table>
        <thead><tr><th>Trade group</th><th>Prospects</th><th>With email</th><th>Sequence</th></tr></thead>
        <tbody>
          {shown.map((g) => (
            <tr key={g.code}>
              <td>{g.name}</td><td>{g.prospects}</td><td>{g.with_email}</td>
              <td>
                <select aria-label={`Sequence for ${g.name}`} disabled={!canEdit} value={g.sequence_id || ''} onChange={(e) => pick(g, e.target.value)}>
                  <option value="">Same as Find and email</option>
                  {sequences.map((q) => <option key={q.id} value={q.id}>{q.name}</option>)}
                </select>
              </td>
            </tr>
          ))}
          {!shown.length && <tr><td colSpan={4} className="muted">No companies tagged with a trade yet. Run New in registries.</td></tr>}
        </tbody>
      </table>
      <button className="small ghost" onClick={() => setAll(!all)}>{all ? 'Only groups with prospects' : `Show all ${groups.length} groups`}</button>
    </section>
  );
}
