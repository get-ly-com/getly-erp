import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { SelectField, TextField, focusFirst } from '@/components/admin/FormFields';
import { today } from '@/lib/api';
import { type CodeForm, EMPTY_CODE, type PlanCode, codeLasts, codeToSave, codeWorth, planCodeProblems, planMoneyApi } from '@/lib/planMoney';
import useSubmit from '@/lib/useSubmit';
import { errorText } from '../AdminKit';

const formOf = (code: PlanCode | null): CodeForm => (code
  ? { ...EMPTY_CODE, code: code.code, last_day: code.last_day || '', max_companies: code.max_companies === null ? '' : String(code.max_companies), note: code.note || '' }
  : EMPTY_CODE);

type Fields = { form: CodeForm; errors: Record<string, string>; set: (key: keyof CodeForm) => (value: string) => void };

// Make a code, or change its note, last day and limit. What it is worth stays as it was made.
export default function CodeDialog({ code, onDone, onClose }: { code: PlanCode | null; onDone: (text: string) => void; onClose: () => void }) {
  const [form, setForm] = useState<CodeForm>(() => formOf(code));
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [failed, setFailed] = useState('');
  const { busy, run } = useSubmit();
  const set: Fields['set'] = (key) => (value) => setForm({ ...form, [key]: value });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const dayKept = code && form.last_day === (code.last_day || '');   // a code that ended may keep its old last day
    const found = planCodeProblems(dayKept ? { ...form, last_day: '' } : form, today(), !!code);
    setErrors(found);
    if (Object.keys(found).length) return focusFirst('code', found);
    run(async () => {
      setFailed('');
      try {
        const { note, last_day, max_companies, ...worth } = codeToSave(form);
        await planMoneyApi.saveCode(code?.id || null, { ...(code ? {} : worth), note, last_day, max_companies });
        onDone(code ? `${code.code} saved` : `${worth.code} is ready to share`);
      } catch (err) { setFailed(errorText(err)); }
    });
  };

  return (
    <Modal title={code ? `Change ${code.code}` : 'New discount code'} onClose={onClose}>
      <form onSubmit={submit} noValidate>
        <p className="muted">{code ? `${codeWorth(code)}, for ${codeLasts(code.payments)}. That can’t change. Stop this code and make a new one instead.` : 'What a code is worth can’t change after you make it.'}</p>
        <div className="stack">
          {!code && <Worth form={form} errors={errors} set={set} />}
          <TextField id="code-last_day" label="Last day to use it" type="date" value={form.last_day} onChange={set('last_day')} error={errors.last_day} help="Discounts already started go on after it." optional />
          <TextField id="code-max_companies" label="How many companies may use it" value={form.max_companies} onChange={set('max_companies')} error={errors.max_companies} help="Leave empty for no limit." optional />
          <TextField id="code-note" label="Note" value={form.note} onChange={set('note')} error={errors.note} help="Only admins see this." optional />
        </div>
        {failed && <p className="error" role="alert">{failed}</p>}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy}>{busy ? 'Saving' : code ? 'Save' : 'Make code'}</button>
        </div>
      </form>
    </Modal>
  );
}

function Worth({ form, errors, set }: Fields) {
  const [companies, setCompanies] = useState<{ value: string; label: string }[]>([]);
  useEffect(() => {
    // Only companies that have a price can use a code. Without the list a code still works for everyone.
    Promise.all([planMoneyApi.payments('live'), planMoneyApi.payments('test')])
      .then((both) => setCompanies(both.flatMap((p) => p.companies).map((c) => ({ value: c.tenant_id, label: c.company }))))
      .catch(() => setCompanies([]));
  }, []);
  const percent = form.kind === 'percent';
  return (
    <>
      <TextField id="code-code" label="Code" value={form.code} onChange={(v) => set('code')(v.toUpperCase())} error={errors.code} placeholder="WELCOME20" autoFocus />
      <SelectField id="code-kind" label="Kind of discount" value={form.kind} onChange={set('kind')} options={[{ value: 'percent', label: 'Percentage' }, { value: 'amount', label: 'Fixed amount' }]} />
      <TextField id="code-value" label={percent ? 'Percentage off' : 'Amount off each payment'} value={form.value} onChange={set('value')} error={errors.value} />
      {!percent && <TextField id="code-currency" label="Currency" value={form.currency} onChange={(v) => set('currency')(v.toUpperCase())} error={errors.currency} help="Works only for prices in this currency." />}
      <SelectField id="code-lasts" label="How long it lasts" value={form.lasts} onChange={set('lasts')} error={errors.lasts} options={[{ value: 'some', label: 'A number of payments' }, { value: 'every', label: 'Every payment' }]} />
      {form.lasts === 'some' && <TextField id="code-payments" label="Number of monthly payments" value={form.payments} onChange={set('payments')} error={errors.payments} />}
      {companies.length > 0 && <SelectField id="code-only_tenant" label="Who may use it" value={form.only_tenant} onChange={set('only_tenant')} options={[{ value: '', label: 'Any company' }, ...companies]} />}
    </>
  );
}
