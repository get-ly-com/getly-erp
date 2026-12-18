import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import Icon from '@/components/Icon';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

export default function FieldChecklists() {
  return <AppShell><ChecklistsApp /></AppShell>;
}

const KINDS: [string, string][] = [
  ['yes_no', 'Yes / no'], ['number', 'Reading'], ['text', 'Text'], ['photo', 'Photo'], ['signature', 'Signature'], ['choice', 'Choice']
];

type Draft = {
  key: string; label: string; kind: string; required: boolean; unit: string; min_value: string; max_value: string;
  options: string; show_if_key: string; show_if_value: string;
};

let counter = 0;
const newKey = () => `n${Date.now()}${counter++}`;
const blank = (): Draft => ({ key: newKey(), label: '', kind: 'yes_no', required: true, unit: '', min_value: '', max_value: '', options: '', show_if_key: '', show_if_value: '' });

function toDrafts(steps: any[]): Draft[] {
  return steps.map((st) => ({
    key: st.id, label: st.label, kind: st.kind, required: st.required, unit: st.unit || '',
    min_value: st.min_value ?? '', max_value: st.max_value ?? '', options: (st.options || []).join(', '),
    show_if_key: st.show_if_step || '', show_if_value: st.show_if_value || ''
  }));
}

// Step-by-step checklists per job type. New jobs of that type get a copy; technicians fill it in on the job.
function ChecklistsApp() {
  const manager = !!useAccount()?.isManager;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [typeId, setTypeId] = useState('');
  const [steps, setSteps] = useState<Draft[]>([]);
  const [active, setActive] = useState(true);
  const { busy, run } = useSubmit();

  const pickType = (types: any[], id: string) => {
    const jt = types.find((row) => row.id === id) || types[0];
    setTypeId(jt?.id || '');
    setSteps(toDrafts(jt?.steps || []));
    setActive(jt?.template_id ? jt.template_active : true);
  };

  const load = async (keep = typeId) => {
    try {
      const next = await rpc('field', 'cl_templates');
      setData(next);
      pickType(next.job_types, keep);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(''); }, []);

  const update = (index: number, patch: Partial<Draft>) => setSteps((list) => list.map((row, i) => (i === index ? { ...row, ...patch } : row)));
  const move = (index: number, by: number) => setSteps((list) => {
    const target = index + by;
    if (target < 0 || target >= list.length) return list;
    const next = [...list];
    [next[index], next[target]] = [next[target], next[index]];
    return next;
  });
  const remove = (index: number) => setSteps((list) => {
    const gone = list[index].key;
    return list.filter((_, i) => i !== index).map((row) => (row.show_if_key === gone ? { ...row, show_if_key: '', show_if_value: '' } : row));
  });

  const save = () => run(async () => {
    try {
      const payload = steps.map((row, index) => {
        const parentIndex = steps.findIndex((p) => p.key === row.show_if_key);
        const validParent = parentIndex >= 0 && parentIndex < index;
        return {
          key: row.key, label: row.label, kind: row.kind, required: row.required, unit: row.unit,
          min_value: String(row.min_value), max_value: String(row.max_value),
          options: row.options.split(',').map((o) => o.trim()).filter(Boolean),
          show_if_key: validParent ? row.show_if_key : '', show_if_value: validParent ? row.show_if_value : ''
        };
      });
      await rpc('field', 'cl_save_template', { p_job_type: typeId, p_data: { active, steps: payload } });
      toast.success('Checklist saved', { detail: 'New jobs of this type get these steps' });
      await load(typeId);
    } catch (err: any) {
      toast.error('The checklist didn’t save', { detail: err.message });
    }
  });

  const types: any[] = data?.job_types || [];
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head">
        <div>
          <h1>Job checklists</h1>
          <p className="muted">Steps a technician must work through on each job type. A job can’t be completed until its required steps are done.</p>
        </div>
      </div>

      <ErrorNotice message={error} onRetry={() => load()} />

      {!data ? (error ? null : <SkeletonTable rows={4} columns={3} />) : types.length === 0 ? (
        <div className="card"><EmptyState icon="check" title="No job types yet" line="Add job types in Field settings, then build their checklists here." /></div>
      ) : (
        <section className={`card ${s.panel}`}>
          <div style={{ display: 'flex', gap: 12, alignItems: 'end', flexWrap: 'wrap' }}>
            <label style={{ display: 'grid', gap: 4 }}>
              <span>Job type</span>
              <select value={typeId} onChange={(e) => pickType(types, e.target.value)}>
                {types.map((jt) => <option key={jt.id} value={jt.id}>{jt.name}{jt.steps.length ? ` (${jt.steps.length} steps)` : ''}</option>)}
              </select>
            </label>
            <label style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
              <input type="checkbox" checked={active} disabled={!manager} onChange={(e) => setActive(e.target.checked)} /> Use on new jobs
            </label>
          </div>

          {steps.length === 0 && <p className="muted">No steps yet.{manager ? ' Add the first one below.' : ''}</p>}
          <ol style={{ display: 'grid', gap: 12, paddingLeft: 20 }}>
            {steps.map((row, index) => {
              const earlier = steps.slice(0, index).filter((p) => p.label.trim());
              const parent = steps.find((p) => p.key === row.show_if_key);
              return (
                <li key={row.key} style={{ display: 'grid', gap: 6 }}>
                  <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
                    <input aria-label="Step" placeholder="What to do or check" maxLength={200} value={row.label} disabled={!manager}
                      onChange={(e) => update(index, { label: e.target.value })} style={{ flex: 1, minWidth: 180 }} />
                    <select aria-label="Answer type" value={row.kind} disabled={!manager} onChange={(e) => update(index, { kind: e.target.value })}>
                      {KINDS.map(([value, label]) => <option key={value} value={value}>{label}</option>)}
                    </select>
                    <label style={{ display: 'flex', gap: 4, alignItems: 'center' }}>
                      <input type="checkbox" checked={row.required} disabled={!manager} onChange={(e) => update(index, { required: e.target.checked })} /> Required
                    </label>
                    {manager && (
                      <>
                        <button className="small ghost" aria-label="Move up" disabled={index === 0} onClick={() => move(index, -1)}>Up</button>
                        <button className="small ghost" aria-label="Move down" disabled={index === steps.length - 1} onClick={() => move(index, 1)}>Down</button>
                        <button className="small ghost" aria-label="Remove step" onClick={() => remove(index)}><Icon name="trash" size={14} /></button>
                      </>
                    )}
                  </div>
                  {row.kind === 'number' && (
                    <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                      <input aria-label="Unit" placeholder="Unit, e.g. bar" maxLength={20} value={row.unit} disabled={!manager} onChange={(e) => update(index, { unit: e.target.value })} style={{ width: 120 }} />
                      <input aria-label="Lowest" type="number" step="any" placeholder="Lowest" value={row.min_value} disabled={!manager} onChange={(e) => update(index, { min_value: e.target.value })} style={{ width: 100 }} />
                      <input aria-label="Highest" type="number" step="any" placeholder="Highest" value={row.max_value} disabled={!manager} onChange={(e) => update(index, { max_value: e.target.value })} style={{ width: 100 }} />
                    </div>
                  )}
                  {row.kind === 'choice' && (
                    <input aria-label="Choices" placeholder="Choices, separated by commas" value={row.options} disabled={!manager} onChange={(e) => update(index, { options: e.target.value })} />
                  )}
                  {index > 0 && (
                    <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
                      <span className="muted">Show</span>
                      <select aria-label="Show when" value={row.show_if_key} disabled={!manager} onChange={(e) => update(index, { show_if_key: e.target.value, show_if_value: '' })}>
                        <option value="">always</option>
                        {earlier.map((p) => <option key={p.key} value={p.key}>when “{p.label}” is</option>)}
                      </select>
                      {parent && (parent.kind === 'yes_no' || parent.kind === 'choice' ? (
                        <select aria-label="Answer" value={row.show_if_value} disabled={!manager} onChange={(e) => update(index, { show_if_value: e.target.value })}>
                          <option value="">pick an answer</option>
                          {(parent.kind === 'yes_no' ? ['yes', 'no'] : parent.options.split(',').map((o) => o.trim()).filter(Boolean))
                            .map((o) => <option key={o} value={o}>{o}</option>)}
                        </select>
                      ) : (
                        <input aria-label="Answer" placeholder="Answer" value={row.show_if_value} disabled={!manager} onChange={(e) => update(index, { show_if_value: e.target.value })} />
                      ))}
                    </div>
                  )}
                </li>
              );
            })}
          </ol>

          {manager && (
            <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
              <button className="small" onClick={() => setSteps((list) => [...list, blank()])}><Icon name="plus" size={14} /> Add step</button>
              <button className="primary" disabled={busy || !typeId} onClick={save}>Save checklist</button>
            </div>
          )}
          <p className="muted" style={{ marginBottom: 0 }}>Changes apply to new jobs. Jobs that already have a checklist keep their copy.</p>
        </section>
      )}
    </div>
  );
}
