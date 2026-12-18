import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import pa from '@/styles/putaway.module.css';
import Modal from '@/components/Modal';
import { call, ops, qty, useProcure } from '@/components/OpsKit';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import ScanBar, { ScannedItem } from '@/components/ScanBar';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Putaway() {
  return <AppShell><PutawayApp /></AppShell>;
}

type Tab = 'tasks' | 'done' | 'rules' | 'setup';

const RULES: Record<string, { label: string; line: string }> = {
  consolidate: { label: 'Same item first', line: 'Put it with the same item already in a bin, so stock stays together.' },
  fixed_bin: { label: 'Fixed or home bin', line: "The item's fixed bin, else its home bin at this warehouse." },
  category_zone: { label: 'Zone by category', line: 'Items in a category go to bins in one zone.' },
  velocity: { label: 'Fast near dispatch, slow up high', line: 'Fast movers go to the bins nearest dispatch, slow movers to high or far bins. Based on 90 days of stock out.' },
  any_bin: { label: 'Any bin with room', line: 'Otherwise the emptiest bin that has room.' },
  capacity: { label: 'Check: respect capacity', line: 'Never suggest a bin without room, by quantity or by volume when sizes are set.' },
  segregation: { label: 'Check: hazard and temperature', line: 'Hazardous items only into hazard bins, and chilled or frozen only into matching bins.' }
};
const CHECKS = ['capacity', 'segregation'];

const minutes = (m: number | null | undefined) => {
  if (m === null || m === undefined) return '';
  const n = Number(m);
  if (n < 60) return `${Math.round(n)} min`;
  if (n < 60 * 48) return `${(n / 60).toFixed(1).replace(/\.0$/, '')} h`;
  return `${Math.round(n / 1440)} days`;
};

function Speed({ speed, units }: { speed?: string; units?: number }) {
  if (!speed) return null;
  const label = speed === 'fast' ? 'Fast mover' : speed === 'medium' ? 'Steady' : 'Slow mover';
  return <span className={`${pa.speed} ${speed === 'fast' ? pa.fast : speed === 'slow' ? pa.slow : ''}`} title={`${qty(units)} out in the last 90 days`}>{label}</span>;
}

function PutawayApp() {
  const router = useRouter();
  const [location, setLocation] = useState<string>('');
  const { data, error, reload } = useProcure<any>('putaway_board', { p_location: location || null });
  const [tab, setTab] = useState<Tab>('tasks');
  const [search, setSearch] = useState('');
  const [choosing, setChoosing] = useState<any>(null);
  const [skipping, setSkipping] = useState<any>(null);
  const floor = router.query.view === 'floor';
  const [index, setIndex] = useState(0);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (data?.location && !location) setLocation(data.location);
  }, [data, location]);

  const tasks: any[] = (data?.tasks || []).filter((t: any) => t.location_id === (location || data?.location));
  const q = search.trim().toLowerCase();
  const shown = tasks.filter((t) => !q || `${t.name} ${t.sku || ''} ${t.receipt} ${t.po_number || ''} ${t.suggested_bin || ''}`.toLowerCase().includes(q));
  const stats = data?.stats || {};
  const place = data?.locations?.find((l: any) => l.id === (location || data?.location));
  const noRoom = tasks.filter((t) => !t.suggested_bin_id);
  const person = (id: string) => data?.people?.find((p: any) => p.id === id)?.name || '';

  const confirm = (task: any) => run(async () => {
    try {
      const res = await call<any>('putaway_confirm', { p_task: task.id, p_data: { bin_id: task.suggested_bin_id } });
      toast.success(`${qty(res.quantity)} × ${task.name} in ${res.bin}`, { detail: res.home_set ? `${res.bin} is now its home bin` : undefined });
      await reload();
    } catch (err: any) {
      if (/^Bin is full/.test(err.message)) setChoosing({ ...task, error: err.message });
      else toast.error('Could not put it away', { detail: err.message });
    }
  });

  // Scan the item to bring its put-away up, then scan the bin label to put it there.
  // The suggested bin confirms straight away; another bin opens the choice with that bin ticked.
  const [current, setCurrent] = useState('');
  const scan = (code: string, item: ScannedItem) => {
    if (item) {
      const at = tasks.findIndex((t) => t.item_id === item.item_id);
      if (at < 0) return '';
      const task = tasks[at];
      setCurrent(task.id);
      setIndex(at);
      if (!floor) setFloor(true);
      return `${task.name}: put ${qty(task.quantity)} in ${task.suggested_bin || 'a bin you choose'}, then scan the bin`;
    }
    const bin = (data?.all_bins || []).find((b: any) => String(b.code).toLowerCase() === code.toLowerCase());
    if (!bin) return '';
    const task = tasks.find((t) => t.id === current) || (floor ? tasks[Math.min(index, tasks.length - 1)] : undefined);
    if (!task) return `Bin ${bin.code}: scan the item first`;
    if (bin.id === task.suggested_bin_id) {
      confirm(task);
      setCurrent('');
      return `Putting ${task.name} in ${bin.code}`;
    }
    setChoosing({ ...task, chosen_bin_id: bin.id });
    setCurrent('');
    return `${bin.code} isn't the suggested bin for ${task.name}. Check and confirm.`;
  };

  const setFloor = (on: boolean) => router.replace({ pathname: '/dashboard/inventory/putaway', query: on ? { view: 'floor' } : {} }, undefined, { shallow: true });

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Put-away" line="Received goods waiting to go on the shelf, with the bin to use and why. Confirm it, or choose another bin.">
        {floor ? <button type="button" onClick={() => setFloor(false)}>Full view</button>
          : <button type="button" className="primary" onClick={() => { setIndex(0); setFloor(true); }} disabled={!tasks.length}>Floor view</button>}
      </PageHead>
      {!floor && <InventoryNav />}
      <ErrorNotice title="Could not load put-away" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${tasks.length} put-aways waiting` : 'Loading put-away'}</p>

      {data && (data.locations || []).length > 1 && (
        <label className={pa.check} style={{ maxWidth: 360 }}>
          <span className="small">Warehouse</span>
          <select aria-label="Warehouse" value={location || data.location || ''} onChange={(e) => { setLocation(e.target.value); setIndex(0); }}>
            {data.locations.map((l: any) => <option key={l.id} value={l.id}>{l.name}{l.pending ? ` (${l.pending} waiting)` : ''}</option>)}
          </select>
        </label>
      )}

      {data && tasks.length > 0 && <div className="card"><ScanBar label="Scan an item or a bin" onScan={scan} /></div>}

      {floor ? (
        !data ? <SkeletonStats count={1} /> : (
          <FloorView tasks={tasks} index={Math.min(index, Math.max(tasks.length - 1, 0))} setIndex={setIndex} busy={busy}
            onConfirm={confirm} onChoose={setChoosing} onSkip={setSkipping} />
        )
      ) : (
        <>
          {!data ? <SkeletonStats count={4} /> : (
            <>
              <Attention clear="Everything received here is on the shelf." points={[
                Number(stats.oldest_hours) >= 24 && { label: `The oldest put-away has waited ${minutes(Number(stats.oldest_hours) * 60)}` },
                noRoom.length > 0 && { label: `${noRoom.length} ${noRoom.length === 1 ? 'line has' : 'lines have'} no bin that suits or has room`, action: 'Set up bins', onClick: () => setTab('setup') },
                place && !place.bins && { label: `${place.name} has no bins yet`, action: 'Add bins', onClick: () => router.push('/dashboard/inventory/bins') }
              ]} />
              <div className={styles.statRow}>
                <Stat label="Waiting to put away" value={stats.pending || 0} tone={stats.pending ? 'warn' : 'good'} note={`${qty(stats.pending_units)} units, all warehouses`} />
                <Stat label="Average time to put away" value={stats.avg_minutes === null || stats.avg_minutes === undefined ? 'None yet' : minutes(stats.avg_minutes)} note="from goods in, last 30 days" />
                <Stat label="Bin changed by staff" value={stats.override_pct === null || stats.override_pct === undefined ? 'None yet' : `${stats.override_pct}%`}
                  tone={Number(stats.override_pct) > 30 ? 'warn' : undefined} note={`of ${stats.done_30 || 0} put away in 30 days`} />
              </div>
            </>
          )}

          <Segmented label="Show" value={tab} onChange={setTab} options={[
            { value: 'tasks', label: `To put away ${tasks.length}` },
            { value: 'done', label: 'Done' },
            { value: 'rules', label: 'Rules' },
            { value: 'setup', label: 'Bins and items' }
          ]} />

          {tab === 'tasks' && (!data ? <SkeletonTable rows={3} columns={4} /> : tasks.length === 0 ? (
            <div className="card"><EmptyState tone="done" icon="inventory" title="Nothing waiting here" line="Lines show here as soon as goods are received." action={{ label: 'Open goods in', href: '/dashboard/inventory/receiving' }} /></div>
          ) : (
            <>
              {tasks.length > 6 && <div className={styles.toolbar}><SearchBox value={search} onChange={setSearch} label="Search put-aways" placeholder="Item, receipt or bin" /></div>}
              {shown.length === 0 ? <div className="card"><EmptyState compact icon="search" title="No put-aways match" line="Try another name." action={{ label: 'Clear search', onClick: () => setSearch('') }} /></div> : (
                <div className={pa.cards}>
                  {shown.map((t) => <TaskCard key={t.id} task={t} busy={busy} onConfirm={confirm} onChoose={setChoosing} onSkip={setSkipping} />)}
                </div>
              )}
            </>
          ))}

          {tab === 'done' && (!data ? <SkeletonTable rows={3} columns={5} /> : data.done.length === 0 ? (
            <div className="card"><EmptyState compact icon="inventory" title="Nothing put away yet" line="Confirmed put-aways show here." /></div>
          ) : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>Item</th><th className="num">Qty</th><th>Bin</th><th className={styles.hideSm}>Suggested</th><th className={styles.hideSm}>Took</th><th className={styles.hideMd}>By</th></tr></thead>
                <tbody>
                  {data.done.map((d: any) => (
                    <tr key={d.id}>
                      <td className="wrap">{d.name}<span className={ops.sub}>{d.receipt}{d.note ? ` · ${d.note}` : ''}</span></td>
                      <td className="num">{qty(d.quantity)}</td>
                      <td>{d.status === 'skipped' ? <span className="badge inactive">Skipped</span> : <>
                        <span className={ops.bin}>{d.chosen_bin}</span>
                        {d.overridden && <span className="badge pending" style={{ marginLeft: 6 }}>Changed</span>}
                        {d.transfer_number && <span className={ops.sub}>Moved to {d.chosen_location}, transfer {d.transfer_number}</span>}
                      </>}</td>
                      <td className={styles.hideSm}>{d.suggested_bin ? <span className={ops.bin}>{d.suggested_bin}</span> : <span className="muted">None</span>}</td>
                      <td className={styles.hideSm}>{minutes(d.minutes)}</td>
                      <td className={styles.hideMd}>{person(d.done_by)}<span className={ops.sub}>{d.done_at ? formatDate(d.done_at) : ''}</span></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          ))}

          {tab === 'rules' && data && <RulesCard data={data} reload={reload} />}
          {tab === 'setup' && data && <SetupCard data={data} reload={reload} placeName={place?.name || ''} />}
        </>
      )}

      {choosing && data && (
        <ChooseBin task={choosing} locations={data.locations} onClose={() => setChoosing(null)}
          onDone={async (res) => { setChoosing(null); await reload(); toast.success(`${qty(res.quantity)} × ${choosing.name} in ${res.bin}`, { detail: res.transfer_number ? `Moved with stock transfer ${res.transfer_number}` : res.home_set ? `${res.bin} is now its home bin` : undefined }); }} />
      )}
      {skipping && <SkipTask task={skipping} onClose={() => setSkipping(null)} onDone={async () => { setSkipping(null); await reload(); toast.success('Skipped'); }} />}
    </div>
  );
}

function TaskCard({ task, busy, onConfirm, onChoose, onSkip }: { task: any; busy: boolean; onConfirm: (t: any) => void; onChoose: (t: any) => void; onSkip: (t: any) => void }) {
  return (
    <div className={pa.card}>
      <div className={pa.top}>
        <div>
          <div className={pa.item}>{task.name}</div>
          <span className={ops.sub}>{task.sku ? `${task.sku} · ` : ''}{task.receipt}{task.po_number ? ` · ${task.po_number}` : ''}{task.split ? ' · rest of a line' : ''}</span>
        </div>
        <div style={{ textAlign: 'right' }}>
          <div className={pa.qty}>{qty(task.quantity)} <span className="muted small">{task.unit}</span></div>
          <Speed speed={task.speed} units={task.units_out} />
        </div>
      </div>
      <div className={pa.target}>
        <span className="small muted">Put in</span>
        {task.suggested_bin ? <span className={pa.binBig}>{task.suggested_bin}</span> : <span className={pa.noBin}>No bin suggested</span>}
        {task.suggested_zone && <span className="muted small">{task.suggested_zone}</span>}
        {task.from_bin && <span className="muted small">now in {task.from_bin}</span>}
      </div>
      <div className={task.fits === false ? pa.warn : pa.reason}>{task.reason}</div>
      <div className={pa.actions}>
        {task.suggested_bin_id && <button type="button" className={`primary ${pa.grow}`} disabled={busy} aria-label={`Put ${task.name} in ${task.suggested_bin}`} onClick={() => onConfirm(task)}>Put in {task.suggested_bin}</button>}
        <button type="button" className={task.suggested_bin_id ? '' : `primary ${pa.grow}`} disabled={busy} aria-label={`Choose another bin for ${task.name}`} onClick={() => onChoose(task)}>{task.suggested_bin_id ? 'Other bin' : 'Choose a bin'}</button>
        <button type="button" className="ghost" disabled={busy} aria-label={`Skip ${task.name}`} onClick={() => onSkip(task)}>Skip</button>
      </div>
    </div>
  );
}

function FloorView({ tasks, index, setIndex, busy, onConfirm, onChoose, onSkip }: {
  tasks: any[]; index: number; setIndex: (n: number) => void; busy: boolean; onConfirm: (t: any) => void; onChoose: (t: any) => void; onSkip: (t: any) => void;
}) {
  if (!tasks.length) {
    return <div className="card"><EmptyState tone="done" icon="inventory" title="All put away" line="Nothing is waiting at this warehouse." /></div>;
  }
  const task = tasks[index];
  return (
    <div className={pa.floor}>
      <TaskCard task={task} busy={busy} onConfirm={onConfirm} onChoose={onChoose} onSkip={onSkip} />
      <div className={pa.floorNav}>
        <button type="button" disabled={index === 0} onClick={() => setIndex(index - 1)}>Previous</button>
        <span className="small muted">{index + 1} of {tasks.length}</span>
        <button type="button" disabled={index >= tasks.length - 1} onClick={() => setIndex(index + 1)}>Next</button>
      </div>
    </div>
  );
}

function ChooseBin({ task, locations, onClose, onDone }: { task: any; locations: any[]; onClose: () => void; onDone: (res: any) => void }) {
  const [place, setPlace] = useState(task.location_id);
  const [options, setOptions] = useState<any[] | null>(null);
  const [bin, setBin] = useState(task.chosen_bin_id || task.suggested_bin_id || '');
  const [amount, setAmount] = useState(String(task.quantity));
  const [note, setNote] = useState('');
  const [makeHome, setMakeHome] = useState(false);
  const [error, setError] = useState(task.error || '');
  const { busy, run } = useSubmit();

  useEffect(() => {
    setOptions(null);
    call<any[]>('putaway_options', { p_task: task.id, p_location: place }).then(setOptions).catch((err) => { setOptions([]); setError(err.message); });
  }, [task.id, place]);

  const full = /^Bin is full/.test(error);
  const submit = (event: FormEvent | null, force = false) => {
    event?.preventDefault();
    run(async () => {
      try {
        onDone(await call('putaway_confirm', { p_task: task.id, p_data: { bin_id: bin, quantity: amount, note, make_home: makeHome, force } }));
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Put away ${qty(task.quantity)} × ${task.name}`} onClose={onClose}>
      <form onSubmit={(e) => submit(e)}>
        {locations.length > 1 && (
          <label>Warehouse
            <select value={place} onChange={(e) => { setPlace(e.target.value); setBin(''); }}>
              {locations.map((l) => <option key={l.id} value={l.id}>{l.name}{l.id === task.location_id ? ' (arrived here)' : ''}</option>)}
            </select>
          </label>
        )}
        {place !== task.location_id && <p className="muted small">The stock moves to this warehouse with a stock transfer when you confirm.</p>}
        {!options ? <SkeletonTable rows={3} columns={2} /> : options.length === 0 ? (
          <EmptyState compact icon="inventory" title="No bins here" line="Add bins to this warehouse first." action={{ label: 'Open bins', href: '/dashboard/inventory/bins' }} />
        ) : (
          <div className={pa.options} role="radiogroup" aria-label="Bin">
            {options.map((o) => (
              <label key={o.bin_id} className={`${pa.option} ${!o.allowed || !o.fits ? pa.optionOff : ''}`}>
                <input type="radio" name="bin" value={o.bin_id} checked={bin === o.bin_id} disabled={!o.allowed} onChange={() => setBin(o.bin_id)} />
                <span className={ops.bin}>{o.code}</span>
                <span className="small" style={{ flex: 1 }}>
                  {o.zone && <span className="muted">{o.zone} · </span>}
                  {!o.allowed ? `Not allowed: ${o.why_not}` : o.room === null ? 'Room not set' : `Room for ${qty(o.room)}`}
                  {Number(o.item_here) > 0 && ` · ${qty(o.item_here)} of this item here`}
                  {o.is_home && ' · home bin'}
                  {o.bin_id === task.suggested_bin_id && ' · suggested'}
                </span>
              </label>
            ))}
          </div>
        )}
        <div className="form-grid">
          <label>Quantity<input type="number" min="1" max={task.quantity} step="1" required value={amount} onChange={(e) => setAmount(e.target.value)} /></label>
          <label>Note<input maxLength={300} placeholder={bin && bin !== task.suggested_bin_id ? 'Why another bin? Optional' : 'Optional'} value={note} onChange={(e) => setNote(e.target.value)} /></label>
        </div>
        {Number(amount) > 0 && Number(amount) < Number(task.quantity) && <p className="muted small">The other {qty(Number(task.quantity) - Number(amount))} stay on the list as a new put-away.</p>}
        <label className={pa.check}><input type="checkbox" checked={makeHome} onChange={(e) => setMakeHome(e.target.checked)} /> Make this the home bin (pick lists go here)</label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          {full ? <button type="button" className="primary" disabled={busy || !bin} onClick={() => submit(null, true)}>It fits, put it away anyway</button>
            : <button className="primary" disabled={busy || !bin} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Put away'}</button>}
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function SkipTask({ task, onClose, onDone }: { task: any; onClose: () => void; onDone: () => void }) {
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await call('putaway_skip', { p_task: task.id, p_note: note });
        onDone();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Skip ${task.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">Nothing moves. Use this when the goods are already on the shelf or went back to the supplier.</p>
        <label>Why<input required maxLength={300} placeholder="Already shelved at goods in" value={note} onChange={(e) => setNote(e.target.value)} /></label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Skip it</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function RulesCard({ data, reload }: { data: any; reload: () => Promise<void> }) {
  const { busy, run } = useSubmit();
  const [adding, setAdding] = useState(false);
  const rules: any[] = data.rules || [];
  const manage = data.can_manage;
  const ranked = rules.filter((r) => !CHECKS.includes(r.kind));
  const checks = rules.filter((r) => CHECKS.includes(r.kind));
  const act = (name: string, params: Record<string, unknown>, done?: string) => run(async () => {
    try {
      await call(name, params);
      await reload();
      if (done) toast.success(done);
    } catch (err: any) {
      toast.error('Could not change the rules', { detail: err.message });
    }
  });
  const line = (r: any) => r.kind === 'category_zone' ? `${r.category || 'A category'} goes in zone ${r.zone}` : RULES[r.kind]?.line;
  const row = (r: any, i: number, list: any[]) => (
    <div key={r.id || r.kind} className={pa.ruleRow}>
      {!CHECKS.includes(r.kind) && <span className={pa.ruleNo}>{i + 1}</span>}
      <div className={pa.ruleText}>
        <b>{r.kind === 'category_zone' ? 'Zone by category' : RULES[r.kind]?.label}</b>{!r.active && <span className="badge inactive" style={{ marginLeft: 6 }}>Off</span>}
        <span className={ops.sub}>{line(r)}</span>
      </div>
      {manage && (
        <div className="row-actions">
          {!CHECKS.includes(r.kind) && <>
            <button type="button" className="small ghost" disabled={busy || i === 0} aria-label={`Move ${r.kind} up`} onClick={() => act('putaway_move_rule', { p_id: r.id, p_kind: r.kind, p_up: true })}>Up</button>
            <button type="button" className="small ghost" disabled={busy || i === list.length - 1} aria-label={`Move ${r.kind} down`} onClick={() => act('putaway_move_rule', { p_id: r.id, p_kind: r.kind, p_up: false })}>Down</button>
          </>}
          <button type="button" className="small" disabled={busy} onClick={() => act('putaway_toggle_rule', { p_id: r.id, p_kind: r.kind, p_active: !r.active })}>{r.active ? 'Turn off' : 'Turn on'}</button>
          {r.id && <button type="button" className="small ghost" disabled={busy} onClick={async () => { if ((await confirmDialog('Delete this rule?'))) act('putaway_delete_rule', { p_id: r.id }, 'Rule deleted'); }}>Delete</button>}
        </div>
      )}
    </div>
  );
  const missing = Object.keys(RULES).filter((k) => k !== 'category_zone' && !rules.some((r) => r.kind === k));
  return (
    <section className="card">
      <div className={ops.spread} style={{ marginBottom: 'var(--s-2)' }}>
        <div>
          <h2 style={{ margin: 0 }}>Put-away rules</h2>
          <p className="muted small" style={{ margin: '4px 0 0' }}>The first rule that finds a bin wins. The checks apply to every rule.{rules.some((r) => r.is_default) && ' These are the standard rules; changing one makes the list your own.'}</p>
        </div>
        {manage && <div className="row-actions">
          <button type="button" className="primary small" disabled={busy} onClick={() => setAdding(true)}>Add rule</button>
          {!rules.some((r) => r.is_default) && <button type="button" className="small ghost" disabled={busy} onClick={async () => { if ((await confirmDialog('Go back to the standard rules? Your own list is deleted.'))) act('putaway_reset_rules', {}, 'Back to the standard rules'); }}>Use standard rules</button>}
        </div>}
      </div>
      {ranked.map((r, i) => row(r, i, ranked))}
      <h3 style={{ marginBottom: 0 }}>Checks</h3>
      {checks.map((r, i) => row(r, i, checks))}
      {!manage && <p className="muted small">Only owners and admins can change the rules.</p>}
      {adding && <AddRule categories={data.categories} missing={missing} onClose={() => setAdding(false)} onSaved={async () => { setAdding(false); await reload(); toast.success('Rule added'); }} />}
    </section>
  );
}

function AddRule({ categories, missing, onClose, onSaved }: { categories: any[]; missing: string[]; onClose: () => void; onSaved: () => void }) {
  const [kind, setKind] = useState('category_zone');
  const [category, setCategory] = useState('');
  const [zone, setZone] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await call('putaway_save_rule', { p_id: null, p_data: { kind, category_id: category, zone } });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Add a put-away rule" onClose={onClose}>
      <form onSubmit={submit}>
        <label>Rule
          <select value={kind} onChange={(e) => setKind(e.target.value)}>
            <option value="category_zone">Zone by category</option>
            {missing.map((k) => <option key={k} value={k}>{RULES[k].label}</option>)}
          </select>
        </label>
        <p className="muted small">{RULES[kind]?.line} New rules go to the bottom; move them up after.</p>
        {kind === 'category_zone' && (
          <div className="form-grid">
            <label>Category
              <select required value={category} onChange={(e) => setCategory(e.target.value)}>
                <option value="">Choose</option>
                {categories.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
              </select>
            </label>
            <label>Zone<input required maxLength={40} placeholder="As written on the bins, e.g. Cold room" value={zone} onChange={(e) => setZone(e.target.value)} /></label>
          </div>
        )}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Add rule</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

const num = (v: any) => (v === null || v === undefined ? '' : String(Number(v)));
const size = (r: any) => (r.length_cm && r.width_cm && r.height_cm ? `${num(r.length_cm)} × ${num(r.width_cm)} × ${num(r.height_cm)} cm` : '');
const TEMP: Record<string, string> = { ambient: 'Ambient', chilled: 'Chilled', frozen: 'Frozen' };

function SetupCard({ data, reload, placeName }: { data: any; reload: () => Promise<void>; placeName: string }) {
  const [bin, setBin] = useState<any>(null);
  const [item, setItem] = useState<any>(null);
  const [search, setSearch] = useState('');
  const manage = data.can_manage;
  const q = search.trim().toLowerCase();
  const items = (data.items || []).filter((i: any) => !q || `${i.name} ${i.sku || ''} ${i.category || ''}`.toLowerCase().includes(q));
  return (
    <>
      <section className="card">
        <div className={ops.spread} style={{ marginBottom: 'var(--s-2)' }}>
          <div>
            <h2 style={{ margin: 0 }}>Bins at {placeName}</h2>
            <p className="muted small" style={{ margin: '4px 0 0' }}>Capacity in units, or inside size for volume. Level 0 is the floor; a lower distance is nearer dispatch.</p>
          </div>
          <Link href="/dashboard/inventory/bins" className="small">Add or retire bins</Link>
        </div>
        {data.bins.length === 0 ? <EmptyState compact icon="inventory" title="No bins here yet" line="Add bins first, then set their size and type here." action={{ label: 'Open bins', href: '/dashboard/inventory/bins' }} /> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Bin</th><th className="num">In it</th><th className={styles.hideSm}>Capacity</th><th className={styles.hideMd}>Level, distance</th><th className={styles.hideSm}>Type</th>{manage && <th><span className="sr-only">Edit</span></th>}</tr></thead>
              <tbody>
                {data.bins.map((b: any) => (
                  <tr key={b.id}>
                    <td><span className={ops.bin}>{b.code}</span>{b.zone && <span className={ops.sub}>{b.zone}</span>}</td>
                    <td className="num">{qty(b.used)}{b.items && <span className={ops.sub}>{b.items}</span>}</td>
                    <td className={styles.hideSm}>{b.capacity_qty ? `${qty(b.capacity_qty)} units` : ''}{b.capacity_qty && size(b) ? ', ' : ''}{size(b)}{!b.capacity_qty && !size(b) && <span className="muted">Not set</span>}</td>
                    <td className={styles.hideMd}>Level {b.level}{b.dispatch_rank !== null && b.dispatch_rank !== undefined ? `, ${b.dispatch_rank}` : ''}</td>
                    <td className={styles.hideSm}>{TEMP[b.temp_class]}{b.hazard_ok && ', hazardous'}</td>
                    {manage && <td><button type="button" className="small" aria-label={`Edit bin ${b.code}`} onClick={() => setBin(b)}>Edit</button></td>}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <section className="card">
        <div className={ops.spread} style={{ marginBottom: 'var(--s-2)' }}>
          <div>
            <h2 style={{ margin: 0 }}>Items</h2>
            <p className="muted small" style={{ margin: '4px 0 0' }}>Speed comes from the last 90 days of stock out: the top 20% of movers are fast. Sizes let bins be filled by volume.</p>
          </div>
          {(data.items || []).length > 8 && <SearchBox value={search} onChange={setSearch} label="Search items" placeholder="Name, SKU or category" />}
        </div>
        <div className="table-wrap">
          <table>
            <thead><tr><th>Item</th><th>Speed</th><th className={styles.hideSm}>Size</th><th className={styles.hideSm}>Type</th><th className={styles.hideMd}>Fixed bin</th>{manage && <th><span className="sr-only">Edit</span></th>}</tr></thead>
            <tbody>
              {items.map((i: any) => (
                <tr key={i.id}>
                  <td className="wrap">{i.name}<span className={ops.sub}>{[i.sku, i.category].filter(Boolean).join(' · ')}</span></td>
                  <td><Speed speed={i.speed} units={i.units_out} /><span className={ops.sub}>{qty(i.units_out)} out</span></td>
                  <td className={styles.hideSm}>{size(i) || <span className="muted">Not set</span>}</td>
                  <td className={styles.hideSm}>{TEMP[i.temp_class]}{i.hazardous && ', hazardous'}</td>
                  <td className={styles.hideMd}>{i.fixed_bin_id ? <span className={ops.bin}>{data.all_bins.find((b: any) => b.id === i.fixed_bin_id)?.code}</span> : i.home_bin ? <span className="muted">Home {i.home_bin}</span> : <span className="muted">None</span>}</td>
                  {manage && <td><button type="button" className="small" aria-label={`Edit ${i.name}`} onClick={() => setItem(i)}>Edit</button></td>}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        {!manage && <p className="muted small">Only owners and admins can change bins and items here.</p>}
      </section>

      {bin && <EditBin bin={bin} onClose={() => setBin(null)} onSaved={async () => { setBin(null); await reload(); toast.success(`Bin ${bin.code} saved`); }} />}
      {item && <EditItem item={item} bins={data.all_bins} locations={data.locations} onClose={() => setItem(null)} onSaved={async () => { setItem(null); await reload(); toast.success(`${item.name} saved`); }} />}
    </>
  );
}

function EditBin({ bin, onClose, onSaved }: { bin: any; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ capacity_qty: num(bin.capacity_qty), length_cm: num(bin.length_cm), width_cm: num(bin.width_cm), height_cm: num(bin.height_cm),
    level: num(bin.level), dispatch_rank: num(bin.dispatch_rank), hazard_ok: !!bin.hazard_ok, temp_class: bin.temp_class || 'ambient' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: any) => setF({ ...f, [k]: v });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await call('putaway_save_bin', { p_bin: bin.id, p_data: f });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={`Bin ${bin.code}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Capacity in units<input type="number" min="0" step="0.01" placeholder="No limit" value={f.capacity_qty} onChange={(e) => set('capacity_qty', e.target.value)} /></label>
          <label>Shelf level<input type="number" min="0" max="20" step="1" placeholder="0 is the floor" value={f.level} onChange={(e) => set('level', e.target.value)} /></label>
          <label>Inside length cm<input type="number" min="0" step="0.01" value={f.length_cm} onChange={(e) => set('length_cm', e.target.value)} /></label>
          <label>Inside width cm<input type="number" min="0" step="0.01" value={f.width_cm} onChange={(e) => set('width_cm', e.target.value)} /></label>
          <label>Inside height cm<input type="number" min="0" step="0.01" value={f.height_cm} onChange={(e) => set('height_cm', e.target.value)} /></label>
          <label>Distance to dispatch<input type="number" min="0" max="9999" step="1" placeholder="Bin order if blank" value={f.dispatch_rank} onChange={(e) => set('dispatch_rank', e.target.value)} /></label>
          <label>Temperature
            <select value={f.temp_class} onChange={(e) => set('temp_class', e.target.value)}>
              {Object.entries(TEMP).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
        </div>
        <label className={pa.check}><input type="checkbox" checked={f.hazard_ok} onChange={(e) => set('hazard_ok', e.target.checked)} /> Hazardous goods bin (only hazardous items go here)</label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function EditItem({ item, bins, locations, onClose, onSaved }: { item: any; bins: any[]; locations: any[]; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState({ length_cm: num(item.length_cm), width_cm: num(item.width_cm), height_cm: num(item.height_cm),
    hazardous: !!item.hazardous, temp_class: item.temp_class || 'ambient', fixed_bin_id: item.fixed_bin_id || '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: any) => setF({ ...f, [k]: v });
  const placeName = (id: string) => locations.find((l) => l.id === id)?.name || '';
  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await call('putaway_save_item', { p_item: item.id, p_data: f });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={item.name} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Length cm<input type="number" min="0" step="0.01" value={f.length_cm} onChange={(e) => set('length_cm', e.target.value)} /></label>
          <label>Width cm<input type="number" min="0" step="0.01" value={f.width_cm} onChange={(e) => set('width_cm', e.target.value)} /></label>
          <label>Height cm<input type="number" min="0" step="0.01" value={f.height_cm} onChange={(e) => set('height_cm', e.target.value)} /></label>
          <label>Temperature
            <select value={f.temp_class} onChange={(e) => set('temp_class', e.target.value)}>
              {Object.entries(TEMP).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          <label>Fixed bin
            <select value={f.fixed_bin_id} onChange={(e) => set('fixed_bin_id', e.target.value)}>
              <option value="">None, use the home bin</option>
              {bins.map((b) => <option key={b.id} value={b.id}>{b.code} ({placeName(b.location_id)})</option>)}
            </select>
          </label>
        </div>
        <label className={pa.check}><input type="checkbox" checked={f.hazardous} onChange={(e) => set('hazardous', e.target.checked)} /> Hazardous (only into hazardous goods bins)</label>
        <p className="muted small">Size is per unit, as it sits on the shelf. Leave it blank to go by quantity only.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
