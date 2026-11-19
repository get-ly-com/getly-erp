import { FormEvent, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import ManufacturingNav from '@/components/ManufacturingNav';
import { Attention, WEEKDAYS, minutes, qty, text, withCount } from '@/components/MfgKit';
import Segmented from '@/components/ui/Segmented';
import { CompareBars } from '@/components/ui/DataViz';
import { SkeletonStats } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rows, rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/manufacturing.module.css';

export default function ManufacturingWorkCentres() {
  return <AppShell><WorkCentresApp /></AppShell>;
}

function WorkCentresApp() {
  const canEdit = useAccount()?.canEdit;
  const [centres, setCentres] = useState<any[] | null>(null);
  const [steps, setSteps] = useState<any[]>([]);
  const [equipment, setEquipment] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [show, setShow] = useState<'active' | 'all'>('active');
  const showAll = show === 'all';

  const load = async () => {
    try {
      const [c, open, e] = await Promise.all([
        rows('mfg', 'work_centres', (q) => q.order('name')),
        rows('mfg', 'orders', (q) => q.in('status', ['confirmed', 'in_progress'])),
        rows('mfg', 'equipment')
      ]);
      setCentres(c);
      setEquipment(e);
      setSteps(open.length ? await rows('mfg', 'work_orders', (q) => q.in('order_id', open.map((o) => o.id)).neq('status', 'done')) : []);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const shown = (centres || []).filter((c) => showAll || c.active);
  const hidden = (centres || []).length - (centres || []).filter((c) => c.active).length;
  const load_ = (c: any) => {
    const days: number[] = (c.working_days || []).map(Number);
    const weekMinutes = Number(c.capacity_hours) * 60 * days.length;
    const booked = steps.filter((w) => w.work_centre_id === c.id)
      .reduce((sum, w) => sum + Math.max(0, Number(w.planned_minutes) - Number(w.charged_minutes)), 0);
    return { days, weekMinutes, booked, pct: weekMinutes > 0 ? Math.round((booked / weekMinutes) * 100) : 0 };
  };
  const activeCentres = (centres || []).filter((c) => c.active);
  const over = activeCentres.filter((c) => load_(c).pct > 100);

  return (
    <div className={`stack ${s.page}`}>
      <ManufacturingNav />
      <div className="page-head">
        <div>
          <h1>Work centres</h1>
          <p className="muted">The benches, machines and teams where work happens. Their hours set how much you can make, and their rates set the labour cost.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> New work centre</button>}
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />
      <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'work centre' : 'work centres'} shown</p>

      {!centres ? (error ? null : <SkeletonStats count={3} />) : centres.length === 0 ? (
        <div className="card">
          <EmptyState icon="company" title="No work centres yet" line="Add one for each place work is done, like an assembly bench or a packing line. Give it its hours and what an hour there costs."
            action={canEdit ? { label: 'New work centre', onClick: () => setEditing({}) } : undefined} />
        </div>
      ) : (
        <>
          <Attention tone="danger" title="Over capacity this week"
            calm={activeCentres.length ? 'Every work centre has room for the work booked on it.' : undefined}
            items={over.map((c) => ({
              key: c.id, tag: `${load_(c).pct}% booked`,
              text: <>{c.name}: {minutes(load_(c).booked)} booked against {minutes(load_(c).weekMinutes)} of hours. Move steps or add hours.</>,
              onClick: canEdit ? () => setEditing(c) : undefined, action: 'Edit hours'
            }))} />
          {activeCentres.length > 0 && (
            <section className="card" aria-label="Booked work against one week of hours">
              <div className={s.sectionHead}><div><h2>Load this week</h2><p className="muted">Open work booked on each centre, as a share of one week of its hours.</p></div></div>
              <CompareBars rows={activeCentres.map((c) => {
                const { pct } = load_(c);
                return { label: `${c.name}${pct > 100 ? ' · over' : ''}`, pct: Math.min(pct, 100), tone: pct > 100 ? 'danger' as const : pct > 80 ? 'warn' as const : 'good' as const };
              })} note="Bars stop at 100%. A centre marked over has more work booked than hours." />
            </section>
          )}
          {hidden > 0 && (
            <div className={s.toolbar}>
              <Segmented label="Show work centres" value={show} onChange={setShow} options={[
                { value: 'active', label: withCount('In use', activeCentres.length) },
                { value: 'all', label: withCount('All', centres.length) }
              ]} />
            </div>
          )}
          <div className={s.grid}>
            {shown.map((c) => {
              const { days, booked, pct } = load_(c);
              const machines = equipment.filter((e) => e.work_centre_id === c.id && e.status === 'active');
              const running = steps.filter((w) => w.work_centre_id === c.id && w.status === 'running').length;
              return (
                <article key={c.id} className={`card ${s.centre} ${c.active ? '' : s.inactive}`}>
                  <div className={s.cardTop}>
                    <h3>{c.name}</h3>
                    {running > 0 ? <span className={s.live}>{running} running</span> : !c.active ? <span className="badge inactive">Not in use</span> : null}
                  </div>
                  <div className={s.centreFacts}>
                    <div><span>An hour costs</span><strong>{money(c.hourly_cost)}</strong></div>
                    <div><span>Hours a day</span><strong>{qty(c.capacity_hours)}</strong></div>
                    <div><span>Efficiency</span><strong>{qty(c.efficiency)}%</strong></div>
                  </div>
                  <div className={s.dayDots} aria-label={`Works ${days.map((d) => WEEKDAYS[d - 1]).join(', ') || 'no days'}`}>
                    {WEEKDAYS.map((d, n) => <span key={d} className={days.includes(n + 1) ? s.on : ''} aria-hidden="true">{d[0]}</span>)}
                  </div>
                  <div className={s.meter}>
                    <div className={`${s.meterBar} ${pct > 100 ? s.short : pct > 80 ? s.warn : s.ok}`} role="meter" aria-label="Booked work against one week of hours"
                      aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.min(pct, 100)}>
                      <span style={{ width: `${Math.min(pct, 100)}%` }} />
                    </div>
                    <span className={s.meterText}><span>{minutes(booked)} booked</span><span>{pct > 100 ? `Over · ${pct}%` : `${pct}% of a week`}</span></span>
                  </div>
                  {machines.length > 0 && <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>{machines.map((m) => m.name).join(', ')}</span>}
                  {c.note && <span className="muted" style={{ fontSize: 'var(--text-sm)' }}>{c.note}</span>}
                  {canEdit && (
                    <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
                      <button type="button" aria-label={`Edit ${c.name}`} onClick={() => setEditing(c)}>Edit</button>
                    </div>
                  )}
                </article>
              );
            })}
          </div>
        </>
      )}

      {editing && <WorkCentreForm centre={editing.id ? editing : undefined} onClose={() => setEditing(null)} onSaved={load} />}
    </div>
  );
}

function WorkCentreForm({ centre, onClose, onSaved }: { centre?: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: text(centre?.name),
    hourly_cost: text(centre?.hourly_cost ?? 0),
    capacity_hours: text(centre?.capacity_hours ?? 8),
    efficiency: text(centre?.efficiency ?? 100),
    note: text(centre?.note),
    active: centre ? !!centre.active : true
  });
  const [days, setDays] = useState<number[]>((centre?.working_days || [1, 2, 3, 4, 5]).map(Number));
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('mfg', 'save_work_centre', {
          p_id: centre?.id || null,
          p_data: {
            name: form.name, hourly_cost: String(Number(form.hourly_cost) || 0), capacity_hours: String(Number(form.capacity_hours) || 0),
            efficiency: String(Number(form.efficiency) || 100), note: form.note || null, working_days: days, ...(centre ? { active: form.active } : {})
          }
        });
        toast.success(centre ? 'Work centre saved' : 'Work centre added', { detail: form.name });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={centre ? 'Edit work centre' : 'New work centre'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={80} placeholder="e.g. Assembly bench" value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>An hour costs<input type="number" min="0" step="0.01" inputMode="decimal" value={form.hourly_cost} onChange={(e) => set('hourly_cost', e.target.value)} /></label>
          <label>Hours a day<input type="number" min="0" max="24" step="0.25" inputMode="decimal" value={form.capacity_hours} onChange={(e) => set('capacity_hours', e.target.value)} /></label>
          <label>Efficiency %<input type="number" min="1" max="300" step="1" inputMode="numeric" value={form.efficiency} onChange={(e) => set('efficiency', e.target.value)} /></label>
          <fieldset className={s.fieldset}>
            <legend>Working days</legend>
            <div className={s.days}>
              {WEEKDAYS.map((d, n) => (
                <button key={d} type="button" className={s.day} aria-label={d} aria-pressed={days.includes(n + 1)}
                  onClick={() => setDays((all) => (all.includes(n + 1) ? all.filter((x) => x !== n + 1) : [...all, n + 1].sort()))}>{d}</button>
              ))}
            </div>
          </fieldset>
          <label style={{ gridColumn: '1 / -1' }}>Note<textarea rows={2} maxLength={1000} value={form.note} onChange={(e) => set('note', e.target.value)} /></label>
          {centre && (
            <label className={s.check} style={{ gridColumn: '1 / -1' }}>
              <input type="checkbox" checked={form.active} onChange={(e) => set('active', e.target.checked)} /> In use (new steps can be planned here)
            </label>
          )}
        </div>
        <p className="muted">Efficiency above 100% means work here goes faster than planned; below 100% means slower.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} aria-busy={busy || undefined} className="primary">{busy ? 'Saving…' : centre ? 'Save' : 'Add work centre'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
