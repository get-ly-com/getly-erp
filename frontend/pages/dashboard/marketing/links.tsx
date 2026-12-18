import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { dateTimeText, dayText } from '@/lib/marketing';
import { qrSvgPath } from '@/lib/qr';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

// Short links and QR codes (8615). One short address per flyer, shop window, receipt or bio, with visits by day,
// device and country. QR codes are drawn in the browser by lib/qr (no package) and download as SVG or PNG.

export default function LinksPage() {
  return <AppShell><LinksApp /></AppShell>;
}

const BASE = 'https://app.erpjoy.com/go/';
const DAYS = 30;
const PNG_SIZE = 1024;

type Link = {
  id: string; code: string; name: string; url: string; fallback_url: string | null; utm_campaign: string | null;
  expires_at: string | null; paused: boolean; created_at: string; state: 'live' | 'paused' | 'ended';
  scans: number; qr_scans: number; visitors: number; recent: number; last_at: string | null;
};
type Day = { day: string; scans: number; qr?: number };
type Overview = {
  days: number; links: Link[]; by_day: Day[]; link_days: Record<string, Day[]>;
  devices: Record<string, number>; countries: { country: string; scans: number }[]; referrers: { host: string; scans: number }[];
  tags: string[]; can_manage: boolean;
};
type Draft = { id?: string; name: string; url: string; fallback_url: string; utm_campaign: string; expires_on: string };

const blank = (): Draft => ({ name: '', url: '', fallback_url: '', utm_campaign: '', expires_on: '' });
const STATE: Record<Link['state'], { label: string; badge: string }> = {
  live: { label: 'Live', badge: 'paid' }, paused: { label: 'Paused', badge: 'pending' }, ended: { label: 'Ended', badge: 'cancelled' }
};
const shortUrl = (code: string) => `${BASE}${code}`;
const qrTarget = (code: string) => `${shortUrl(code)}?q=1`;
const okUrl = (v: string) => /^https?:\/\/[^\s]+$/i.test(v.trim());

function qrSvgText(value: string): string {
  const qr = qrSvgPath(value);
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${qr.size * 10}" height="${qr.size * 10}" viewBox="0 0 ${qr.size} ${qr.size}" shape-rendering="crispEdges">`
    + `<rect width="100%" height="100%" fill="#fff"/><path d="${qr.path}" fill="#000"/></svg>`;
}

function saveBlob(blob: Blob, filename: string) {
  const href = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = href; a.download = filename;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(href), 1000);
}

function downloadSvg(code: string) {
  saveBlob(new Blob([qrSvgText(qrTarget(code))], { type: 'image/svg+xml' }), `qr-${code}.svg`);
}

function downloadPng(code: string) {
  const img = new Image();
  img.onload = () => {
    const canvas = document.createElement('canvas');
    canvas.width = PNG_SIZE; canvas.height = PNG_SIZE;
    const ctx = canvas.getContext('2d');
    if (!ctx) { toast.error('Couldn’t make the PNG'); return; }
    ctx.imageSmoothingEnabled = false;
    ctx.drawImage(img, 0, 0, PNG_SIZE, PNG_SIZE);
    canvas.toBlob((b) => (b ? saveBlob(b, `qr-${code}.png`) : toast.error('Couldn’t make the PNG')), 'image/png');
  };
  img.onerror = () => toast.error('Couldn’t make the PNG');
  img.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(qrSvgText(qrTarget(code)))}`;
}

function QrPreview({ code, size = 200 }: { code: string; size?: number }) {
  const qr = useMemo(() => { try { return qrSvgPath(qrTarget(code)); } catch { return null; } }, [code]);
  if (!qr) return <p className="muted small">Couldn’t draw the QR code.</p>;
  return (
    <svg width={size} height={size} viewBox={`0 0 ${qr.size} ${qr.size}`} shapeRendering="crispEdges" role="img"
      aria-label={`QR code for ${shortUrl(code)}`} style={{ background: '#fff', borderRadius: 8 }}>
      <path d={qr.path} fill="#000" />
    </svg>
  );
}

function Bars({ days, label }: { days: Day[]; label: string }) {
  const max = Math.max(1, ...days.map((d) => d.scans));
  return (
    <div role="img" aria-label={label} style={{ display: 'flex', alignItems: 'flex-end', gap: 2, height: 64 }}>
      {days.map((d) => (
        <span key={d.day} title={`${dayText(d.day)}: ${d.scans}`}
          style={{ flex: 1, minWidth: 2, height: `${Math.max(2, (100 * d.scans) / max)}%`, background: d.scans ? 'var(--accent)' : 'var(--sunken)', borderRadius: 2 }} />
      ))}
    </div>
  );
}

function fillDays(rows: Day[] | undefined, all: Day[]): Day[] {
  const byDay = new Map((rows || []).map((r) => [r.day, r.scans]));
  return all.map((d) => ({ day: d.day, scans: byDay.get(d.day) || 0 }));
}

async function copy(text: string) {
  try { await navigator.clipboard.writeText(text); toast.success('Link copied'); }
  catch { toast.error('Couldn’t copy. Select the link and copy it yourself.'); }
}

function LinksApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const [open, setOpen] = useState<Link | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('marketing', 'short_links_overview', { p_days: DAYS })); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!draft) return;
    if (!okUrl(draft.url)) { toast.error('The address must start with https:// or http://'); return; }
    if (draft.fallback_url && !okUrl(draft.fallback_url)) { toast.error('The fallback address must start with https:// or http://'); return; }
    run(async () => {
      try {
        const expires = draft.expires_on ? new Date(`${draft.expires_on}T23:59:59`).toISOString() : '';
        const out = await rpc<{ id: string; code: string }>('marketing', 'short_link_save', {
          p_data: { id: draft.id, name: draft.name, url: draft.url.trim(), fallback_url: draft.fallback_url.trim(), utm_campaign: draft.utm_campaign, expires_at: expires }
        });
        toast.success(draft.id ? 'Link updated' : `Short link ready: ${shortUrl(out.code)}`);
        setDraft(null);
        await load();
      } catch (err: any) { toast.error('Couldn’t save the link', { detail: err.message }); }
    });
  };

  const togglePause = async (l: Link) => {
    if (!l.paused && !(await confirmDialog(`Pause ${l.name}? People who scan it will ${l.fallback_url ? 'go to the fallback address' : 'see "not found"'} until you restart it.`, { confirmLabel: 'Pause link' }))) return;
    run(async () => {
      try { await rpc('marketing', 'short_link_pause', { p_id: l.id, p_paused: !l.paused }); toast.success(l.paused ? 'Link restarted' : 'Link paused'); await load(); }
      catch (err: any) { toast.error('Couldn’t change it', { detail: err.message }); }
    });
  };

  const head = (
    <PageHead title="Short links and QR codes" line="One short address for each flyer, window sign, receipt or bio. See who scans it, by day, device and country.">
      {data?.can_manage && <button onClick={() => setDraft(blank())}>New short link</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Short links didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={5} /></div>;

  const total = data.by_day.reduce((s, d) => s + d.scans, 0);
  const qrTotal = data.by_day.reduce((s, d) => s + (d.qr || 0), 0);
  const live = data.links.filter((l) => l.state === 'live').length;
  const mobile = data.devices.mobile || 0;
  const people = Object.entries(data.devices).filter(([k]) => k !== 'bot').reduce((s, [, n]) => s + n, 0);

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      <div className="stats">
        <Stat label={`Visits, last ${data.days} days`} value={total.toLocaleString()} spark={data.by_day.map((d) => d.scans)} sparkLabel="Visits by day" />
        <Stat label="From QR codes" value={qrTotal.toLocaleString()} note={total ? `${Math.round((100 * qrTotal) / total)}% of visits` : 'No visits yet'} />
        <Stat label="On a phone" value={people ? `${Math.round((100 * mobile) / people)}%` : '-'} note={data.devices.bot ? `${data.devices.bot} link previews not counted` : undefined} />
        <Stat label="Live links" value={live.toString()} note={`${data.links.length} in all`} />
      </div>

      <section className="card">
        <h3 className={m.title}>Links</h3>
        {data.links.length === 0 ? (
          <EmptyState compact icon="analytics" title="No short links yet" line="Make one for your next flyer or shop window. Print the QR code and watch the scans come in." />
        ) : (
          <div className="table-wrap"><table>
            <caption className="sr-only">Short links and their visits</caption>
            <thead><tr><th scope="col">Link</th><th scope="col">Status</th><th scope="col" className="num">Visits</th>
              <th scope="col" className={`num ${m.hideSm}`}>People</th><th scope="col" className={`num ${m.hideSm}`}>QR</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{data.links.map((l) => (
              <tr key={l.id}>
                <td className="wrap">
                  <strong>{l.name}</strong>
                  <div className="small"><code>{shortUrl(l.code)}</code></div>
                  <div className="muted small" style={{ wordBreak: 'break-all' }}>Goes to {l.url}{l.utm_campaign ? ` · tag ${l.utm_campaign}` : ''}{l.expires_at ? ` · ends ${dayText(l.expires_at)}` : ''}</div>
                </td>
                <td><span className={`badge ${STATE[l.state].badge}`}>{STATE[l.state].label}</span></td>
                <td className="num">{l.scans}<div className="muted small">{l.recent} in {data.days} days</div></td>
                <td className={`num ${m.hideSm}`}>{l.visitors}</td>
                <td className={`num ${m.hideSm}`}>{l.qr_scans}</td>
                <td className="actions">
                  <button className="ghost small" onClick={() => copy(shortUrl(l.code))}>Copy</button>
                  <button className="ghost small" onClick={() => setOpen(l)}>QR and visits</button>
                  {data.can_manage && <>
                    <button className="ghost small" onClick={() => setDraft({ id: l.id, name: l.name, url: l.url, fallback_url: l.fallback_url || '', utm_campaign: l.utm_campaign || '', expires_on: l.expires_at ? l.expires_at.slice(0, 10) : '' })}>Edit</button>
                    <button className="ghost small" disabled={busy} onClick={() => togglePause(l)}>{l.paused ? 'Restart' : 'Pause'}</button>
                  </>}
                </td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      {total > 0 && (
        <div className={m.grid}>
          <section className="card" aria-labelledby="sl-days">
            <h3 id="sl-days" className={m.title}>Visits by day <span className="muted">last {data.days} days</span></h3>
            <Bars days={data.by_day} label={`Visits by day, ${total} in all`} />
          </section>
          <section className="card" aria-labelledby="sl-where">
            <h3 id="sl-where" className={m.title}>Where visits come from</h3>
            <ul className={m.sample}>
              {data.countries.map((c) => <li key={c.country}><span>{c.country}</span><span>{c.scans}</span></li>)}
              {data.referrers.map((r) => <li key={r.host}><span>{r.host}</span><span>{r.scans}</span></li>)}
              {data.countries.length === 0 && data.referrers.length === 0 && <li><span className="muted">No country or website seen yet. QR scans and typed links have no website.</span></li>}
            </ul>
          </section>
        </div>
      )}

      {open && (
        <Modal title={open.name} onClose={() => setOpen(null)} wide>
          <div className={m.grid}>
            <div className="stack" style={{ alignItems: 'center' }}>
              <QrPreview code={open.code} />
              <div className={m.row}>
                <button className="ghost" onClick={() => downloadPng(open.code)}>Download PNG</button>
                <button className="ghost" onClick={() => downloadSvg(open.code)}>Download SVG</button>
              </div>
              <p className={m.hint}>The QR code opens {shortUrl(open.code)} and is counted as a scan. Print the SVG for large signs.</p>
            </div>
            <div className="stack">
              <div className={m.row}><code className={m.grow}>{shortUrl(open.code)}</code><button className="ghost small" onClick={() => copy(shortUrl(open.code))}>Copy</button></div>
              <Bars days={fillDays(data.link_days[open.id], data.by_day)} label={`${open.name}: visits by day`} />
              <p className="muted small">{open.scans} visits in all, {open.visitors} people, {open.qr_scans} from the QR code.{open.last_at ? ` Last visit ${dateTimeText(open.last_at)}.` : ''}</p>
            </div>
          </div>
        </Modal>
      )}

      {draft && (
        <Modal title={draft.id ? 'Edit short link' : 'New short link'} onClose={() => setDraft(null)}>
          <form onSubmit={save} className={m.fields}>
            <div className="form-grid">
              <label>Goes to<input required type="url" maxLength={2000} value={draft.url} placeholder="https://yourshop.com/spring" onChange={(e) => setDraft({ ...draft, url: e.target.value })} /></label>
              <label>Name<input maxLength={120} value={draft.name} placeholder="Window poster, Dubai Mall" onChange={(e) => setDraft({ ...draft, name: e.target.value })} /></label>
              <label>Campaign tag<input maxLength={100} value={draft.utm_campaign} list="link-tags" placeholder="spring-offer" onChange={(e) => setDraft({ ...draft, utm_campaign: e.target.value })} /></label>
              <label>Ends on<input type="date" value={draft.expires_on} onChange={(e) => setDraft({ ...draft, expires_on: e.target.value })} /></label>
              <label>When paused or ended, go to<input type="url" maxLength={2000} value={draft.fallback_url} placeholder="https://yourshop.com" onChange={(e) => setDraft({ ...draft, fallback_url: e.target.value })} /></label>
            </div>
            <datalist id="link-tags">{data.tags.map((t) => <option key={t} value={t} />)}</datalist>
            <p className={m.hint}>The short address never changes, so printed QR codes keep working when you change where it goes. With a campaign tag, visits arrive with utm tags so leads and sales count for that campaign. With no fallback, a paused or ended link shows “not found”.</p>
            <div className="form-actions">
              <button type="button" className="ghost" onClick={() => setDraft(null)}>Cancel</button>
              <button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save link'}</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}
