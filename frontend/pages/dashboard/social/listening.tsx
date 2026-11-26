import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SocialNav from '@/components/SocialNav';
import { PLATFORMS, PlatformMark } from '@/components/SocialForms';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Social listening: brand, keyword and competitor monitors. They read what reaches the social inbox
// (comments on posts published from Get-ly, X mentions, and mentions added by hand) and flag every
// message that uses the words you care about, with a rough tone. New matches ring the bell.
// Public keyword search on the networks is not connected yet. All reads and writes go through
// social.listen_* (migration 880).

export default function ListeningPage() {
  return <AppShell><Listening /></AppShell>;
}

type Kind = 'brand' | 'keyword' | 'competitor';
type Tone = 'positive' | 'neutral' | 'negative';
type Monitor = {
  id: string; name: string; kind: Kind; terms: string[]; exclude: string[]; platforms: string[]; kinds: string[];
  alert: 'all' | 'negative' | 'off'; notify: string[]; is_active: boolean; last_scanned_at: string | null;
  created_by: string | null; created_by_name: string | null; total: number; new: number; week: number;
  negative_week: number; positive_week: number; last_match_at: string | null;
};
type Overview = {
  monitors: Monitor[];
  stats: { new: number; week: number; prev_week: number; negative_week: number; positive_week: number };
  daily: number[];
  sources: { accounts: { platform: string; handle: string; connected: boolean; last_sync_ok_at: string | null; last_error: string | null }[]; inbox_30d: number };
  people: { id: string; name: string; is_me: boolean }[]; can_edit: boolean; can_manage: boolean;
};
type Match = {
  id: string; monitor_id: string; monitor: string; term: string; tone: Tone; score: number; status: 'new' | 'reviewed' | 'dismissed';
  matched_at: string; reviewed_by: string | null; item_id: string; kind: string; author_name: string; body: string; link_url: string | null;
  received_at: string; inbox_status: string; platform: string | null; handle: string | null;
};

const KIND_NAME: Record<Kind, string> = { brand: 'Brand', keyword: 'Keyword', competitor: 'Competitor' };
const TONE: Record<Tone, { label: string; badge: string }> = {
  positive: { label: 'Positive', badge: 'active' }, neutral: { label: 'Neutral', badge: 'draft' }, negative: { label: 'Negative', badge: 'overdue' }
};
const MSG_KINDS: Record<string, string> = { comment: 'Comments', mention: 'Mentions', message: 'Messages', review: 'Reviews' };
const ALERTS = [{ value: 'all', label: 'Every new match' }, { value: 'negative', label: 'Negative only' }, { value: 'off', label: 'No alerts' }] as const;
const ago = (value?: string | null) => {
  if (!value) return 'never';
  const minutes = Math.round((Date.now() - new Date(value).getTime()) / 60000);
  if (minutes < 1) return 'just now';
  if (minutes < 60) return `${minutes} min ago`;
  if (minutes < 1440) return `${Math.round(minutes / 60)} h ago`;
  return new Date(value).toLocaleDateString();
};
const list = (text: string) => Array.from(new Set(text.split(/[,\n]/).map((t) => t.trim()).filter(Boolean)));

type ToneView = '' | Tone;
type StatusView = 'open' | 'new' | 'reviewed' | 'dismissed';

function Listening() {
  const router = useRouter();
  const [data, setData] = useState<Overview | null>(null);
  const [rows, setRows] = useState<Match[] | null>(null);
  const [error, setError] = useState('');
  const [monitor, setMonitor] = useState('');
  const [tone, setTone] = useState<ToneView>('');
  const [status, setStatus] = useState<StatusView>('open');
  const [q, setQ] = useState('');
  const [editing, setEditing] = useState<Monitor | 'new' | null>(null);
  const [logging, setLogging] = useState(false);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (router.isReady && typeof router.query.monitor === 'string') setMonitor(router.query.monitor);
  }, [router.isReady]);

  const loadOverview = useCallback(async () => {
    try { setData(await rpc<Overview>('social', 'listen_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  const loadRows = useCallback(async () => {
    try {
      const r = await rpc<{ rows: Match[] }>('social', 'listen_list', { p_filters: { monitor, tone, status, q, limit: 200 } });
      setRows(r.rows);
    } catch (err: any) { setError(err.message); }
  }, [monitor, tone, status, q]);
  useEffect(() => { loadOverview(); }, [loadOverview]);
  useEffect(() => { const t = window.setTimeout(loadRows, q ? 250 : 0); return () => window.clearTimeout(t); }, [loadRows, q]);
  const reload = async () => { await Promise.all([loadOverview(), loadRows()]); };

  const scan = () => run(async () => {
    try {
      const r = await rpc<{ found: number }>('social', 'listen_scan_now', { p_id: monitor || null });
      toast.success(r.found ? `${r.found} new ${r.found === 1 ? 'match' : 'matches'}` : 'Nothing new since the last check');
      await reload();
    } catch (ex: any) { toast.error('That didn’t work', { detail: ex.message }); }
  });
  const mark = (ids: string[], next: Match['status'], done: string) => run(async () => {
    try { await rpc('social', 'listen_mark', { p_ids: ids, p_status: next }); toast.success(done); await reload(); }
    catch (ex: any) { toast.error('That didn’t work', { detail: ex.message }); }
  });

  const head = (
    <div className={m.row} style={{ justifyContent: 'space-between' }}>
      <div>
        <h1 style={{ margin: 0 }}>Listening</h1>
        <p className="muted" style={{ margin: '4px 0 0' }}>Watch for your brand, products and competitors in comments and mentions, with a rough tone and alerts.</p>
      </div>
      <div className={m.row}>
        {data?.can_edit && data.monitors.length > 0 && <button className="ghost" onClick={scan} disabled={busy}>Check now</button>}
        {data?.can_edit && <button className="ghost" onClick={() => setLogging(true)}>Add a mention</button>}
        {data?.can_edit && <button className="primary" onClick={() => setEditing('new')}>New monitor</button>}
      </div>
    </div>
  );

  if (error && !data) return <div className="stack"><SocialNav />{head}<ErrorNotice title="Listening didn’t load" message={error} onRetry={reload} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><SocialNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={5} columns={4} /></div>;

  const s = data.stats;
  const connected = data.sources.accounts.filter((a) => a.connected);
  const change = s.prev_week ? Math.round(((s.week - s.prev_week) / s.prev_week) * 100) : null;
  const shownMonitor = data.monitors.find((x) => x.id === monitor);
  const newIds = (rows || []).filter((r) => r.status === 'new').map((r) => r.id);

  return (
    <div className="stack">
      <SocialNav />
      {head}

      <div className="card stack" style={{ gap: 8 }}>
        <strong>Where monitors listen</strong>
        <p className="muted small" style={{ margin: 0 }}>
          Comments on posts you publish from Get-ly to Facebook, Instagram and LinkedIn, and mentions of your X account (X Basic plan or higher),
          checked every 15 minutes, plus anything you add by hand. Searching the whole of a network for a keyword is not connected yet.
        </p>
        <div className={m.row}>
          {data.sources.accounts.length === 0
            ? <span className="small">No social accounts yet. <Link href="/dashboard/social/accounts">Connect an account</Link></span>
            : data.sources.accounts.map((a) => (
              <span key={`${a.platform}-${a.handle}`} className="small" style={{ display: 'inline-flex', gap: 6, alignItems: 'center' }}>
                <PlatformMark platform={a.platform} /> {a.handle}
                <span className={`badge ${a.connected ? (a.last_error ? 'pending' : 'active') : 'draft'}`}>{a.connected ? (a.last_error ? 'Needs attention' : `Synced ${ago(a.last_sync_ok_at)}`) : 'Not connected'}</span>
              </span>
            ))}
        </div>
        {data.sources.accounts.length > 0 && connected.length === 0 && <p className="small" style={{ margin: 0 }}>None of your accounts is connected, so only mentions added by hand are checked. <Link href="/dashboard/social/accounts">Connect one</Link>.</p>}
      </div>

      {data.monitors.length === 0 ? (
        <div className="card"><EmptyState icon="search" title="No monitors yet"
          line="Add your brand name, product names, a campaign hashtag or a competitor. Get-ly checks the last 30 days straight away, then every new comment and mention."
          action={data.can_edit ? { label: 'New monitor', onClick: () => setEditing('new') } : undefined} /></div>
      ) : (
        <>
          <div className="stats">
            <Stat label="Mentions this week" value={s.week.toLocaleString()} spark={data.daily} sparkLabel="Matches per day, last 14 days"
              note={change === null ? 'Nothing the week before' : `${change >= 0 ? 'Up' : 'Down'} ${Math.abs(change)}% on last week`} />
            <Stat label="Negative this week" value={s.negative_week.toLocaleString()} tone={s.negative_week ? 'warn' : undefined} note={`${s.positive_week.toLocaleString()} positive`} />
            <Stat label="Waiting for review" value={s.new.toLocaleString()} note={s.new ? 'Mark them reviewed or dismiss them' : 'All caught up'} />
          </div>

          <div className="card table-wrap">
            <table>
              <caption className="sr-only">Monitors</caption>
              <thead><tr><th scope="col">Monitor</th><th scope="col" className="num">New</th><th scope="col" className={`num ${m.hideSm}`}>This week</th><th scope="col" className={m.hideSm}>Alerts</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {data.monitors.map((x) => (
                  <tr key={x.id} aria-selected={monitor === x.id}>
                    <td className="wrap">
                      <button type="button" className="link" onClick={() => setMonitor(monitor === x.id ? '' : x.id)}><strong>{x.name}</strong></button>
                      {!x.is_active && <span className="badge draft" style={{ marginLeft: 6 }}>Paused</span>}
                      <div className="muted small">{KIND_NAME[x.kind]} · {x.terms.join(', ')}{x.exclude.length ? ` · not ${x.exclude.join(', ')}` : ''}</div>
                    </td>
                    <td className="num">{x.new.toLocaleString()}</td>
                    <td className={`num ${m.hideSm}`}>{x.week.toLocaleString()}{x.negative_week ? <span className="muted small"> ({x.negative_week} negative)</span> : null}</td>
                    <td className={`${m.hideSm} small`}>{ALERTS.find((a) => a.value === x.alert)?.label}</td>
                    <td className="row-actions">
                      <button className="small ghost" onClick={() => setMonitor(monitor === x.id ? '' : x.id)}>{monitor === x.id ? 'Show all' : 'Show'}</button>
                      {data.can_edit && <button className="small" onClick={() => setEditing(x)} aria-label={`Edit ${x.name}`}>Edit</button>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className={m.toolbar}>
            <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search what people wrote" aria-label="Search mentions" />
            <Segmented label="Tone" value={tone} onChange={setTone}
              options={[{ value: '', label: 'Any tone' }, { value: 'negative', label: 'Negative' }, { value: 'neutral', label: 'Neutral' }, { value: 'positive', label: 'Positive' }]} />
            <Segmented label="Review status" value={status} onChange={setStatus}
              options={[{ value: 'open', label: 'Open' }, { value: 'new', label: 'New' }, { value: 'reviewed', label: 'Reviewed' }, { value: 'dismissed', label: 'Dismissed' }]} />
          </div>
          {shownMonitor && <p className="small" style={{ margin: 0 }}>Showing <strong>{shownMonitor.name}</strong>. <button type="button" className="link" onClick={() => setMonitor('')}>Show every monitor</button></p>}
          {rows === null ? <SkeletonTable rows={4} columns={3} /> : rows.length === 0 ? (
            <div className="card"><EmptyState compact icon="inbox" title="No mentions match" line="Nothing fits these filters yet. New comments and mentions are checked every 10 minutes." /></div>
          ) : (
            <>
              {data.can_edit && newIds.length > 1 && (
                <div className={m.row}><button className="small ghost" disabled={busy} onClick={() => mark(newIds, 'reviewed', `${newIds.length} marked reviewed`)}>Mark all {newIds.length} shown as reviewed</button></div>
              )}
              <div className="card table-wrap">
                <table>
                  <caption className="sr-only">Mentions</caption>
                  <thead><tr><th scope="col">What they said</th><th scope="col">Tone</th><th scope="col" className={m.hideSm}>Monitor</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {rows.map((r) => (
                      <tr key={r.id} style={r.status === 'dismissed' ? { opacity: 0.6 } : undefined}>
                        <td className="wrap">
                          <div className="small" style={{ display: 'flex', gap: 6, alignItems: 'center', flexWrap: 'wrap' }}>
                            {r.platform && <PlatformMark platform={r.platform} />}
                            <strong>{r.author_name}</strong>
                            <span className="muted">{MSG_KINDS[r.kind]?.replace(/s$/, '') || r.kind}{r.handle ? ` on ${r.handle}` : ''} · {ago(r.received_at)}</span>
                            {r.status === 'new' && <span className="badge pending">New</span>}
                          </div>
                          <div style={{ marginTop: 4, whiteSpace: 'pre-wrap' }}>{r.body}</div>
                          <div className="muted small" style={{ marginTop: 4 }}>Matched “{r.term}”{r.reviewed_by ? ` · ${r.status} by ${r.reviewed_by}` : ''}</div>
                        </td>
                        <td><span className={`badge ${TONE[r.tone].badge}`}>{TONE[r.tone].label}</span></td>
                        <td className={`${m.hideSm} small`}>{r.monitor}</td>
                        <td className="row-actions">
                          {r.link_url && <a className="button small ghost" href={r.link_url} target="_blank" rel="noopener noreferrer" aria-label="Open on the network"><Icon name="external" size={14} /></a>}
                          <Link className="button small ghost" href="/dashboard/social/inbox">Reply</Link>
                          {data.can_edit && r.status !== 'reviewed' && <button className="small" disabled={busy} onClick={() => mark([r.id], 'reviewed', 'Marked reviewed')}>Reviewed</button>}
                          {data.can_edit && r.status !== 'dismissed' && <button className="small ghost" disabled={busy} onClick={() => mark([r.id], 'dismissed', 'Dismissed')}>Dismiss</button>}
                          {data.can_edit && r.status === 'dismissed' && <button className="small ghost" disabled={busy} onClick={() => mark([r.id], 'new', 'Back in the list')}>Undo</button>}
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </>
          )}
        </>
      )}
      <p className={m.hint}>Tone comes from a short list of positive and negative words, so treat it as a guide. Replies happen in the inbox, where the message lives.</p>

      {editing && <MonitorForm initial={editing === 'new' ? null : editing} people={data.people} canDelete={editing !== 'new' && (data.can_manage || editing.created_by === data.people.find((p) => p.is_me)?.id)}
        onClose={() => setEditing(null)} onSaved={() => { setEditing(null); reload(); }} />}
      {logging && <LogMention onClose={() => setLogging(false)} onSaved={() => { setLogging(false); scan(); }} />}
    </div>
  );
}

// ------------------------------------------------------------------ create and edit a monitor
function MonitorForm({ initial, people, canDelete, onClose, onSaved }: {
  initial: Monitor | null; people: Overview['people']; canDelete: boolean; onClose: () => void; onSaved: () => void;
}) {
  const [f, setF] = useState({
    name: initial?.name || '', kind: (initial?.kind || 'brand') as Kind, terms: (initial?.terms || []).join(', '), exclude: (initial?.exclude || []).join(', '),
    platforms: initial?.platforms || [] as string[], kinds: initial?.kinds || [] as string[], alert: initial?.alert || 'all',
    notify: initial?.notify || [] as string[], is_active: initial ? initial.is_active : true
  });
  const [err, setErr] = useState('');
  const { busy, run } = useSubmit();
  const toggle = (key: 'platforms' | 'kinds' | 'notify', value: string) =>
    setF({ ...f, [key]: f[key].includes(value) ? f[key].filter((x) => x !== value) : [...f[key], value] });

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setErr('');
      try {
        const r = await rpc<Monitor>('social', 'listen_save', { p_id: initial?.id || null, p_data: { ...f, terms: list(f.terms), exclude: list(f.exclude) } });
        toast.success(initial ? 'Monitor saved' : 'Monitor added', { detail: `${r.total} ${r.total === 1 ? 'match' : 'matches'} in the last 30 days` });
        onSaved();
      } catch (ex: any) { setErr(ex.message); }
    });
  };
  const remove = () => run(async () => {
    if (!initial || !(await confirmDialog(`Delete the monitor “${initial.name}”? Its matches go too. The messages stay in the inbox.`))) return;
    try { await rpc('social', 'listen_delete', { p_id: initial.id }); toast.success('Monitor deleted'); onSaved(); }
    catch (ex: any) { toast.error('Couldn’t delete', { detail: ex.message }); }
  });

  return (
    <Drawer open title={initial ? 'Edit monitor' : 'New monitor'} subtitle="Matches whole words, in any letter case, in the message and the author’s name." onClose={onClose} width={560}
      footer={<div className={m.row} style={{ width: '100%', justifyContent: 'space-between' }}>
        <span>{canDelete && <button type="button" className="ghost danger" onClick={remove} disabled={busy}>Delete</button>}</span>
        <span className={m.row}><button type="button" className="ghost" onClick={onClose}>Cancel</button><button className="primary" form="monitor-form" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button></span>
      </div>}>
      <form id="monitor-form" onSubmit={save} className={`stack ${m.fields}`}>
        <label>Name<input required maxLength={80} value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} placeholder="For example, Our brand" /></label>
        <div>
          <span className="small">What it watches</span>
          <Segmented label="Monitor type" value={f.kind} onChange={(v) => setF({ ...f, kind: v })}
            options={[{ value: 'brand', label: 'Brand' }, { value: 'keyword', label: 'Keyword' }, { value: 'competitor', label: 'Competitor' }]} />
        </div>
        <label>Words and phrases to listen for<textarea required rows={2} value={f.terms} onChange={(e) => setF({ ...f, terms: e.target.value })} placeholder="Separate with commas. For example, Acme, Acme Pro, #acmewidgets" />
          <span className={m.hint}>Up to 20, each 2 to 60 characters.</span></label>
        <label>Leave out messages that contain<input value={f.exclude} onChange={(e) => setF({ ...f, exclude: e.target.value })} placeholder="Optional. For example, acme corp, road runner" /></label>
        <fieldset className={m.fields}>
          <legend className="small">Networks</legend>
          <div className={m.chips}>
            {Object.entries(PLATFORMS).map(([id, p]) => <button type="button" key={id} aria-pressed={f.platforms.includes(id)} onClick={() => toggle('platforms', id)}>{p.name}</button>)}
          </div>
          <span className={m.hint}>{f.platforms.length ? 'Only these networks.' : 'All networks, and mentions added by hand.'}</span>
        </fieldset>
        <fieldset className={m.fields}>
          <legend className="small">Message types</legend>
          <div className={m.chips}>
            {Object.entries(MSG_KINDS).map(([id, name]) => <button type="button" key={id} aria-pressed={f.kinds.includes(id)} onClick={() => toggle('kinds', id)}>{name}</button>)}
          </div>
          <span className={m.hint}>{f.kinds.length ? 'Only these types.' : 'Every type.'}</span>
        </fieldset>
        <label>Alerts in the bell<select value={f.alert} onChange={(e) => setF({ ...f, alert: e.target.value as Monitor['alert'] })}>
          {ALERTS.map((a) => <option key={a.value} value={a.value}>{a.label}</option>)}
        </select></label>
        {f.alert !== 'off' && (
          <fieldset className={m.fields}>
            <legend className="small">Who gets the alert</legend>
            <div className={m.chips}>
              {people.map((p) => <button type="button" key={p.id} aria-pressed={f.notify.includes(p.id)} onClick={() => toggle('notify', p.id)}>{p.name}{p.is_me ? ' (you)' : ''}</button>)}
            </div>
            <span className={m.hint}>{f.notify.length ? `${f.notify.length} chosen.` : 'Nobody chosen: the person who set it up gets them.'} You are not alerted about checks you run yourself.</span>
          </fieldset>
        )}
        <label className={m.check}><input type="checkbox" checked={f.is_active} onChange={(e) => setF({ ...f, is_active: e.target.checked })} /> Listening (untick to pause)</label>
        {err && <p className="error" role="alert">{err}</p>}
      </form>
    </Drawer>
  );
}

// ------------------------------------------------------------------ a mention found somewhere else
function LogMention({ onClose, onSaved }: { onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ author_name: '', body: '', link_url: '', kind: 'mention' });
  const [err, setErr] = useState('');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setErr('');
      try { await rpc('social', 'save_inbox_item', { p_item: null, p_data: f }); toast.success('Added to the inbox'); onSaved(); }
      catch (ex: any) { setErr(ex.message); }
    });
  };
  return (
    <Modal title="Add a mention" onClose={onClose}>
      <form onSubmit={save} className="stack">
        <p className="muted small" style={{ margin: 0 }}>Found a post about you somewhere Get-ly doesn’t read, like a forum or a review site? Add it here. It goes into the inbox and your monitors check it.</p>
        <label>Who wrote it<input required maxLength={120} value={f.author_name} onChange={(e) => setF({ ...f, author_name: e.target.value })} /></label>
        <label>What they wrote<textarea required rows={4} maxLength={4000} value={f.body} onChange={(e) => setF({ ...f, body: e.target.value })} /></label>
        <label>Link<input type="url" value={f.link_url} onChange={(e) => setF({ ...f, link_url: e.target.value })} placeholder="https://" /></label>
        <label>Type<select value={f.kind} onChange={(e) => setF({ ...f, kind: e.target.value })}>
          <option value="mention">Mention</option><option value="review">Review</option><option value="comment">Comment</option>
        </select></label>
        {err && <p className="error" role="alert">{err}</p>}
        <div className={m.row} style={{ justifyContent: 'flex-end' }}>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Adding…' : 'Add'}</button>
        </div>
      </form>
    </Modal>
  );
}
