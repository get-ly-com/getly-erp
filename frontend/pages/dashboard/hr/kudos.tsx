import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import HrNav from '@/components/HrNav';
import Icon from '@/components/Icon';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Kudos: a praise wall every member can post to, tagged with the company values, and a monthly leaderboard.
// Owners and admins can also share a kudos in Announcements. Server side: hr.kudos_* in migration 882.
export default function Kudos() {
  return <AppShell><KudosApp /></AppShell>;
}

const COLORS: Record<string, { bg: string; fg: string }> = {
  blue: { bg: '#e6effc', fg: '#1d4f91' },
  green: { bg: '#e7f6ef', fg: '#13664a' },
  amber: { bg: '#fdf3e2', fg: '#8a5200' },
  purple: { bg: '#f1eafb', fg: '#5b3591' },
  red: { bg: '#fdecea', fg: '#a32d26' },
  teal: { bg: '#e3f5f4', fg: '#0f625d' },
};
const monthLabel = (iso: string) => new Date(`${String(iso).slice(0, 7)}-01T00:00:00`).toLocaleDateString(undefined, { month: 'long', year: 'numeric' });
const shiftMonth = (iso: string, by: number) => {
  const d = new Date(`${String(iso).slice(0, 7)}-01T00:00:00`);
  d.setMonth(d.getMonth() + by);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-01`;
};

function ValueTag({ v }: { v: any }) {
  const c = COLORS[v.color] || COLORS.blue;
  return <span className="chip" style={{ background: c.bg, color: c.fg, borderColor: 'transparent' }}>{v.name}</span>;
}

function KudosApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [month, setMonth] = useState<string | null>(null);
  const [value, setValue] = useState('');
  const [person, setPerson] = useState('');
  const [giving, setGiving] = useState(false);
  const [values, setValues] = useState(false);
  const { busy, run } = useSubmit();

  const load = async (m = month, v = value, p = person) => {
    try {
      setData(await rpc('hr', 'kudos_overview', { p_month: m, p_value: v || null, p_person: p || null }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const act = (work: () => Promise<any>, done: string) => run(async () => {
    try {
      await work();
      if (done) toast.success(done);
      await load();
      return true;
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
      return false;
    }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Kudos</h1>
        <p className="muted">Thank a colleague in public and say which company value they showed.</p>
      </div>
      <div className="row-actions">
        {data?.can_manage && <button onClick={() => setValues(true)}>Company values</button>}
        {data && <button className="primary always" onClick={() => setGiving(true)}><Icon name="star" size={15} /> Give kudos</button>}
      </div>
    </div>
  );

  if (!data) return <div className="stack"><HrNav />{head}{error ? <ErrorNotice title="Kudos didn’t load" message={error} onRetry={() => load()} /> : <><SkeletonStats count={3} /><SkeletonTable rows={5} columns={2} /></>}</div>;

  const wall: any[] = data.wall || [];
  const active = (data.values || []).filter((v: any) => v.is_active);
  const st = data.stats || {};
  const isThisMonth = data.month === data.this_month;
  const pickMonth = (m: string) => { setMonth(m); load(m); };
  const filter = (v: string, p: string) => { setValue(v); setPerson(p); load(month, v, p); };

  return (
    <div className="stack">
      <HrNav />
      {head}
      {error && <ErrorNotice message={error} onRetry={() => load()} />}

      <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
        <button className="small ghost" aria-label="Previous month" onClick={() => pickMonth(shiftMonth(data.month, -1))}><Icon name="chevron-left" size={14} /></button>
        <b>{monthLabel(data.month)}</b>
        <button className="small ghost" aria-label="Next month" disabled={isThisMonth} onClick={() => pickMonth(shiftMonth(data.month, 1))}><Icon name="chevron-right" size={14} /></button>
        {!isThisMonth && <button className="small ghost" onClick={() => pickMonth(data.this_month)}>This month</button>}
      </div>

      <div className="stats">
        <div className="card"><div className="stat-label">Kudos given</div><div className="stat-value">{st.kudos ?? 0}</div><div className="muted">In {monthLabel(data.month)}</div></div>
        <div className="card"><div className="stat-label">People recognised</div><div className="stat-value">{st.recognised ?? 0}</div><div className="muted">Got at least one kudos</div></div>
        <div className="card"><div className="stat-label">People giving</div><div className="stat-value">{st.givers ?? 0}</div><div className="muted">Took a moment to say thanks</div></div>
      </div>

      <div style={{ display: 'flex', flexWrap: 'wrap', gap: 16, alignItems: 'flex-start' }}>
        <div className="stack" style={{ flex: '2 1 420px', minWidth: 0 }}>
          <div className="row-actions" style={{ justifyContent: 'flex-start', flexWrap: 'wrap' }}>
            <select aria-label="Value" value={value} style={{ width: 'auto' }} onChange={(e) => filter(e.target.value, person)}>
              <option value="">Every value</option>
              {(data.values || []).map((v: any) => <option key={v.id} value={v.id}>{v.name}</option>)}
            </select>
            <select aria-label="Person" value={person} style={{ width: 'auto', maxWidth: 240 }} onChange={(e) => filter(value, e.target.value)}>
              <option value="">Everyone</option>
              {(data.employees || []).map((p: any) => <option key={p.id} value={p.id}>{p.is_me ? `${p.name} (me)` : p.name}</option>)}
            </select>
          </div>
          {wall.length === 0 ? (
            <div className="card"><EmptyState icon="star" title={value || person ? 'No kudos match' : 'No kudos yet'}
              line="Saw someone help a customer or a colleague? Say thanks where everyone can see it."
              action={{ label: 'Give kudos', onClick: () => setGiving(true) }} /></div>
          ) : wall.map((k) => (
            <article key={k.id} className="card">
              <div className="row-actions" style={{ justifyContent: 'space-between', alignItems: 'flex-start', flexWrap: 'wrap' }}>
                <div>
                  <b>{k.recipients.map((r: any) => (r.is_me ? 'You' : r.name)).join(', ')}</b>
                  <div className="muted small">From {k.giver_is_me ? 'you' : k.giver || 'a colleague'}, {formatDate(k.created_at)}{k.announced ? ', shared in Announcements' : ''}</div>
                </div>
                <div className="row-actions" style={{ flexWrap: 'wrap' }}>{k.values.map((v: any) => <ValueTag key={v.id} v={v} />)}</div>
              </div>
              <p style={{ whiteSpace: 'pre-wrap', margin: '10px 0' }}>{k.message}</p>
              <div className="row-actions" style={{ justifyContent: 'space-between' }}>
                <button className={`small ${k.applauded ? 'primary' : ''}`} disabled={busy} aria-pressed={k.applauded}
                  onClick={() => act(() => rpc('hr', 'kudos_react', { p_kudos: k.id }), '')}>
                  <Icon name="party" size={14} /> {k.applauded ? 'Applauded' : 'Applaud'}{k.applause ? ` (${k.applause})` : ''}
                </button>
                {k.can_delete && <button className="small ghost" disabled={busy} onClick={async () => {
                  if ((await confirmDialog(`Delete this kudos?${k.announced ? ' Its announcement is deleted too.' : ''}`))) act(() => rpc('hr', 'kudos_delete', { p_kudos: k.id }), 'Kudos deleted');
                }}>Delete</button>}
              </div>
            </article>
          ))}
        </div>

        <aside className="stack" style={{ flex: '1 1 260px', minWidth: 0 }}>
          <div className="card">
            <h2>Most recognised</h2>
            <Leaderboard rows={data.received} empty="No kudos this month yet" />
          </div>
          <div className="card">
            <h2>Most thanks given</h2>
            <Leaderboard rows={data.given} empty="No one has given kudos this month" />
          </div>
          <div className="card">
            <h2>Values this month</h2>
            {active.length === 0 ? <p className="muted small">No company values set up.</p> : (
              <ul style={{ listStyle: 'none', padding: 0, margin: '12px 0 0', display: 'grid', gap: 8 }}>
                {active.map((v: any) => (
                  <li key={v.id} className="row-actions" style={{ justifyContent: 'space-between' }} title={v.description || undefined}>
                    <ValueTag v={v} /><span className="small">{v.month_count}</span>
                  </li>
                ))}
              </ul>
            )}
          </div>
        </aside>
      </div>

      {giving && <GiveDrawer data={data} busy={busy} onClose={() => setGiving(false)}
        onSave={async (form) => {
          const ok = await act(() => rpc('hr', 'kudos_give', { p_data: form }), form.announce ? 'Kudos posted and shared in Announcements' : 'Kudos posted');
          if (ok) setGiving(false);
        }} />}
      {values && <ValuesDrawer values={data.values || []} busy={busy} act={act} onClose={() => setValues(false)} />}
    </div>
  );
}

function Leaderboard({ rows, empty }: { rows: any[]; empty: string }) {
  if (!rows?.length) return <p className="muted small">{empty}</p>;
  return (
    <ol style={{ margin: '12px 0 0', paddingLeft: 20, display: 'grid', gap: 6 }}>
      {rows.map((r, n) => (
        <li key={r.employee_id || r.user_id || n} className="small">
          <div className="row-actions" style={{ justifyContent: 'space-between' }}>
            <span><b>{r.is_me ? `${r.name} (me)` : r.name}</b>{r.job_title && <span className="muted">, {r.job_title}</span>}</span>
            <span>{r.count}</span>
          </div>
        </li>
      ))}
    </ol>
  );
}

function GiveDrawer({ data, busy, onClose, onSave }: { data: any; busy: boolean; onClose: () => void; onSave: (form: any) => void }) {
  const [people, setPeople] = useState<string[]>([]);
  const [picked, setPicked] = useState<string[]>([]);
  const [message, setMessage] = useState('');
  const [announce, setAnnounce] = useState(false);
  const [q, setQ] = useState('');
  const choices = (data.employees || []).filter((p: any) => !p.is_me);
  const needle = q.trim().toLowerCase();
  const list = choices.filter((p: any) => people.includes(p.id) || !needle || `${p.name} ${p.job_title || ''}`.toLowerCase().includes(needle)).slice(0, 50);
  const toggle = (arr: string[], set: (x: string[]) => void, id: string, max: number) => set(arr.includes(id) ? arr.filter((x) => x !== id) : arr.length >= max ? arr : [...arr, id]);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!people.length) { toast.error('Choose who the kudos is for'); return; }
    onSave({ recipients: people, values: picked, message, announce });
  };
  return (
    <Drawer open width={560} title="Give kudos" subtitle="Everyone in the company can see it" onClose={onClose}
      footer={<>
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" form="kudos-form" disabled={busy || !people.length}>Post</button>
      </>}>
      <form id="kudos-form" className="form-grid" onSubmit={submit}>
        <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
          <legend className="small"><b>Who for</b> <span className="muted">Up to 10 people</span></legend>
          <input type="search" aria-label="Find a person" placeholder="Find a person" value={q} onChange={(e) => setQ(e.target.value)} style={{ margin: '6px 0' }} />
          <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, maxHeight: 180, overflowY: 'auto' }}>
            {list.length === 0 && <span className="muted small">No one matches</span>}
            {list.map((p: any) => (
              <button key={p.id} type="button" className={`small ${people.includes(p.id) ? 'primary' : ''}`} aria-pressed={people.includes(p.id)}
                onClick={() => toggle(people, setPeople, p.id, 10)}>{p.name}</button>
            ))}
          </div>
        </fieldset>
        <fieldset style={{ gridColumn: '1 / -1', border: 0, padding: 0, margin: 0 }}>
          <legend className="small"><b>Values they showed</b> <span className="muted">Optional, up to three</span></legend>
          <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6, marginTop: 6 }}>
            {(data.values || []).filter((v: any) => v.is_active).map((v: any) => (
              <button key={v.id} type="button" className={`small ${picked.includes(v.id) ? 'primary' : ''}`} aria-pressed={picked.includes(v.id)} title={v.description || undefined}
                onClick={() => toggle(picked, setPicked, v.id, 3)}>{v.name}</button>
            ))}
          </div>
        </fieldset>
        <label style={{ gridColumn: '1 / -1' }}>What they did
          <textarea required rows={4} maxLength={1000} value={message} placeholder="Stayed late to get the Khan order out on time, and kept the customer updated all the way"
            onChange={(e) => setMessage(e.target.value)} />
          <span className="muted small">{message.length}/1000</span>
        </label>
        {data.can_announce && (
          <label style={{ gridColumn: '1 / -1', flexDirection: 'row', alignItems: 'center', gap: 8 }}>
            <input type="checkbox" checked={announce} onChange={(e) => setAnnounce(e.target.checked)} /> Also share it in Announcements
          </label>
        )}
      </form>
    </Drawer>
  );
}

function ValuesDrawer({ values, busy, act, onClose }: { values: any[]; busy: boolean; onClose: () => void; act: (work: () => Promise<any>, done: string) => Promise<any> }) {
  const [edit, setEdit] = useState<any>(null);
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    const ok = await act(() => rpc('hr', 'kudos_value_save', { p_data: edit }), edit.id ? 'Value saved' : 'Value added');
    if (ok) setEdit(null);
  };
  return (
    <Drawer open width={560} title="Company values" subtitle="The tags people choose when they give kudos" onClose={onClose}
      footer={edit
        ? <><button type="button" onClick={() => setEdit(null)}>Back</button><button className="primary" form="value-form" disabled={busy}>Save</button></>
        : <><button type="button" onClick={onClose}>Close</button><button className="primary" onClick={() => setEdit({ name: '', description: '', color: 'blue', is_active: true })}>Add a value</button></>}>
      {edit ? (
        <form id="value-form" className="form-grid" onSubmit={submit}>
          <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={60} value={edit.name} onChange={(e) => setEdit({ ...edit, name: e.target.value })} /></label>
          <label style={{ gridColumn: '1 / -1' }}>What it means<textarea rows={2} maxLength={300} value={edit.description || ''} onChange={(e) => setEdit({ ...edit, description: e.target.value })} /></label>
          <label>Colour
            <select value={edit.color} onChange={(e) => setEdit({ ...edit, color: e.target.value })}>
              {Object.keys(COLORS).map((c) => <option key={c} value={c}>{c.charAt(0).toUpperCase() + c.slice(1)}</option>)}
            </select>
          </label>
          <label style={{ flexDirection: 'row', alignItems: 'center', gap: 8 }}>
            <input type="checkbox" checked={edit.is_active} onChange={(e) => setEdit({ ...edit, is_active: e.target.checked })} /> In use
          </label>
        </form>
      ) : (
        values.length === 0 ? <EmptyState compact icon="star" title="No values yet" /> : (
          <ul style={{ listStyle: 'none', padding: 0, margin: 0, display: 'grid', gap: 10 }}>
            {values.map((v) => (
              <li key={v.id} className="card" style={{ padding: 12, opacity: v.is_active ? 1 : 0.6 }}>
                <div className="row-actions" style={{ justifyContent: 'space-between', flexWrap: 'wrap' }}>
                  <div><ValueTag v={v} />{!v.is_active && <span className="muted small"> Retired</span>}</div>
                  <div className="row-actions">
                    <button className="small" disabled={busy} onClick={() => setEdit({ id: v.id, name: v.name, description: v.description || '', color: v.color, is_active: v.is_active, position: v.position })}>Edit</button>
                    <button className="small ghost" disabled={busy} onClick={async () => {
                      if ((await confirmDialog(v.total ? `“${v.name}” is on ${v.total} kudos, so it is retired rather than deleted. Carry on?` : `Delete “${v.name}”?`))) {
                        act(() => rpc('hr', 'kudos_value_delete', { p_id: v.id }), v.total ? 'Value retired' : 'Value deleted');
                      }
                    }}>{v.total ? 'Retire' : 'Delete'}</button>
                  </div>
                </div>
                {v.description && <p className="muted small" style={{ margin: '6px 0 0' }}>{v.description}</p>}
              </li>
            ))}
          </ul>
        )
      )}
    </Drawer>
  );
}
