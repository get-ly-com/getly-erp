import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { FormEvent, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { GovPage, Loading, Pill, Stat, confirmDelete, day, daysFrom, dueText, num, useRpc, openRow, ListFilter, hasText } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { COUNTRIES, countryName } from '@/lib/governance';
import type { Gov, GovEntity } from '@/lib/governance';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Entities() {
  return <AppShell><EntitiesApp /></AppShell>;
}

const ROLE: Record<string, string> = { director: 'Director', chair: 'Chair', secretary: 'Secretary', ceo: 'Chief executive', cfo: 'Finance director', other: 'Other' };
const TITLE = 'Entities';
const LINE = 'Every company in the group: where it is registered, who its directors are and who owns it.';

function EntitiesApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Gov>('governance');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<GovEntity | 'new' | null>(null);
  const [q, setQ] = useState('');
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const open = data.entities.find((e) => e.id === openId) || null;
  const live = data.entities.filter((e) => e.status !== 'dissolved');
  const directors = new Set(live.flatMap((e) => e.officers.filter((o) => o.current && ['director', 'chair'].includes(o.role)).map((o) => o.name.toLowerCase())));
  const shownEntities = data.entities.filter((e) => hasText(q, e.name, countryName(e.country), e.registration_no, e.legal_form));
  const due = data.dates.filter((d) => !d.done_on);

  return (
    <GovPage title={TITLE} line={LINE} actions={canEdit ? <button className="primary" onClick={() => setEditing('new')}>Add entity</button> : undefined}>
      <div className="stats">
        <Stat label="Companies" value={live.length} note={`${live.filter((e) => e.status === 'dormant').length} dormant`} />
        <Stat label="Countries" value={new Set(live.map((e) => e.country)).size} note={Array.from(new Set(live.map((e) => countryName(e.country)))).join(', ') || '-'} />
        <Stat label="Directors" value={directors.size} note="Across all companies" />
        <Stat label="Filings due" value={due.filter((d) => (daysFrom(d.due_on) ?? 999) <= 90).length} note="In the next 90 days" href="/saas/governance/dates" />
      </div>

      <div className="card table-wrap">
        {data.entities.length === 0 ? (
          <EmptyState icon="company" title="No entities yet" line="Add your company with its registration number, directors and shareholders." action={canEdit ? { label: 'Add entity', onClick: () => setEditing('new') } : undefined} />
        ) : (
          <>
          {data.entities.length > 5 && <ListFilter q={q} onQ={setQ} placeholder="Search by name, country or registration" shown={shownEntities.length} noun="companies" />}
          {shownEntities.length === 0 ? <EmptyState compact icon="search" title="No companies match" line="Check the spelling or search the registration number." action={{ label: 'Clear search', onClick: () => setQ('') }} /> : (
          <table>
            <thead><tr><th>Name</th><th className={g.phoneHide}>Country</th><th className={g.phoneHide}>Registration</th><th className={g.phoneHide}>Directors</th><th className={g.phoneHide}>Owned by</th><th>Status</th></tr></thead>
            <tbody>
              {shownEntities.map((e) => (
                <tr key={e.id} {...openRow(() => setOpenId(e.id))}>
                  <td className="wrap"><strong>{e.name}</strong><div className="muted small">{e.legal_form}{e.parent ? ` · part of ${e.parent}` : ''}</div></td>
                  <td className={g.phoneHide}>{countryName(e.country)}</td>
                  <td className={g.phoneHide}>{e.registration_no || '-'}{e.incorporated_on && <div className="muted small">Since {day(e.incorporated_on)}</div>}</td>
                  <td className={`${g.phoneHide} num`}>{e.officers.filter((o) => o.current && ['director', 'chair'].includes(o.role)).length}</td>
                  <td className={`${g.phoneHide} wrap`}>{e.shareholders.slice(0, 2).map((s) => `${s.holder} ${num(s.pct, 1)}%`).join(', ') || '-'}{e.shareholders.length > 2 && <span className="muted"> and {e.shareholders.length - 2} more</span>}</td>
                  <td><Pill tone={e.status === 'active' ? 'good' : e.status === 'dormant' ? 'muted' : 'bad'}>{e.status === 'active' ? 'Active' : e.status === 'dormant' ? 'Dormant' : 'Dissolved'}</Pill></td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
          </>
        )}
      </div>

      <Drawer open={!!open} title={open?.name || ''} subtitle={open ? `${open.legal_form || 'Company'}, ${countryName(open.country)}` : ''} width={620} onClose={() => setOpenId(null)}
        footer={open && canEdit ? <button onClick={() => setEditing(open)}>Edit</button> : undefined}>
        {open && <EntityDetail entity={open} data={data} canEdit={canEdit} onChanged={reload} />}
      </Drawer>

      {editing && <EntityForm entity={editing === 'new' ? null : editing} entities={data.entities} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); reload(); setOpenId(id); }} onDeleted={() => { setEditing(null); setOpenId(null); reload(); }} />}
    </GovPage>
  );
}

function EntityDetail({ entity, data, canEdit, onChanged }: { entity: GovEntity; data: Gov; canEdit: boolean; onChanged: () => void }) {
  const [officer, setOfficer] = useState<GovEntity['officers'][number] | 'new' | null>(null);
  const [holder, setHolder] = useState<GovEntity['shareholders'][number] | 'new' | null>(null);
  const dates = data.dates.filter((d) => d.entity_id === entity.id && !d.done_on);
  const total = entity.shareholders.reduce((a, s) => a + Number(s.shares), 0);
  return (
    <div>
      <div className={g.section}>
        <dl className={g.kv}>
          <div><dt>Registration number</dt><dd>{entity.registration_no || '-'}</dd></div>
          <div><dt>Tax number</dt><dd>{entity.tax_id || '-'}</dd></div>
          <div><dt>Incorporated</dt><dd>{day(entity.incorporated_on)}</dd></div>
          <div><dt>Year end</dt><dd>{new Date(`2000-${entity.year_end}T00:00:00`).toLocaleDateString('en-US', { month: 'long', day: 'numeric' })}</dd></div>
          <div><dt>Registered address</dt><dd>{entity.address || '-'}</dd></div>
          {entity.parent && <div><dt>Parent company</dt><dd>{entity.parent}</dd></div>}
        </dl>
        {entity.notes && <p className={g.text}>{entity.notes}</p>}
      </div>

      <div className={g.section}>
        <h4>Directors and officers {canEdit && <button className="small" onClick={() => setOfficer('new')}>Add</button>}</h4>
        {entity.officers.length === 0 ? <span className="muted small">None recorded.</span> : (
          <ul className={g.list}>
            {entity.officers.map((o) => (
              <li key={o.id}>
                <div className={g.grow}><strong>{o.name}</strong><span className="muted small">{ROLE[o.role]} · appointed {day(o.appointed_on)}{o.ceased_on ? `, left ${day(o.ceased_on)}` : ''}{o.email ? ` · ${o.email}` : ''}</span></div>
                <span className={g.actions}>{!o.current && <Pill tone="muted">Former</Pill>}{canEdit && <button className="link small" onClick={() => setOfficer(o)}>Edit</button>}</span>
              </li>
            ))}
          </ul>
        )}
      </div>

      <div className={g.section}>
        <h4>Shareholders {canEdit && <button className="small" onClick={() => setHolder('new')}>Add</button>}</h4>
        {entity.shareholders.length === 0 ? <span className="muted small">None recorded.</span> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Holder</th><th>Class</th><th className="num">Shares</th><th className="num">Share</th><th /></tr></thead>
              <tbody>
                {entity.shareholders.map((s) => (
                  <tr key={s.id}>
                    <td className="wrap">{s.holder}{s.holder_entity_id && <div className="muted small">Group company</div>}</td>
                    <td>{s.share_class}</td>
                    <td className="num">{num(s.shares)}</td>
                    <td className="num">{num(s.pct, 2)}%</td>
                    <td className="row-actions">{canEdit && <button className="link small" onClick={() => setHolder(s)}>Edit</button>}</td>
                  </tr>
                ))}
                <tr><td colSpan={2} className="muted">Total</td><td className="num"><strong>{num(total)}</strong></td><td className="num"><strong>100%</strong></td><td /></tr>
              </tbody>
            </table>
          </div>
        )}
      </div>

      <div className={g.section}>
        <h4>Coming up <Link className="small" href="/saas/governance/dates">All key dates</Link></h4>
        {dates.length === 0 ? <span className="muted small">No filings or renewals recorded.</span> : (
          <ul className={g.list}>{dates.map((d) => <li key={d.id}><span>{d.title}</span><Pill tone={(daysFrom(d.due_on) ?? 0) < 0 ? 'bad' : 'warn'}>{day(d.due_on)} · {dueText(d.due_on)}</Pill></li>)}</ul>
        )}
      </div>

      {officer && <OfficerForm entity={entity.id} officer={officer === 'new' ? null : officer} onClose={() => setOfficer(null)} onSaved={() => { setOfficer(null); onChanged(); }} />}
      {holder && <HolderForm entity={entity} entities={data.entities} holder={holder === 'new' ? null : holder} onClose={() => setHolder(null)} onSaved={() => { setHolder(null); onChanged(); }} />}
    </div>
  );
}

function EntityForm({ entity, entities, onClose, onSaved, onDeleted }: { entity: GovEntity | null; entities: GovEntity[]; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void }) {
  const account = useAccount();
  const [form, setForm] = useState({
    name: entity?.name || '', legal_form: entity?.legal_form || '', country: entity?.country || 'US', registration_no: entity?.registration_no || '',
    tax_id: entity?.tax_id || '', incorporated_on: entity?.incorporated_on || '', address: entity?.address || '', year_end: entity?.year_end || '12-31',
    parent_id: entity?.parent_id || '', status: entity?.status || 'active', notes: entity?.notes || ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { const id = await rpc<string>('grc', 'save_entity', { p_id: entity?.id || null, p_data: form }); toast.success(entity ? 'Saved' : 'Entity added'); onSaved(id); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!entity || !confirmDelete(`${entity.name} with its directors, shareholders and key dates`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_record', { p_kind: 'entity', p_id: entity.id }); toast.success('Entity deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={entity ? 'Edit entity' : 'Add entity'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Legal name<input required maxLength={200} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
        <div className="form-grid">
          <label>Type<input maxLength={80} value={form.legal_form} onChange={(e) => set('legal_form', e.target.value)} placeholder="e.g. Private limited company" /></label>
          <label>Country<select value={form.country} onChange={(e) => set('country', e.target.value)}>{COUNTRIES.map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Registration number<input maxLength={60} value={form.registration_no} onChange={(e) => set('registration_no', e.target.value)} /></label>
          <label>Tax number<input maxLength={60} value={form.tax_id} onChange={(e) => set('tax_id', e.target.value)} /></label>
          <label>Incorporated<input type="date" value={form.incorporated_on} onChange={(e) => set('incorporated_on', e.target.value)} /></label>
          <label>Year end (MM-DD)<input pattern="(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])" value={form.year_end} onChange={(e) => set('year_end', e.target.value)} /></label>
          <label>Parent company<select value={form.parent_id} onChange={(e) => set('parent_id', e.target.value)}><option value="">None</option>{entities.filter((x) => x.id !== entity?.id).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></label>
          <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}><option value="active">Active</option><option value="dormant">Dormant</option><option value="dissolved">Dissolved</option></select></label>
        </div>
        <label>Registered address<textarea maxLength={500} value={form.address} onChange={(e) => set('address', e.target.value)} /></label>
        <label>Notes<textarea maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {entity && account?.isManager && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}

function OfficerForm({ entity, officer, onClose, onSaved }: { entity: string; officer: GovEntity['officers'][number] | null; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ name: officer?.name || '', role: officer?.role || 'director', email: officer?.email || '', appointed_on: officer?.appointed_on || '', ceased_on: officer?.ceased_on || '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'save_officer', { p_entity: entity, p_id: officer?.id || null, p_data: form }); toast.success('Saved'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!officer || !confirmDelete(officer.name)) return;
    run(async () => { try { await rpc('grc', 'delete_record', { p_kind: 'officer', p_id: officer.id }); onSaved(); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title={officer ? 'Edit director or officer' : 'Add director or officer'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Role<select value={form.role} onChange={(e) => set('role', e.target.value)}>{Object.entries(ROLE).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Email<input type="email" maxLength={200} value={form.email} onChange={(e) => set('email', e.target.value)} /></label>
          <label>Appointed<input type="date" value={form.appointed_on} onChange={(e) => set('appointed_on', e.target.value)} /></label>
          <label>Left<input type="date" value={form.ceased_on} onChange={(e) => set('ceased_on', e.target.value)} /></label>
        </div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {officer && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}

function HolderForm({ entity, entities, holder, onClose, onSaved }: { entity: GovEntity; entities: GovEntity[]; holder: GovEntity['shareholders'][number] | null; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ holder: holder?.holder || '', holder_entity_id: holder?.holder_entity_id || '', share_class: holder?.share_class || 'Ordinary', shares: holder ? String(holder.shares) : '', since: holder?.since || '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { await rpc('grc', 'save_shareholder', { p_entity: entity.id, p_id: holder?.id || null, p_data: form }); toast.success('Saved', { detail: 'Percentages are worked out from the number of shares.' }); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!holder || !confirmDelete(`${holder.holder}’s holding`)) return;
    run(async () => { try { await rpc('grc', 'delete_record', { p_kind: 'shareholder', p_id: holder.id }); onSaved(); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title={holder ? 'Edit shareholding' : 'Add shareholder'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>A company in the group<select value={form.holder_entity_id} onChange={(e) => set('holder_entity_id', e.target.value)}><option value="">No, a person or outside company</option>{entities.filter((x) => x.id !== entity.id).map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></label>
        {!form.holder_entity_id && <label>Holder<input required maxLength={200} value={form.holder} onChange={(e) => set('holder', e.target.value)} /></label>}
        <div className="form-grid">
          <label>Share class<input maxLength={60} value={form.share_class} onChange={(e) => set('share_class', e.target.value)} /></label>
          <label>Number of shares<input required type="number" min="0" step="any" value={form.shares} onChange={(e) => set('shares', e.target.value)} /></label>
          <label>Held since<input type="date" value={form.since} onChange={(e) => set('since', e.target.value)} /></label>
        </div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {holder && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}
