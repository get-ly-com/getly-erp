import { FormEvent, useCallback, useEffect, useRef, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { focusFirst } from '@/components/admin/FormFields';
import { Banner, Section, errorText } from '@/components/admin/AdminKit';
import { featuresApi } from '@/lib/platformFeatures';
import { EMPTY_OP, FeatureName, MAX_WORDS, Op, OpForm, opProblems, opTitle, operatorApi, readInstruction, readyCount, resultLine, stateText } from '@/lib/platformOperator';
import useSubmit from '@/lib/useSubmit';
import a from '@/styles/access.module.css';
import OpFormFields from './OpFormFields';

const EXAMPLES = ['Extend trial 7 days for all UAE cleaning companies', 'Set file space to 10 GB for all paid companies'];

// Type what should happen, check the form it filled in, see exactly what would change, then approve. Undo for 30 days.
export default function Instructions() {
  const [features, setFeatures] = useState<FeatureName[]>([]);
  const [words, setWords] = useState('');
  const [form, setForm] = useState<OpForm | null>(null);
  const [pickedBy, setPickedBy] = useState<Op['picked_by']>('you');
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [error, setError] = useState('');
  const [preview, setPreview] = useState<Op | null>(null);
  const [recent, setRecent] = useState<Op[] | null>(null);
  const { busy, run } = useSubmit();
  const previewAt = useRef<HTMLDivElement>(null);

  const load = useCallback(() => operatorApi.recent().then((r) => setRecent(r)).catch((err) => setError(errorText(err))), []);
  useEffect(() => {
    load();
    featuresApi.list().then((r) => setFeatures(r.flags.map(({ key, title }) => ({ key, title })))).catch((err) => setError(errorText(err)));
  }, [load]);
  useEffect(() => { if (preview) previewAt.current?.focus(); }, [preview]);

  const read = (text: string) => run(async () => {
    setError(''); setErrors({}); setPreview(null);
    const byRules = readInstruction(text, features);
    if (byRules) { setForm(byRules); setPickedBy('rules'); return; }
    try {
      const { form: byAi, ai } = await operatorApi.readWithAi(text);
      setForm(byAi || { ...EMPTY_OP }); setPickedBy(byAi ? 'ai' : 'you');
      if (!byAi) setError(`${ai === 'on' ? 'That is not something this page can do.' : 'Those words were not understood.'} It can make trials longer, set file space, and switch features on or off. You can also fill in the form.`);
    } catch (err) { setForm({ ...EMPTY_OP }); setPickedBy('you'); setError(errorText(err)); }
  });

  const change = (patch: Partial<OpForm>) => { if (form) setForm({ ...form, ...patch }); setPreview(null); };
  const makePreview = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    const found = opProblems(form);
    setErrors(found || {});
    if (found) { focusFirst('op', found); return; }
    run(async () => {
      setError('');
      try { setPreview(await operatorApi.preview(form, words, pickedBy)); } catch (err) { setError(errorText(err)); }
    });
  };
  const approve = (op: Op) => run(async () => {
    try {
      const done = await operatorApi.approve(op);
      toast.success(resultLine(done));
      setPreview(null); setForm(null); setWords('');
      await load();
    } catch (err) { setError(errorText(err)); }
  });
  const cancel = (op: Op) => { setPreview(null); operatorApi.drop(op.id).catch(() => undefined); };
  const undo = async (op: Op) => {
    if (!(await confirmDialog(`Undo “${opTitle(op)}”? Companies changed since then are left as they are.`, { confirmLabel: 'Undo it' }))) return;
    run(async () => {
      try { toast.success(resultLine(await operatorApi.undo(op.id))); await load(); } catch (err) { setError(errorText(err)); }
    });
  };

  return (
    <div className="card stack">
      <Section title="What should happen?" line="Nothing changes until you have seen the list and approved it.">
        <form className={a.row} onSubmit={(e) => { e.preventDefault(); if (words.trim().length > 2) read(words); }}>
          <label style={{ flex: '1 1 320px' }}><span className="sr-only">Your instruction</span>
            <input value={words} maxLength={MAX_WORDS} placeholder={EXAMPLES[0]} onChange={(e) => setWords(e.target.value)} />
          </label>
          <button type="submit" className="primary" disabled={busy || words.trim().length < 3}>Read it</button>
          <button type="button" className="ghost" disabled={busy} onClick={() => { setForm({ ...EMPTY_OP }); setPickedBy('you'); setPreview(null); setError(''); }}>Fill in the form</button>
        </form>
        {!form && <div className={a.row}>{EXAMPLES.map((x) => <button key={x} type="button" className="small ghost" onClick={() => { setWords(x); read(x); }}>{x}</button>)}</div>}
        {error && <p role="alert" className="error">{error}</p>}
      </Section>

      {form && (
        <Section title="Check what it understood" line={pickedBy === 'ai' ? 'AI filled this in. Change anything that is wrong.' : 'Change anything that is wrong.'}>
          <form className="stack" onSubmit={makePreview} noValidate>
            <OpFormFields form={form} errors={errors} features={features} onChange={change} />
            <div><button type="submit" className={preview ? 'ghost' : 'primary'} disabled={busy}>See what would change</button></div>
          </form>
        </Section>
      )}

      {preview && <div ref={previewAt} tabIndex={-1}><Preview op={preview} busy={busy} onApprove={() => approve(preview)} onCancel={() => cancel(preview)} /></div>}

      <Section title="Done before">
        {!recent ? (!error && <SkeletonTable rows={2} />) : recent.length === 0 ? <p className="muted small" style={{ margin: 0 }}>Nothing yet.</p> : recent.map((op) => (
          <details key={op.id} className={a.rule}>
            <summary><strong>{opTitle(op)}</strong> <span className="muted small">{resultLine(op)} {op.approved_at && new Date(op.approved_at).toLocaleString()}</span></summary>
            <OpTable op={op} />
            {op.can_undo && <button type="button" className="small ghost" disabled={busy} onClick={() => undo(op)}>Undo</button>}
          </details>
        ))}
      </Section>
    </div>
  );
}

function Preview({ op, busy, onApprove, onCancel }: { op: Op; busy: boolean; onApprove: () => void; onCancel: () => void }) {
  const ready = readyCount(op);
  return (
    <Section title={opTitle(op)} line={ready ? `${ready} ${ready === 1 ? 'company' : 'companies'} would change.` : undefined}>
      {op.items.length === 0 && <Banner>No company matches. Check the country, trade and plan.</Banner>}
      {op.items.length > 0 && ready === 0 && <Banner>Nothing to change in the companies that match.</Banner>}
      {op.items.length > 0 && <OpTable op={op} />}
      <div className={a.row}>
        {ready > 0 && <button type="button" className="primary" disabled={busy} onClick={onApprove}>Approve for {ready} {ready === 1 ? 'company' : 'companies'}</button>}
        <button type="button" className="ghost" disabled={busy} onClick={onCancel}>Cancel</button>
      </div>
    </Section>
  );
}

function OpTable({ op }: { op: Op }) {
  return (
    <div className="table-wrap">
      <table className="table">
        <thead><tr><th scope="col">Company</th><th scope="col">Before</th><th scope="col">After</th><th scope="col">Note</th></tr></thead>
        <tbody>
          {op.items.map((i, n) => (
            <tr key={`${i.company}-${n}`}>
              <td><strong>{i.company}</strong></td><td>{stateText(op.action, i.before)}</td>
              <td>{i.state === 'skipped' || i.state === 'changed' ? <span className="muted">no change</span> : stateText(op.action, i.after)}</td>
              <td className="muted small">{i.note || (i.state === 'undone' ? 'Undone' : '')}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
