import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import { CONTROL_STATE, Card, GovPage, Loading, Meter, Pill, confirmDelete, day, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import type { ComplianceData, Control, Framework, Item } from '@/lib/governance';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Compliance() {
  return <AppShell><ComplianceApp /></AppShell>;
}

type Filter = 'all' | 'gaps' | 'work' | 'met' | 'na';
const TITLE = 'Frameworks';
const LINE = 'The standards you work to, item by item, and which of your controls covers each one. An item counts as ready when a control behind it is working.';

function ComplianceApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const isManager = !!account?.isManager;
  const { data, error, reload } = useRpc<ComplianceData>('compliance');
  const [current, setCurrent] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const [editing, setEditing] = useState<Item | null>(null);
  const [adding, setAdding] = useState(false);
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (data && (!current || !data.frameworks.some((f) => f.id === current))) setCurrent(data.frameworks[0]?.id || '');
  }, [data, current]);

  const controls = useMemo(() => new Map((data?.controls || []).map((c) => [c.id, c])), [data]);
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const fw = data.frameworks.find((f) => f.id === current);
  const statusOf = (i: Item) => {
    if (!i.applicable) return 'na';
    const mine = i.controls.map((id) => controls.get(id)).filter((c) => c && c.status === 'active') as Control[];
    if (!mine.length) return 'gaps';
    return mine.some((c) => c.state === 'effective') ? 'met' : 'work';
  };
  const items = data.items.filter((i) => i.framework_id === current);
  const shown = items.filter((i) => filter === 'all' || statusOf(i) === filter);
  const sections = Array.from(new Set(shown.map((i) => i.section)));
  const notAdopted = data.library.filter((l) => !l.adopted);

  const adopt = (key: string, name: string) => run(async () => {
    try {
      const id = await rpc<string>('grc', 'adopt_framework', { p_key: key });
      toast.success(`${name} added`, { detail: 'Controls Get-ly can check for itself are already mapped.' });
      setAdding(false);
      setCurrent(id);
      reload();
    } catch (err: any) { toast.error('Couldn’t add it', { detail: err.message }); }
  });

  const remove = (f: Framework) => {
    if (!confirmDelete(`${f.name} and its item notes`)) return;
    run(async () => {
      try {
        await rpc('grc', 'delete_record', { p_kind: 'framework', p_id: f.id });
        toast.success(`${f.name} removed`, { detail: 'Your controls and evidence are kept.' });
        setCurrent('');
        reload();
      } catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
    });
  };

  const actions = isManager && notAdopted.length > 0 ? <button className="primary" onClick={() => setAdding(true)}>Add a framework</button> : undefined;

  return (
    <GovPage title={TITLE} line={LINE} actions={actions}>
      {data.frameworks.length === 0 ? (
        <div className="card">
          <EmptyState icon="check" title="Pick a framework to work towards" line={isManager ? 'Start with SOC 2 if customers ask for it, ISO 27001 for an international certificate, or the privacy basics if you hold customer data.' : 'An owner or admin can add one.'}
            action={isManager ? { label: 'Add a framework', onClick: () => setAdding(true) } : undefined} />
        </div>
      ) : (
        <>
          <div className={g.grid3}>
            {data.frameworks.map((f) => (
              <button key={f.id} type="button" className={`card always ${g.framework}`} style={{ textAlign: 'left', outline: f.id === current ? '2px solid var(--accent)' : undefined }} onClick={() => setCurrent(f.id)}>
                <div className={g.frameworkHead}><strong>{f.name}</strong><span className={g.big}>{f.pct}%</span></div>
                <Meter pct={f.pct} label={`${f.name} readiness`} />
                <div className={g.split}><span><b>{f.met}</b> ready</span><span><b>{f.partial}</b> need work</span><span><b>{f.gaps}</b> gaps</span></div>
                {f.target_date && <span className="muted small">Target {day(f.target_date)}</span>}
              </button>
            ))}
          </div>

          {fw && (
            <Card title={fw.name} aside={<>{fw.publisher}{fw.source_url && <> · <a href={fw.source_url} target="_blank" rel="noreferrer">Source</a></>}</>}>
              <p className="muted small" style={{ marginTop: 0 }}>{fw.about}</p>
              <span className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'requirement' : 'requirements'} shown</span>
              <div className="report-filters" style={{ justifyContent: 'space-between' }}>
                <Segmented<Filter> label="Show requirements" value={filter} onChange={setFilter} options={[
                  { value: 'all', label: `All (${items.length})` },
                  { value: 'gaps', label: `No control (${items.filter((i) => statusOf(i) === 'gaps').length})` },
                  { value: 'work', label: `Needs work (${items.filter((i) => statusOf(i) === 'work').length})` },
                  { value: 'met', label: `Ready (${items.filter((i) => statusOf(i) === 'met').length})` },
                  { value: 'na', label: `Not applicable (${items.filter((i) => statusOf(i) === 'na').length})` }
                ]} />
                <span className={g.actions}>
                  {canEdit && <TargetDate fw={fw} onSaved={reload} />}
                  {isManager && <button className="small ghost" disabled={busy} onClick={() => remove(fw)}>Remove</button>}
                </span>
              </div>
              {shown.length === 0
                ? <EmptyState compact tone={filter === 'gaps' ? 'done' : 'plain'} icon="check" title={filter === 'gaps' ? 'Every item has a control' : 'Nothing here'} line="Try another filter." action={{ label: 'Show all', onClick: () => setFilter('all') }} />
                : (
                  <div className="table-wrap">
                    <table>
                      <thead><tr><th>Item</th><th>Controls</th><th>Status</th><th /></tr></thead>
                      <tbody>
                        {sections.map((s) => [
                          <tr key={`s-${s}`}><td colSpan={4} className="muted small" style={{ background: 'var(--surface-2)', fontWeight: 600 }}>{s}</td></tr>,
                          ...shown.filter((i) => i.section === s).map((i) => {
                            const st = statusOf(i);
                            return (
                              <tr key={i.id}>
                                <td className="wrap"><span className={g.chipRef}>{i.ref}</span> {i.title}{!i.applicable && i.note && <div className="muted small">{i.note}</div>}</td>
                                <td className="wrap">
                                  <div className={g.items}>
                                    {i.controls.map((id) => controls.get(id)).filter(Boolean).map((c) => (
                                      <Link key={c!.id} href={`/dashboard/governance/controls?id=${c!.id}`} className="small">
                                        <Pill tone={CONTROL_STATE[c!.state]?.tone || 'muted'}>{c!.title}</Pill>
                                      </Link>
                                    ))}
                                  </div>
                                </td>
                                <td>{st === 'met' ? <Pill tone="good">Ready</Pill> : st === 'work' ? <Pill tone="warn">Needs work</Pill> : st === 'na' ? <Pill tone="muted">Not applicable</Pill> : <Pill tone="bad">No control</Pill>}</td>
                                <td className="row-actions">{canEdit && <button className="small" onClick={() => setEditing(i)}>Edit</button>}</td>
                              </tr>
                            );
                          })
                        ])}
                      </tbody>
                    </table>
                  </div>
                )}
            </Card>
          )}
        </>
      )}

      {adding && (
        <Modal title="Add a framework" onClose={() => setAdding(false)}>
          <ul className={g.list}>
            {notAdopted.map((l) => (
              <li key={l.key}>
                <div className={g.grow}><strong>{l.name}</strong><span className="muted small">{l.publisher} · {l.items} items. {l.about}</span></div>
                <button className="primary small" disabled={busy} onClick={() => adopt(l.key, l.name)}>Add</button>
              </li>
            ))}
          </ul>
          <div className="form-actions"><button type="button" onClick={() => setAdding(false)}>Close</button></div>
        </Modal>
      )}
      {editing && <ItemForm item={editing} controls={data.controls.filter((c) => c.status === 'active')} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); reload(); }} />}
    </GovPage>
  );
}

function TargetDate({ fw, onSaved }: { fw: Framework; onSaved: () => void }) {
  const [value, setValue] = useState(fw.target_date || '');
  useEffect(() => setValue(fw.target_date || ''), [fw]);
  const save = async (v: string) => {
    setValue(v);
    try {
      await rpc('grc', 'save_framework', { p_id: fw.id, p_data: { target_date: v } });
      toast.success(v ? `Target date set to ${day(v)}` : 'Target date cleared');
      onSaved();
    } catch (err: any) { toast.error('Couldn’t save the date', { detail: err.message }); }
  };
  return <label className="small" style={{ display: 'flex', gap: 6, alignItems: 'center' }}>Target<input type="date" value={value} onChange={(e) => save(e.target.value)} /></label>;
}

function ItemForm({ item, controls, onClose, onSaved }: { item: Item; controls: Control[]; onClose: () => void; onSaved: () => void }) {
  const [applicable, setApplicable] = useState(item.applicable);
  const [note, setNote] = useState(item.note);
  const [picked, setPicked] = useState<string[]>(item.controls);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const toggle = (id: string) => setPicked((now) => (now.includes(id) ? now.filter((x) => x !== id) : [...now, id]));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'save_item', { p_id: item.id, p_data: { applicable, note, controls: picked } });
        toast.success('Saved');
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`${item.ref} ${item.title}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label className={g.check}><input type="checkbox" checked={applicable} onChange={(e) => setApplicable(e.target.checked)} /> This applies to us</label>
        <label>{applicable ? 'Notes' : 'Why it doesn’t apply'}<textarea maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} placeholder={applicable ? 'Anything an auditor should know' : 'For example: we have no offices, everyone works remotely'} /></label>
        {applicable && (
          <div>
            <span className="small">Controls that cover this</span>
            <div className={g.checks}>
              {controls.length === 0 && <span className="muted small">No controls yet. Add them on the Controls and evidence page.</span>}
              {controls.map((c) => (
                <label key={c.id}><input type="checkbox" checked={picked.includes(c.id)} onChange={() => toggle(c.id)} /> <span>{c.title} <span className="muted">· {CONTROL_STATE[c.state]?.label}</span></span></label>
              ))}
            </div>
          </div>
        )}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
      </form>
    </Modal>
  );
}
