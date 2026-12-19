import { ChangeEvent, useEffect, useState } from 'react';
import { useAccount } from '@/components/AppShell';
import Icon from '@/components/Icon';
import { toast } from '@/components/Toast';
import { uploadJobFile } from '@/components/FieldParts';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/field.module.css';

type Step = {
  id: string; position: number; label: string; kind: string; required: boolean; unit: string | null;
  min_value: number | null; max_value: number | null; options: string[]; answer: string | null;
  out_of_range: boolean; visible: boolean;
};

// Step-by-step checklist from the job type's template. Required steps must be answered before the job can be completed.
export default function JobChecklist({ jobId, editable, onChanged }: { jobId: string; editable: boolean; onChanged?: () => void }) {
  const manager = !!useAccount()?.isManager;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc('field', 'cl_job', { p_job: jobId }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, [jobId]);

  if (error) return <section className={`card ${s.panel}`}><p className="muted" style={{ margin: 0 }}>Checklist didn’t load: {error}</p></section>;
  if (!data) return null;
  const checklist = data.checklist;
  const open = editable && !['completed', 'cancelled'].includes(data.job_status);

  if (!checklist) {
    if (!data.can_attach || !open) return null;
    const attach = () => run(async () => {
      try {
        setData(await rpc('field', 'cl_attach', { p_job: jobId }));
        onChanged?.();
      } catch (err: any) {
        toast.error('The checklist wasn’t added', { detail: err.message });
      }
    });
    return (
      <section className={`card ${s.panel}`} aria-labelledby="steps">
        <div className={s.panelHead}><h2 id="steps"><Icon name="check" size={16} /> Job steps</h2></div>
        <p className="muted" style={{ marginTop: 0 }}>This job type has a step-by-step checklist.</p>
        <button className="small" disabled={busy} onClick={attach}>Add checklist</button>
      </section>
    );
  }

  const save = (step: Step, value: string) => run(async () => {
    try {
      const next = await rpc('field', 'cl_answer', { p_step: step.id, p_value: value });
      setData(next);
      const saved = next.checklist?.steps?.find((row: Step) => row.id === step.id);
      if (saved?.out_of_range) toast.error('Reading out of range', { detail: `${step.label}: ${value}${step.unit ? ` ${step.unit}` : ''}` });
      onChanged?.();
    } catch (err: any) {
      toast.error('The answer didn’t save', { detail: err.message });
    }
  });

  const override = () => run(async () => {
    const reason = window.prompt('Why can this job close without the checklist?');
    if (!reason) return;
    try {
      setData(await rpc('field', 'cl_override', { p_job: jobId, p_reason: reason }));
      toast.success('Checklist skipped', { detail: 'The job can now be completed' });
      onChanged?.();
    } catch (err: any) {
      toast.error('Not skipped', { detail: err.message });
    }
  });

  const steps: Step[] = (checklist.steps || []).filter((row: Step) => row.visible);
  return (
    <section className={`card ${s.panel}`} aria-labelledby="steps">
      <div className={s.panelHead}>
        <h2 id="steps"><Icon name="check" size={16} /> Job steps</h2>
        {checklist.missing > 0
          ? <span className="badge waiting">{checklist.missing} required left</span>
          : <span className="badge active">Ready to complete</span>}
      </div>
      {checklist.override_at && <p className="muted" style={{ marginTop: 0 }}>Skipped by a manager: {checklist.override_reason}</p>}
      <ol style={{ display: 'grid', gap: 12, margin: 0, paddingLeft: 20 }}>
        {steps.map((step) => (
          <li key={step.id}>
            <div style={{ display: 'flex', gap: 6, alignItems: 'baseline', flexWrap: 'wrap' }}>
              <strong>{step.label}</strong>
              {step.required && <span className="muted">(required)</span>}
              {step.out_of_range && <span className="badge overdue">Out of range</span>}
            </div>
            <StepInput step={step} jobId={jobId} disabled={!open || busy} onSave={(value) => save(step, value)} />
          </li>
        ))}
      </ol>
      {manager && open && checklist.missing > 0 && !checklist.override_at && (
        <button className="small ghost" style={{ marginTop: 12 }} disabled={busy} onClick={override}>Skip checklist (manager)</button>
      )}
    </section>
  );
}

function StepInput({ step, jobId, disabled, onSave }: { step: Step; jobId: string; disabled: boolean; onSave: (value: string) => void }) {
  const [text, setText] = useState(step.answer || '');
  useEffect(() => { setText(step.answer || ''); }, [step.answer]);
  const blur = () => { if (text.trim() !== (step.answer || '')) onSave(text); };

  if (step.kind === 'yes_no' || step.kind === 'choice') {
    const options = step.kind === 'yes_no' ? ['yes', 'no'] : step.options;
    return (
      <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', marginTop: 4 }}>
        {options.map((option) => (
          <button key={option} type="button" className={`small${step.answer === option ? ' primary' : ''}`} aria-pressed={step.answer === option}
            disabled={disabled} onClick={() => onSave(step.answer === option ? '' : option)}>
            {step.kind === 'yes_no' ? (option === 'yes' ? 'Yes' : 'No') : option}
          </button>
        ))}
      </div>
    );
  }
  if (step.kind === 'number') {
    const range = step.min_value != null || step.max_value != null ? `Expected ${step.min_value ?? 'any'} to ${step.max_value ?? 'any'}` : '';
    return (
      <div style={{ display: 'flex', gap: 6, alignItems: 'center', marginTop: 4 }}>
        <input type="number" inputMode="decimal" step="any" aria-label={step.label} value={text} disabled={disabled}
          onChange={(e) => setText(e.target.value)} onBlur={blur} style={{ maxWidth: 140 }} />
        {step.unit && <span>{step.unit}</span>}
        {range && <span className="muted">{range}</span>}
      </div>
    );
  }
  if (step.kind === 'photo') {
    const pick = async (event: ChangeEvent<HTMLInputElement>) => {
      const file = event.target.files?.[0];
      event.target.value = '';
      if (!file) return;
      if (!file.type.startsWith('image/')) return toast.error('Choose a picture');
      try {
        const extension = (file.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '').slice(0, 5) || 'jpg';
        onSave(await uploadJobFile(jobId, file, extension, 'step'));
      } catch (err: any) {
        toast.error('The picture didn’t upload', { detail: err.message });
      }
    };
    return (
      <div style={{ display: 'flex', gap: 6, alignItems: 'center', marginTop: 4 }}>
        {step.answer ? <span className="badge active">Photo added</span> : null}
        <label className="button small">
          {step.answer ? 'Replace photo' : 'Take photo'}
          <input type="file" accept="image/*" capture="environment" hidden disabled={disabled} onChange={pick} />
        </label>
        {step.answer && <button className="small ghost" disabled={disabled} onClick={() => onSave('')}>Remove</button>}
      </div>
    );
  }
  return (
    <input aria-label={step.label} placeholder={step.kind === 'signature' ? 'Name of the person signing' : 'Answer'} maxLength={2000}
      value={text} disabled={disabled} onChange={(e) => setText(e.target.value)} onBlur={blur} style={{ marginTop: 4, width: '100%' }} />
  );
}
