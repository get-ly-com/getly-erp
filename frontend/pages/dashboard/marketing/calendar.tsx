import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Marketing calendar (8611). Everything going out on one timeline: campaigns, journeys, social, blog, events, pages.
// Flags same-day sends that may reach the same people, and shows blackout days (warned, never blocked).

export default function CalendarPage() {
  return <AppShell><CalendarApp /></AppShell>;
}

type Item = {
  kind: string; id: string; title: string; channel: string; when: string; day: string; status: string;
  audience_size: number | null; link: string; customer_facing: boolean; clash: boolean; clash_reason: string | null; blackout_reason: string | null;
};
type Blackout = { id: string; starts_on: string; ends_on: string; reason: string };
type Meta = { blackouts: Blackout[]; time_zone: string; can_manage: boolean };
type View = 'month' | 'week' | 'list';
type Draft = { starts_on: string; ends_on: string; reason: string };

const CHANNEL: Record<string, string> = {
  email: 'Email', sms: 'SMS', whatsapp: 'WhatsApp', mms: 'MMS', push: 'Push', journey: 'Journey',
  social: 'Social', blog: 'Blog', event: 'Event', page: 'Landing page'
};
const DAY_NAMES = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

const iso = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const addDays = (d: Date, n: number) => new Date(d.getFullYear(), d.getMonth(), d.getDate() + n);
const mondayOf = (d: Date) => addDays(d, -((d.getDay() + 6) % 7));
const parseDay = (s: string) => { const [y, mo, da] = s.split('-').map(Number); return new Date(y, mo - 1, da); };

function range(view: View, anchor: Date) {
  if (view === 'week') { const from = mondayOf(anchor); return { from, to: addDays(from, 6) }; }
  const first = new Date(anchor.getFullYear(), anchor.getMonth(), 1);
  const last = new Date(anchor.getFullYear(), anchor.getMonth() + 1, 0);
  if (view === 'list') return { from: first, to: last };
  return { from: mondayOf(first), to: addDays(mondayOf(last), 6) };
}

function CalendarApp() {
  const [view, setView] = useState<View>('month');
  const [anchor, setAnchor] = useState(() => new Date());
  const [items, setItems] = useState<Item[] | null>(null);
  const [meta, setMeta] = useState<Meta | null>(null);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const [hidden, setHidden] = useState<string[]>([]);
  const { busy, run } = useSubmit();

  // Phones get the list: a month grid does not fit.
  useEffect(() => {
    if (typeof window !== 'undefined' && window.matchMedia('(max-width: 640px)').matches) setView('list');
  }, []);

  const { from, to } = range(view, anchor);
  const fromIso = iso(from);
  const toIso = iso(to);

  const load = useCallback(async () => {
    try {
      const params = { p_from: fromIso, p_to: toIso };
      const [rows, info] = await Promise.all([rpc<Item[]>('marketing', 'calendar', params), rpc<Meta>('marketing', 'blackout_list', params)]);
      setItems(rows ?? []); setMeta(info); setError('');
    } catch (err: any) { setError(err.message); }
  }, [fromIso, toIso]);
  useEffect(() => { load(); }, [load]);

  const shown = useMemo(() => (items ?? []).filter((i) => !hidden.includes(i.channel)), [items, hidden]);
  const byDay = useMemo(() => {
    const map: Record<string, Item[]> = {};
    shown.forEach((i) => { (map[i.day] ??= []).push(i); });
    return map;
  }, [shown]);
  const blackoutOn = (day: string) => meta?.blackouts.filter((b) => b.starts_on <= day && b.ends_on >= day) ?? [];
  const channels = useMemo(() => Array.from(new Set((items ?? []).map((i) => i.channel))), [items]);

  const move = (step: number) => setAnchor(view === 'week' ? addDays(anchor, 7 * step) : new Date(anchor.getFullYear(), anchor.getMonth() + step, 1));
  const label = view === 'week'
    ? `${from.toLocaleDateString(undefined, { day: 'numeric', month: 'short' })} to ${to.toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' })}`
    : anchor.toLocaleDateString(undefined, { month: 'long', year: 'numeric' });

  const save = (e: FormEvent) => {
    e.preventDefault();
    if (!draft) return;
    run(async () => {
      try { await rpc('marketing', 'blackout_save', { p_data: draft }); toast.success('Blackout added'); setDraft(null); await load(); }
      catch (err: any) { toast.error('Couldn’t add the blackout', { detail: err.message }); }
    });
  };
  const remove = async (b: Blackout) => {
    if (!(await confirmDialog(`Remove the blackout "${b.reason}"? Nothing already planned changes.`, { confirmLabel: 'Remove blackout' }))) return;
    run(async () => {
      try { await rpc('marketing', 'blackout_delete', { p_id: b.id }); toast.success('Blackout removed'); await load(); }
      catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
    });
  };

  const head = (
    <PageHead title="Marketing calendar" line="Everything going out, in one place. Spot two sends to the same people on the same day before they go.">
      {meta?.can_manage && <button onClick={() => setDraft({ starts_on: fromIso < iso(new Date()) ? iso(new Date()) : fromIso, ends_on: '', reason: '' })}>Add blackout</button>}
    </PageHead>
  );

  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="The calendar didn’t load" message={error} onRetry={load} /></div>;
  if (!items || !meta) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={5} columns={4} /></div>;

  const clashes = items.filter((i) => i.clash);
  const onBlackout = items.filter((i) => i.blackout_reason && i.customer_facing);
  const sends = items.filter((i) => i.customer_facing).length;

  const chip = (i: Item) => (
    <Link key={`${i.kind}-${i.id}`} href={i.link} className={`${m.calItem} ${m[`ch_${i.channel}`] ?? ''} ${i.clash ? m.calClash : ''}`}
      title={[CHANNEL[i.channel] ?? i.channel, i.title, i.clash_reason, i.blackout_reason ? `Blackout: ${i.blackout_reason}` : ''].filter(Boolean).join(' · ')}>
      {i.clash && <span aria-label="Clash">! </span>}{i.title}
    </Link>
  );

  const days: Date[] = [];
  for (let d = from; d <= to; d = addDays(d, 1)) days.push(d);
  const thisMonth = anchor.getMonth();
  const today = iso(new Date());

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      <div className="stats">
        <Stat label="Sends" value={sends.toString()} note={`${items.length} item${items.length === 1 ? '' : 's'} in view`} />
        <Stat label="Clashes" value={clashes.length.toString()} tone={clashes.length ? 'warn' : 'good'} note="Same day, maybe same people" />
        <Stat label="On blackout days" value={onBlackout.length.toString()} tone={onBlackout.length ? 'warn' : undefined} note="Warned, not blocked" />
      </div>

      {(clashes.length > 0 || onBlackout.length > 0) && (
        <section className="card" aria-labelledby="cal-warn">
          <h3 id="cal-warn" className={m.title}>Check these</h3>
          <ul className={m.attention}>
            {clashes.map((i) => <li key={`c-${i.kind}-${i.id}`}><span><strong>{i.title}</strong> ({dayLabel(i.day)}): {i.clash_reason}</span><Link className="button ghost" href={i.link}>Open<span className="sr-only">: {i.title}</span></Link></li>)}
            {onBlackout.map((i) => <li key={`b-${i.kind}-${i.id}`}><span><strong>{i.title}</strong> goes out on a blackout day ({dayLabel(i.day)}: {i.blackout_reason})</span><Link className="button ghost" href={i.link}>Open<span className="sr-only">: {i.title}</span></Link></li>)}
          </ul>
        </section>
      )}

      <section className="card">
        <div className={m.toolbar}>
          <button className="ghost" onClick={() => move(-1)} aria-label="Previous">‹</button>
          <strong className={m.calLabel}>{label}</strong>
          <button className="ghost" onClick={() => move(1)} aria-label="Next">›</button>
          <button className="ghost" onClick={() => setAnchor(new Date())}>Today</button>
          <span className={m.calViews} role="group" aria-label="View">
            {(['month', 'week', 'list'] as View[]).map((v) => (
              <button key={v} className={view === v ? '' : 'ghost'} aria-pressed={view === v} onClick={() => setView(v)}>{v[0].toUpperCase() + v.slice(1)}</button>
            ))}
          </span>
        </div>
        {channels.length > 0 && (
          <div className={m.calLegend} role="group" aria-label="Show channels">
            {channels.map((c) => (
              <label key={c} className={`${m.calItem} ${m[`ch_${c}`] ?? ''}`}>
                <input type="checkbox" checked={!hidden.includes(c)} onChange={() => setHidden(hidden.includes(c) ? hidden.filter((h) => h !== c) : [...hidden, c])} /> {CHANNEL[c] ?? c}
              </label>
            ))}
          </div>
        )}
        <p className="muted small">Times in {meta.time_zone}.</p>

        {view === 'list' ? (
          shown.length === 0 && meta.blackouts.length === 0 ? (
            <EmptyState compact icon="calendar" title="Nothing planned" line="Schedule a campaign, post or event and it shows up here." />
          ) : (
            <ul className={m.calList}>
              {days.filter((d) => byDay[iso(d)] || blackoutOn(iso(d)).length).map((d) => {
                const k = iso(d);
                return (
                  <li key={k}>
                    <strong>{dayLabel(k)}</strong>
                    {blackoutOn(k).map((b) => <div key={b.id} className={m.calBlackoutNote}>Blackout: {b.reason}</div>)}
                    {(byDay[k] ?? []).map((i) => (
                      <div key={`${i.kind}-${i.id}`} className={m.calRow}>
                        {chip(i)}
                        <span className="muted small">{CHANNEL[i.channel] ?? i.channel} · {timeText(i.when, meta.time_zone)} · {i.status}{i.audience_size ? ` · ${i.audience_size.toLocaleString()} people` : ''}</span>
                        {i.clash && <span className="small">{i.clash_reason}</span>}
                      </div>
                    ))}
                  </li>
                );
              })}
            </ul>
          )
        ) : (
          <div className={m.calGrid} role="grid" aria-label={label}>
            {DAY_NAMES.map((n) => <div key={n} className={m.calHead} role="columnheader">{n}</div>)}
            {days.map((d) => {
              const k = iso(d);
              const bo = blackoutOn(k);
              return (
                <div key={k} role="gridcell" className={`${m.calDay} ${view === 'week' ? m.calWeek : ''} ${view === 'month' && d.getMonth() !== thisMonth ? m.calOut : ''} ${bo.length ? m.calBlackout : ''} ${k === today ? m.calToday : ''}`}>
                  <span className={m.calNum}>{d.getDate()}</span>
                  {bo.map((b) => <div key={b.id} className={m.calBlackoutNote} title={b.reason}>{b.reason}</div>)}
                  {(byDay[k] ?? []).map(chip)}
                </div>
              );
            })}
          </div>
        )}
      </section>

      <section className="card">
        <h3 className={m.title}>Blackout days <span className="muted small">Sends on these days get a warning. Nothing is blocked.</span></h3>
        {meta.blackouts.length === 0 ? (
          <EmptyState compact icon="calendar" title="No blackout days in view" line={meta.can_manage ? 'Add one for holidays or quiet periods.' : 'A manager can add holidays or quiet periods.'} />
        ) : (
          <ul className={m.attention}>
            {meta.blackouts.map((b) => (
              <li key={b.id}>
                <span><strong>{b.reason}</strong> · {b.starts_on === b.ends_on ? dayLabel(b.starts_on) : `${dayLabel(b.starts_on)} to ${dayLabel(b.ends_on)}`}</span>
                {meta.can_manage && <button className="ghost" disabled={busy} onClick={() => remove(b)}>Remove<span className="sr-only">: {b.reason}</span></button>}
              </li>
            ))}
          </ul>
        )}
      </section>

      {draft && (
        <Modal title="Add blackout" onClose={() => setDraft(null)}>
          <form onSubmit={save} className={m.fields}>
            <label>From<input required type="date" value={draft.starts_on} onChange={(e) => setDraft({ ...draft, starts_on: e.target.value })} /></label>
            <label>To (leave empty for one day)<input type="date" value={draft.ends_on} min={draft.starts_on} onChange={(e) => setDraft({ ...draft, ends_on: e.target.value })} /></label>
            <label>Reason<input required maxLength={200} value={draft.reason} placeholder="Public holiday" onChange={(e) => setDraft({ ...draft, reason: e.target.value })} /></label>
            <div className="form-actions">
              <button type="button" className="ghost" onClick={() => setDraft(null)}>Cancel</button>
              <button disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Add blackout'}</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}

function dayLabel(day: string) {
  return parseDay(day).toLocaleDateString(undefined, { weekday: 'short', day: 'numeric', month: 'short' });
}
function timeText(when: string, tz: string) {
  try { return new Date(when).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit', timeZone: tz }); }
  catch { return new Date(when).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' }); }
}
