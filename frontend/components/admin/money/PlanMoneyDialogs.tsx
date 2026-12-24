import { FormEvent, ReactNode, useState } from 'react';
import Modal from '@/components/Modal';
import CodeField from '@/components/admin/CodeField';
import { SelectField, TextField, focusFirst } from '@/components/admin/FormFields';
import { codeProblem } from '@/lib/adminTeam';
import { confirmCode } from '@/lib/newCode';
import { type PlanCharge, type PlanCompany, centsText, creditProblems, planCash, planMoneyApi, refundProblems, toCents } from '@/lib/planMoney';
import useSubmit from '@/lib/useSubmit';
import { errorText } from '../AdminKit';

type Shell = { title: string; line: string; confirm: string; danger?: boolean; busy: boolean; failed: string; onSubmit: () => void; onClose: () => void; children: ReactNode };

function DialogForm({ title, line, confirm, danger, busy, failed, onSubmit, onClose, children }: Shell) {
  const submit = (event: FormEvent) => { event.preventDefault(); onSubmit(); };
  return (
    <Modal title={title} onClose={onClose}>
      <form onSubmit={submit} noValidate>
        <p className="muted">{line}</p>
        <div className="stack">{children}</div>
        {failed && <p className="error" role="alert">{failed}</p>}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className={danger ? 'danger' : 'primary'} disabled={busy}>{busy ? 'Saving' : confirm}</button>
        </div>
      </form>
    </Modal>
  );
}

// Money leaves ErpJoy here, so it asks for a new two-step code
export function RefundDialog({ charge, planRunning, onDone, onClose }: { charge: PlanCharge; planRunning: boolean; onDone: (text: string) => void; onClose: () => void }) {
  const currency = charge.currency || 'usd';
  const [request] = useState(() => crypto.randomUUID());
  const [amount, setAmount] = useState(centsText(charge.refundable_cents));
  const [reason, setReason] = useState('');
  const [stop, setStop] = useState(false);
  const [code, setCode] = useState('');
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [failed, setFailed] = useState('');
  const { busy, run } = useSubmit();

  const submit = () => {
    const badCode = codeProblem(code);
    const found = { ...refundProblems({ amount, reason }, charge), ...(badCode && { code: badCode }) };
    setErrors(found);
    if (Object.keys(found).length) return focusFirst('refund', found);
    run(async () => {
      setFailed('');
      try {
        const cents = toCents(amount) || 0;
        await confirmCode(code);
        await planMoneyApi.refund(charge.invoice, cents, reason.trim(), stop, request);
        onDone(`Refund of ${planCash(cents, currency)} to ${charge.company} started`);
      } catch (err) {
        setCode('');   // a code works once
        setFailed(errorText(err));
      }
    });
  };

  return (
    <DialogForm title={`Refund ${charge.company}`} confirm="Refund" danger busy={busy} failed={failed} onSubmit={submit} onClose={onClose}
      line="The money goes back to the card that paid. It leaves within a few minutes and can’t be called back.">
      <TextField id="refund-amount" label={`Amount in ${currency.toUpperCase()}`} value={amount} onChange={setAmount} error={errors.amount} help={`Up to ${planCash(charge.refundable_cents, currency)}.`} autoFocus />
      <TextField id="refund-reason" label="Why?" value={reason} onChange={setReason} error={errors.reason} help="Only admins see this." />
      {planRunning && (
        <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
          <input type="checkbox" checked={stop} onChange={(e) => setStop(e.target.checked)} style={{ width: 'auto', marginTop: 3 }} />
          <span>Also stop the plan now<span className="muted small" style={{ display: 'block' }}>The company moves to the free plan straight away and is not charged again.</span></span>
        </label>
      )}
      <CodeField id="refund-code" value={code} onChange={setCode} error={errors.code} />
    </DialogForm>
  );
}

export function CreditDialog({ company, onDone, onClose }: { company: PlanCompany; onDone: (text: string) => void; onClose: () => void }) {
  const [request] = useState(() => crypto.randomUUID());
  const [form, setForm] = useState({ kind: 'give', amount: '', reason: '' });
  const [errors, setErrors] = useState<Record<string, string>>({});
  const [failed, setFailed] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form) => (value: string) => setForm({ ...form, [key]: value });
  const take = form.kind === 'take';

  const submit = () => {
    const found = creditProblems(form, company);
    setErrors(found);
    if (Object.keys(found).length) return focusFirst('credit', found);
    run(async () => {
      setFailed('');
      try {
        const cents = toCents(form.amount) || 0;
        const left = await planMoneyApi.credit(company.tenant_id, take ? -cents : cents, form.reason.trim(), request);
        onDone(`${company.company} has ${planCash(left, company.currency)} credit`);
      } catch (err) { setFailed(errorText(err)); }
    });
  };

  return (
    <DialogForm title={`Credit for ${company.company}`} confirm={take ? 'Take back' : 'Give credit'} busy={busy} failed={failed} onSubmit={submit} onClose={onClose}
      line={`Credit comes off the next payments by itself. It has ${planCash(company.credit_cents, company.currency)} now.`}>
      {company.credit_cents > 0 && <SelectField id="credit-kind" label="What to do" value={form.kind} onChange={set('kind')} options={[{ value: 'give', label: 'Give credit' }, { value: 'take', label: 'Take credit back' }]} />}
      <TextField id="credit-amount" label={`Amount in ${company.currency.toUpperCase()}`} value={form.amount} onChange={set('amount')} error={errors.amount} autoFocus />
      <TextField id="credit-reason" label="Why?" value={form.reason} onChange={set('reason')} error={errors.reason} help="Only admins see this. The company sees the amount." />
    </DialogForm>
  );
}
