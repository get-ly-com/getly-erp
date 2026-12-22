import { FormEvent, useCallback, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import Skeleton from '@/components/Skeleton';
import TempAccessActivity from '@/components/TempAccessActivity';
import TempAccessForm, { EndPicker, copy, randomPin } from '@/components/TempAccessForm';
import TempAccessList from '@/components/TempAccessList';
import { toast } from '@/components/Toast';
import { Overview, TempLink, companyApi, isOpen, localInput } from '@/lib/tempAccess';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/tempAccess.module.css';

// Temporary access, "Links for guests": owners and admins let someone in without an account (migration 8810)
export default function TempAccessLinks() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [now, setNow] = useState(() => Date.now());
  const [adding, setAdding] = useState(false);
  const [logOf, setLogOf] = useState<TempLink | null>(null);
  const [editing, setEditing] = useState<TempLink | null>(null);
  const [past, setPast] = useState(false);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await companyApi.overview()); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => {
    load();
    const t = setInterval(() => { setNow(Date.now()); load(); }, 30000);
    return () => clearInterval(t);
  }, [load]);

  const act = (done: string, call: () => Promise<unknown>) => run(async () => {
    try { await call(); toast.success(done); await load(); } catch (err: any) { toast.error('That did not work', { detail: err.message }); }
  });
  const end = async (l: TempLink) => {
    if (await confirmDialog(`End access for ${l.name}? They are signed out straight away and the link stops working.`, { confirmLabel: 'End access' })) act('Access ended', () => companyApi.revoke(l.id));
  };

  if (error && !data) return <ErrorNotice title="Temporary links didn't load" message={error} onRetry={load} />;
  if (!data) return <Skeleton height={200} />;

  const waiting = data.links.filter((l) => l.status === 'pending');
  const open = data.links.filter((l) => isOpen(l) && l.status !== 'pending');
  const ended = data.links.filter((l) => !isOpen(l));
  const { limits } = data;

  return (
    <div className="stack">
      {data.warning && <p className={s.warn} role="status">{data.warning}</p>}
      {!limits.enabled && <p className={s.warn} role="status">Temporary links are switched off by ErpJoy for now.</p>}

      {waiting.length > 0 && (
        <section className="stack" style={{ gap: 10 }} aria-labelledby="ta-waiting">
          <h2 id="ta-waiting">ErpJoy asks for access</h2>
          <TempAccessList links={waiting} areas={data.areas} now={now} actions={(l) => (
            <>
              <button className="primary small" disabled={busy} onClick={() => act('Approved', () => companyApi.decide(l.id, true))}>Approve</button>
              <button className="small" disabled={busy} onClick={() => act('Turned down', () => companyApi.decide(l.id, false))}>Turn down</button>
            </>
          )} />
        </section>
      )}

      <section className="stack" style={{ gap: 10 }} aria-labelledby="ta-open">
        <div className={s.row} style={{ justifyContent: 'space-between' }}>
          <h2 id="ta-open" style={{ margin: 0 }}>Active links</h2>
          {open.length > 0 && limits.enabled && <button className="primary" onClick={() => setAdding(true)}>New link</button>}
        </div>
        {open.length ? (
          <TempAccessList links={open} areas={data.areas} now={now} actions={(l) => (
            <>
              <button className="small" onClick={() => setLogOf(l)}>Activity</button>
              <button className="small" onClick={() => setEditing(l)}>Change</button>
              <button className="small danger" disabled={busy} onClick={() => end(l)}>End access</button>
            </>
          )} />
        ) : (
          <EmptyState icon="partners" title="No one has temporary access" line="Make a link for a contractor, an auditor or a customer. You choose what they can open and when it ends."
            action={limits.enabled ? { label: 'New link', onClick: () => setAdding(true) } : undefined} />
        )}
      </section>

      {ended.length > 0 && (
        <section className="stack" style={{ gap: 10 }}>
          <div><button className="ghost small" aria-expanded={past} onClick={() => setPast(!past)}>{past ? 'Hide' : 'Show'} ended links ({ended.length})</button></div>
          {past && <TempAccessList links={ended} areas={data.areas} now={now} actions={(l) => <button className="small" onClick={() => setLogOf(l)}>Activity</button>} />}
        </section>
      )}

      {adding && <TempAccessForm title="New temporary link" areas={data.areas} limits={limits} onSave={companyApi.create} onClose={() => { setAdding(false); load(); }} />}
      {logOf && <TempAccessActivity link={logOf} areas={data.areas} load={companyApi.activity} onClose={() => setLogOf(null)} />}
      {editing && <ChangeLink link={editing} maxDays={limits.max_days} pinRequired={limits.pin_required} onClose={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function ChangeLink({ link, maxDays, pinRequired, onClose }: { link: TempLink; maxDays: number; pinRequired: boolean; onClose: () => void }) {
  const [ends, setEnds] = useState(localInput(new Date(link.ends_at)));
  const [pinMode, setPinMode] = useState<'keep' | 'new' | 'none'>('keep');
  const [pin, setPin] = useState(randomPin);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const moved = ends !== localInput(new Date(link.ends_at));
        await companyApi.change(link.id, moved ? new Date(ends).toISOString() : null, pinMode === 'keep' ? null : pinMode === 'new' ? pin : '');
        toast.success('Link changed');
        onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Change access for ${link.name}`} onClose={onClose}>
      <form className={s.form} onSubmit={save}>
        <fieldset><legend>Ends</legend><EndPicker value={ends} onChange={setEnds} maxDays={maxDays} /></fieldset>
        <fieldset><legend>PIN</legend>
          <div className={s.choices}>
            <label className={s.choice}><input type="radio" name="ta-pin" checked={pinMode === 'keep'} onChange={() => setPinMode('keep')} />{link.has_pin ? 'Keep the PIN' : 'No PIN'}</label>
            <label className={s.choice}><input type="radio" name="ta-pin" checked={pinMode === 'new'} onChange={() => setPinMode('new')} />{link.has_pin ? 'New PIN' : 'Add a PIN'}</label>
            {link.has_pin && !pinRequired && <label className={s.choice}><input type="radio" name="ta-pin" checked={pinMode === 'none'} onChange={() => setPinMode('none')} />Remove the PIN</label>}
          </div>
          {pinMode === 'new' && (
            <div className={s.link}>
              <input inputMode="numeric" aria-label="New PIN" autoComplete="off" pattern="[0-9]{4,8}" title="4 to 8 digits" maxLength={8} required value={pin} onChange={(e) => setPin(e.target.value.replace(/\D/g, ''))} />
              <button type="button" onClick={() => copy(pin, 'PIN copied')}>Copy PIN</button>
            </div>
          )}
        </fieldset>
        <p className="muted small" style={{ margin: 0 }}>To change what they can open, end this link and make a new one.</p>
        {error && <p className="error" role="alert">{error}</p>}
        <div className="form-actions" style={{ marginTop: 0 }}>
          <button type="submit" className="primary" disabled={busy}>Save</button>
          <button type="button" className="ghost" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
