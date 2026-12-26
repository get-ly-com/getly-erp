import { useCallback, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import Modal from '@/components/Modal';
import { downloadCsv } from '@/lib/csv';
import { day, money } from '@/lib/partnerMoney';
import { type Batch, type BatchRow, type Batches, type FileRow, type ReadyBatch, type ScaleSettings, bankFile, notSentRefs, waitingText } from '@/lib/partnerScale';
import { METHODS } from '@/lib/partnerWork';

type Act = (fn: () => Promise<unknown>, done?: string) => Promise<boolean>;
type Call = <T>(name: string, params?: Record<string, unknown>) => Promise<T>;

// Paying many partners: lock the amounts, download one file, send the money from the bank or Wise, then say which ones did not go.
export default function PartnerBatches({ settings, act, call }: { settings: ScaleSettings; act: Act; call: Call }) {
  const [data, setData] = useState<Batches | null>(null);
  const [error, setError] = useState('');
  const [closing, setClosing] = useState<Batch | null>(null);
  const [rows, setRows] = useState<BatchRow[]>([]);
  const [notSent, setNotSent] = useState('');
  const [problem, setProblem] = useState('');
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState('');
  const load = useCallback(async () => { try { setData(await call<Batches>('admin_batches')); setError(''); } catch (e: any) { setError(e.message || 'Could not load the batches'); } }, [call]);
  useEffect(() => { load(); }, [load]);
  const run = async (fn: () => Promise<unknown>, done?: string) => { const ok = await act(fn, done); await load(); return ok; };

  const build = async () => {
    if (await confirmDialog('Make draft payouts from commission that is ready to pay?', { detail: 'Checks run first. No money is sent.', confirmLabel: 'Make drafts' }))
      run(async () => { const n = await call<number>('admin_build_payouts'); setNote(`${n.toLocaleString()} draft payout${n === 1 ? '' : 's'} made. No money was sent.`); });
  };
  const start = async (b: ReadyBatch) => {
    if (await confirmDialog(`Start paying ${money(b.total, b.currency)} to ${b.payouts} partner${b.payouts === 1 ? '' : 's'} by ${METHODS[b.method]}?`, { detail: 'This locks the amounts. A refund after this comes off the next payout. You send the money yourself.', confirmLabel: 'Start' }))
      run(async () => {
        const id = await call<string | null>('admin_batch_start', { p_currency: b.currency, p_method: b.method, p_payouts: b.payouts, p_total: b.total });
        if (!id) throw new Error('The payouts changed while you were looking. Nothing was locked. Check the new total and start again.');
      }, 'Batch started. Download the file next.');
  };
  const file = (b: Batch) => run(async () => {
    const { lines, left } = bankFile(await call<FileRow[]>('admin_batch_file', { p_batch: b.id }));
    if (lines.length > 1) await downloadCsv(`erpjoy-partner-batch-${b.number}.csv`, lines);
    const names = (list: FileRow[]) => list.map((r) => `${r.partner} (${r.reference})`).join(', ');
    const never = left.filter((r) => !r.shown), earlier = left.filter((r) => r.shown);
    setNote([`${lines.length - 1} payments in the file. Delete it from your computer once they are sent.`,
      never.length > 0 && `Left out because their account changed: ${names(never)}. They wait for the next payout by themselves.`,
      earlier.length > 0 && `Were in a file you downloaded before, and changed their account since: ${names(earlier)}. If you sent that file, they are paid. If you did not, list them as not sent when you finish.`].filter(Boolean).join(' '));
  });
  const open = async (b: Batch) => { setNotSent(''); setProblem(''); try { setRows(await call<BatchRow[]>('admin_batch_rows', { p_batch: b.id })); setClosing(b); } catch (e: any) { setError(e.message || 'Could not open the batch'); } };
  const { refs, wrong } = notSentRefs(notSent, rows);
  const never = rows.filter((r) => !r.shown);
  const paid = rows.filter((r) => r.shown && !refs.includes(r.reference));
  const finish = async (b: Batch) => {
    setProblem(''); setBusy(true);
    try { await call('admin_batch_finish', { p_batch: b.id, p_not_sent: refs }); } catch (e: any) { setProblem(e.message || 'That did not work. Nothing was changed.'); setBusy(false); return; }
    setBusy(false); setClosing(null); setNote('');
    run(async () => undefined, `Batch ${b.number} is finished. ${paid.length} marked as paid.`);
  };
  if (!data) return <section><h2>Pay partners</h2>{error ? <p role="alert">{error}</p> : <p>Loading…</p>}</section>;
  return (
    <section>
      <h2>Pay partners</h2>
      <p className="muted">Make drafts, start a batch, download the file, send the money from your bank or Wise, then finish the batch. ErpJoy never sends the money.</p>
      {error && <p role="alert">{error}</p>}{note && <p role="status">{note}</p>}
      <p><button onClick={build}>1. Make draft payouts</button></p>
      {waitingText(data.waiting, settings).map((t) => <p key={t} className="muted">{t}</p>)}
      <h3>Ready to pay</h3>
      <div style={{ overflowX: 'auto' }}><table><thead><tr><th>How</th><th>Currency</th><th className="num">Partners</th><th className="num">Total</th><th /></tr></thead><tbody>
        {data.ready.length === 0 && <tr><td colSpan={5}>No drafts are ready. Make draft payouts once commission is ready.</td></tr>}
        {data.ready.map((b) => <tr key={b.currency + b.method}><td>{METHODS[b.method]}</td><td>{b.currency}</td><td className="num">{b.payouts}</td><td className="num">{money(b.total, b.currency)}</td><td><button onClick={() => start(b)}>2. Start batch</button></td></tr>)}
      </tbody></table></div>
      {data.batches.length > 0 && <><h3>Batches</h3><div style={{ overflowX: 'auto' }}><table><thead><tr><th>Batch</th><th>Started</th><th>How</th><th className="num">Partners</th><th className="num">Total</th><th>Status</th><th /></tr></thead><tbody>
        {data.batches.map((b) => <tr key={b.id}><td>{b.number}</td><td>{day(b.started_at)}</td><td>{METHODS[b.method]}</td><td className="num">{b.payouts}</td><td className="num">{money(b.total, b.currency)}</td>
          <td>{b.finished_at ? `Finished ${day(b.finished_at)}${b.not_sent ? `, ${b.not_sent} not sent` : ''}` : 'Being sent'}</td>
          <td>{!b.finished_at && <><button onClick={() => file(b)}>3. Download file</button>{' '}<button onClick={() => open(b)}>4. Finish</button></>}</td></tr>)}
      </tbody></table></div></>}
      {closing && <Modal title={`Finish batch ${closing.number}`} onClose={() => setClosing(null)}>
        <p>Did every payment go out? List the ones that did not. Everyone else who was in a file is marked as paid and gets an email.</p>
        <label>References that were not sent (leave empty if all went)<textarea rows={4} placeholder="EJ-1A2B3C4D" value={notSent} onChange={(e) => setNotSent(e.target.value)} /></label>
        {wrong.length > 0 && <p role="alert">Not in this batch: {wrong.join(', ')}. Correct {wrong.length === 1 ? 'it' : 'them'} first.</p>}
        <p role="status"><b>{paid.length} will be marked as paid.</b>{refs.length > 0 && ` Not sent: ${rows.filter((r) => refs.includes(r.reference)).map((r) => r.partner).join(', ')}.`}
          {never.length > 0 && ` Never in a file, so not paid: ${never.map((r) => r.partner).join(', ')}.`}</p>
        {problem && <p role="alert">{problem}</p>}
        <div style={{ display: 'flex', gap: 8, marginTop: 12 }}><button className="primary" disabled={busy || wrong.length > 0} onClick={() => finish(closing)}>{busy ? 'Finishing…' : 'Finish batch'}</button><button onClick={() => setClosing(null)}>Not yet</button></div>
      </Modal>}
    </section>
  );
}
