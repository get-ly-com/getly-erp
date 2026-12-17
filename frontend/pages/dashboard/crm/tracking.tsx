import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import NewTag from '@/components/NewTag';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { shortUrl, snippetFor } from '@/lib/visitorTracking';

// Website visitor tracking (migration 8453): the snippet to paste, allowed domains, on/off, and what it has seen.

type Site = { site_key: string; allowed_domains: string[]; active: boolean; respect_dnt: boolean; keep_query: boolean; updated_at: string };
type Page = { url: string; title: string | null; views: number; visitors: number };
type Overview = { site: Site | null; can_edit: boolean; views_30d: number; identified: number; anonymous: number; top_pages: Page[] };

export default function Tracking() {
  return <AppShell><TrackingApp /></AppShell>;
}

function TrackingApp() {
  const [view, setView] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [domains, setDomains] = useState('');
  const [active, setActive] = useState(true);
  const [respectDnt, setRespectDnt] = useState(true);
  const [keepQuery, setKeepQuery] = useState(false);
  const [requireConsent, setRequireConsent] = useState(true);
  const { busy, run } = useSubmit();

  const fill = (o: Overview) => {
    setView(o);
    if (o.site) {
      setDomains(o.site.allowed_domains.join('\n'));
      setActive(o.site.active);
      setRespectDnt(o.site.respect_dnt);
      setKeepQuery(o.site.keep_query);
    }
  };
  const load = useCallback(async () => {
    try { fill(await rpc<Overview>('crm', 'track_overview')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = () => run(async () => {
    try {
      const list = domains.split(/[\s,]+/).map((d) => d.trim()).filter(Boolean);
      fill(await rpc<Overview>('crm', 'track_site_save', { p_domains: list, p_active: active, p_respect_dnt: respectDnt, p_keep_query: keepQuery }));
      toast.success('Tracking settings saved');
    } catch (err: any) { toast.error(err.message); }
  });

  const newKey = () => run(async () => {
    const ok = await confirmDialog('Make a new site key? The snippet already on your website stops recording at once, and you will need to paste the new one.', { confirmLabel: 'Make new key' });
    if (!ok) return;
    try { await rpc('crm', 'track_new_key'); toast.success('New site key made. Paste the new snippet on your website.'); await load(); }
    catch (err: any) { toast.error(err.message); }
  });

  const head = (
    <div className="page-head"><div>
      <h1><NewTag />Website visits</h1>
      <p className="muted">Paste one line on your website to see which pages people read. Visitors stay anonymous until they fill in
        a form or chat with you; then their earlier and later visits show on their contact.</p>
    </div></div>
  );
  if (error) return <div className="stack"><CrmNav />{head}<ErrorNotice title="Website visits didn’t load" message={error} onRetry={load} /></div>;
  if (!view) return <div className="stack"><CrmNav />{head}<SkeletonTable rows={5} columns={3} /></div>;

  const site = view.site;
  const origin = typeof window === 'undefined' ? '' : window.location.origin;
  const snippet = site ? snippetFor(origin, site.site_key, requireConsent, !site.respect_dnt) : '';
  const copy = () => navigator.clipboard.writeText(snippet).then(() => toast.success('Snippet copied'), () => toast.error('Copy didn’t work. Select the text and copy it.'));

  return (
    <div className="stack">
      <CrmNav />
      {head}

      <div className="row" style={{ gap: 12, flexWrap: 'wrap' }}>
        <section className="card" style={{ flex: '1 1 160px' }}><div className="muted small">Page views, last 30 days</div><strong>{view.views_30d}</strong></section>
        <section className="card" style={{ flex: '1 1 160px' }}><div className="muted small">Known visitors (linked to a contact)</div><strong>{view.identified}</strong></section>
        <section className="card" style={{ flex: '1 1 160px' }}><div className="muted small">Anonymous visitors</div><strong>{view.anonymous}</strong></section>
      </div>

      <section className="card stack">
        <h2>Settings</h2>
        <label>Your website domains (one per line; sub-domains are included)
          <textarea rows={3} value={domains} disabled={!view.can_edit} onChange={(e) => setDomains(e.target.value)} placeholder="yourshop.com" />
        </label>
        <label className="row" style={{ gap: 8 }}><input type="checkbox" checked={active} disabled={!view.can_edit} onChange={(e) => setActive(e.target.checked)} />Record page views</label>
        <label className="row" style={{ gap: 8 }}><input type="checkbox" checked={respectDnt} disabled={!view.can_edit} onChange={(e) => setRespectDnt(e.target.checked)} />Don’t track visitors whose browser asks not to be tracked (Do Not Track or Global Privacy Control). Recommended.</label>
        <label className="row" style={{ gap: 8 }}><input type="checkbox" checked={keepQuery} disabled={!view.can_edit} onChange={(e) => setKeepQuery(e.target.checked)} />Keep the part of the address after “?” (it can contain personal details, so it is off by default)</label>
        {view.can_edit
          ? <div className="row" style={{ gap: 8 }}>
              <button onClick={save} disabled={busy}>Save</button>
              {site && <button className="secondary" onClick={newKey} disabled={busy}>Make a new site key</button>}
            </div>
          : <p className="muted small">Only owners and admins can change these settings.</p>}
      </section>

      <section className="card stack">
        <h2>Your snippet</h2>
        {!site ? <p className="muted">Add your website domain and save to get your snippet.</p> : (
          <>
            <label className="row" style={{ gap: 8 }}><input type="checkbox" checked={requireConsent} onChange={(e) => setRequireConsent(e.target.checked)} />Wait for cookie consent (recommended in the UK and EU)</label>
            <p className="muted small">Paste this just before <code>&lt;/body&gt;</code> on every page of your website.</p>
            <pre style={{ whiteSpace: 'pre-wrap', wordBreak: 'break-all' }}><code>{snippet}</code></pre>
            <div><button className="secondary" onClick={copy}>Copy snippet</button></div>
            {requireConsent && (
              <p className="muted small">Nothing is recorded until your cookie banner calls <code>window.erpjoy.consent(true)</code> when the
                visitor agrees. Call <code>window.erpjoy.consent(false)</code> if they say no or take it back; the visitor id is then removed.</p>
            )}
            <p className="muted small">To link a visitor when your own form is sent, pass <code>window.erpjoy.visitorId()</code> with the form.</p>
            <div className="notice">
              <strong>Tell your visitors.</strong> This sets a first-party cookie called <code>ej_vid</code> (kept 13 months) and records
              the pages each visitor reads. List it in your website’s cookie notice and privacy policy. We never store visitors’ IP
              addresses, and page views older than 13 months are removed automatically.
            </div>
          </>
        )}
      </section>

      <section className="stack">
        <h2>Top pages, last 30 days</h2>
        {view.top_pages.length === 0
          ? <EmptyState title="No page views yet" line="Once the snippet is on your website, the pages people read show here." />
          : (
            <div className="table-wrap"><table>
              <thead><tr><th>Page</th><th className="num">Views</th><th className="num">Visitors</th></tr></thead>
              <tbody>{view.top_pages.map((p) => (
                <tr key={p.url}>
                  <td>{p.title || shortUrl(p.url)}<div className="muted small">{shortUrl(p.url)}</div></td>
                  <td className="num">{p.views}</td><td className="num">{p.visitors}</td>
                </tr>
              ))}</tbody>
            </table></div>
          )}
      </section>
    </div>
  );
}
