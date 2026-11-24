import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { PageBlock, dayText, pctText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

export default function LandingPages() {
  return <AppShell><PagesApp /></AppShell>;
}

type Row = { id: string; slug: string; title: string; status: string; views: number; leads: number; visitors: number; utm_campaign: string | null; updated_at: string; published_at: string | null };

const STARTER = [
  { type: 'hero', heading: 'Say what you offer in one line', text: 'One or two sentences on why it matters to the person reading.', button: 'Get started' },
  { type: 'text', heading: 'Why people choose us', text: 'A short paragraph or two. Keep it plain and specific.' },
  { type: 'form', heading: 'Tell us where to reach you', fields: ['name', 'email', 'company'], button: 'Send', consent: 'Email me news and offers. You can unsubscribe at any time.' }
];

type View = 'all' | 'live' | 'draft';
const VIEWS: View[] = ['all', 'live', 'draft'];
const VIEW_NAMES: Record<View, string> = { all: 'All', live: 'Live', draft: 'Drafts' };

type Template = { key: string; goal: string; title: string; description?: string; thanks?: string; blocks: PageBlock[] };
type TradeTemplates = { code: string; name: string; templates: Template[] };

// Pick a page built for the company's trade: each one follows the sequence that turns visitors into
// sign-ups (outcome, problem, benefits, steps, proof, objections, risk reversal, short form).
function TemplatePicker({ onPick, onClose, busy }: { onPick: (t: Template | null) => void; onClose: () => void; busy: boolean }) {
  const [mine, setMine] = useState<TradeTemplates[] | null>(null);
  const [all, setAll] = useState<{ code: string; name: string }[]>([]);
  const [query, setQuery] = useState('');
  const [picked, setPicked] = useState<TradeTemplates | null>(null);
  useEffect(() => {
    rpc<{ mine: TradeTemplates[]; all: { code: string; name: string }[] }>('marketing', 'landing_template_list', { p_code: null })
      .then((d) => { setMine(d.mine); setAll(d.all); }).catch(() => setMine([]));
  }, []);
  const open = async (code: string) => {
    try {
      const d = await rpc<{ mine: TradeTemplates[] }>('marketing', 'landing_template_list', { p_code: code });
      setPicked(d.mine.find((x) => x.code === code) || null);
    } catch (err: any) { toast.error('That template didn’t load', { detail: err.message }); }
  };
  const q = query.trim().toLowerCase();
  const found = q.length < 2 ? [] : all.filter((x) => x.name.toLowerCase().includes(q)).slice(0, 12);
  const list = picked ? [picked] : mine || [];
  return (
    <div className="card stack">
      <div className={m.row} style={{ justifyContent: 'space-between' }}>
        <h3 className={m.title} style={{ margin: 0 }}>Start from a page built for your trade</h3>
        <button type="button" className="ghost small" onClick={onClose} aria-label="Close the template picker">Close</button>
      </div>
      <p className="muted small" style={{ margin: 0 }}>Each one is written to turn visitors into sign-ups: the result they want, the problem, what they get, how it works, real quotes, their questions, and a short form. Fill in the [brackets] with your own details.</p>
      {mine === null ? <p className="muted" role="status">Loading templates…</p> : list.length === 0 && !picked ? <p className="muted small" style={{ margin: 0 }}>Set your industry in Settings to see pages for your trade first, or search below.</p> : (
        <div className="stack" style={{ gap: 8 }}>
          {list.map((trade) => trade.templates.map((tpl) => (
            <div key={`${trade.code}-${tpl.key}`} className={m.row} style={{ justifyContent: 'space-between', border: '1px solid var(--border)', borderRadius: 12, padding: 12 }}>
              <div><strong>{tpl.title}</strong><div className="muted small">{trade.name} · Goal: {tpl.goal}</div></div>
              <button className="small" disabled={busy} onClick={() => onPick(tpl)} aria-label={`Use ${tpl.title}`}>Use this page</button>
            </div>
          )))}
        </div>
      )}
      <label className="small">Another trade<input value={query} placeholder="Search, for example dentist, bakery, freight" onChange={(e) => { setQuery(e.target.value); setPicked(null); }} /></label>
      {found.length > 0 && !picked && <div className={m.chips}>{found.map((x) => <button key={x.code} type="button" className="small" onClick={() => open(x.code)}>{x.name}</button>)}</div>}
      <button className="ghost small" style={{ justifySelf: 'start' }} disabled={busy} onClick={() => onPick(null)}>Start with a blank page instead</button>
    </div>
  );
}

function PagesApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [rows, setRows] = useState<Row[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const [picking, setPicking] = useState(false);
  const [q, setQ] = useState('');
  const view: View = VIEWS.includes(router.query.status as View) ? (router.query.status as View) : 'all';
  const setView = (v: View) => router.replace({ pathname: router.pathname, query: v === 'all' ? {} : { status: v } }, undefined, { shallow: true, scroll: false });

  const load = useCallback(async () => {
    try {
      const data = await rpc<{ pages: Row[]; url: string }>('marketing', 'page_list');
      setRows(data.pages);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const create = () => setPicking(true);
  const start = (tpl: Template | null) => run(async () => {
    try {
      const slug = `page-${Math.random().toString(36).slice(2, 8)}`;
      const data = tpl ? { title: tpl.title, description: tpl.description || '', thanks: tpl.thanks || '', slug, blocks: tpl.blocks } : { title: 'New landing page', slug, blocks: STARTER };
      const id = await rpc<string>('marketing', 'save_page', { p_id: null, p_data: data });
      router.push(`/dashboard/marketing/page/${id}`);
    } catch (err: any) { toast.error('Couldn’t start a page', { detail: err.message }); }
  });

  const head = (
    <PageHead title="Landing pages" line="A simple page with a sign-up form. Every sign-up becomes a lead in your CRM, with the campaign that brought them.">
      {canEdit && <button className="primary" onClick={create} disabled={busy || picking}>New landing page</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Pages didn’t load" message={error} onRetry={load} /></div>;
  if (!rows) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={3} columns={5} /></div>;

  const live = rows.filter((r) => r.status === 'published');
  const visitors = live.reduce((n, r) => n + (r.visitors || 0), 0);
  const leads = live.reduce((n, r) => n + (r.leads || 0), 0);
  // A live page with a fair number of visitors and no sign-ups is the one to fix first.
  const stalled = live.filter((r) => r.visitors >= 20 && r.leads === 0);
  const term = q.trim().toLowerCase();
  const matches = rows.filter((r) => !term || `${r.title} ${r.slug} ${r.utm_campaign || ''}`.toLowerCase().includes(term));
  const inView = (r: Row, v: View) => v === 'all' || (v === 'live' ? r.status === 'published' : r.status !== 'published');
  const shown = matches.filter((r) => inView(r, view));
  const clear = () => { setQ(''); setView('all'); };

  return (
    <div className="stack">
      <MarketingNav />
      {head}
      {picking && <TemplatePicker busy={busy} onPick={start} onClose={() => setPicking(false)} />}
      {rows.length === 0 ? (
        <div className="card"><EmptyState icon="lead" title="No landing pages yet" line="Make one for an ad, an event or a social post. It takes a couple of minutes."
          action={canEdit ? { label: 'New landing page', onClick: create } : undefined} /></div>
      ) : (
        <>
          <div className="stats">
            <Stat label="Sign-up rate, live pages" value={pctText(leads, visitors)} note={`${leads.toLocaleString()} sign-ups from ${visitors.toLocaleString()} visitors`} />
            <Stat label="Live pages" value={live.length.toLocaleString()} note={`${(rows.length - live.length).toLocaleString()} drafts`} />
            <Stat label="Live with no sign-ups" value={stalled.length.toLocaleString()} note="20 or more visitors, nobody signed up" tone={stalled.length ? 'warn' : 'good'} />
          </div>
          {stalled.length > 0 && (
            <section className="card" aria-labelledby="lp-next">
              <h2 id="lp-next" className={m.title}>Needs your attention</h2>
              <ul className={m.attention}>
                {stalled.map((r) => (
                  <li key={r.id}>
                    <span><span className="badge warn">No sign-ups</span> <strong>{r.title}</strong>: {r.visitors.toLocaleString()} visitors, nobody signed up. Try a shorter form or a clearer headline.</span>
                    <Link className="button ghost" href={`/dashboard/marketing/page/${r.id}`}>Edit<span className="sr-only"> {r.title}</span></Link>
                  </li>
                ))}
              </ul>
            </section>
          )}
          <div className={m.toolbar}>
            <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search by title, address or tag" aria-label="Search landing pages" />
            <Segmented label="Filter pages by status" value={view} onChange={setView}
              options={VIEWS.map((v) => ({ value: v, label: `${VIEW_NAMES[v]} ${matches.filter((r) => inView(r, v)).length}` }))} />
          </div>
          <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'page' : 'pages'} shown</p>
          {shown.length === 0 ? (
            <div className="card"><EmptyState compact icon="lead" title="No pages match" line="Nothing fits this search and status."
              action={{ label: 'Clear filters', onClick: clear }} /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <caption className="sr-only">Landing pages</caption>
                <thead><tr><th scope="col">Page</th><th scope="col">Status</th><th scope="col" className={`num ${m.hideSm}`}>Visitors</th><th scope="col" className={`num ${m.hideSm}`}>Sign-ups</th><th scope="col" className="num">Sign-up rate</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {shown.map((row) => (
                    <tr key={row.id}>
                      <td className="wrap"><Link href={`/dashboard/marketing/page/${row.id}`}><strong>{row.title}</strong></Link><div className="muted small">/lp/{row.slug}{row.utm_campaign ? ` · tag ${row.utm_campaign}` : ''}</div></td>
                      <td><span className={`badge ${row.status === 'published' ? 'active' : 'draft'}`}>{row.status === 'published' ? 'Live' : 'Draft'}</span>
                        <div className="muted small">{row.status === 'published' ? `Since ${dayText(row.published_at)}` : `Edited ${dayText(row.updated_at)}`}</div></td>
                      <td className={`num ${m.hideSm}`}>{row.visitors.toLocaleString()}</td>
                      <td className={`num ${m.hideSm}`}>{row.leads.toLocaleString()}</td>
                      <td className="num">{pctText(row.leads, row.visitors)}</td>
                      <td className="row-actions">
                        {row.status === 'published' && <a className="button small ghost" href={`/lp/${row.slug}`} target="_blank" rel="noreferrer" aria-label={`Open ${row.title} in a new tab`}><Icon name="external" size={14} /> Open</a>}
                        <Link className="button small" href={`/dashboard/marketing/page/${row.id}`} aria-label={`Edit ${row.title}`}>Edit</Link>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}
      <p className={m.hint}>Add utm tags to the links you share (for example ?utm_source=linkedin&amp;utm_campaign=spring) and the attribution report shows which ones lead to sales.</p>
    </div>
  );
}
