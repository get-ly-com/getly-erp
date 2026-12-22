import { useRouter } from 'next/router';
import AppShell from '@/components/AppShell';
import Frame from '@/components/backups/Frame';
import RestoreReview from '@/components/backups/RestoreReview';
import RestoreStart from '@/components/backups/RestoreStart';
import { call, many, OPEN_RESTORE, when, type Overview, type Restore } from '@/components/backups/data';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';

export default function RestorePage() {
  return (
    <AppShell>
      <Frame title="Restore" line="See what a backup would bring back, then decide. Nothing changes until you confirm.">
        {({ data, load, owner }) => <RestoreApp data={data} load={load} owner={owner} />}
      </Frame>
    </AppShell>
  );
}

const STATUS: Record<Restore['status'], { text: string; badge: string }> = {
  checking: { text: 'Checking', badge: 'due' }, ready: { text: 'Waiting for you', badge: 'due' }, applying: { text: 'Restoring', badge: 'due' }, undoing: { text: 'Undoing', badge: 'due' },
  done: { text: 'Done', badge: 'paid' }, failed: { text: 'Failed', badge: 'overdue' }, cancelled: { text: 'Cancelled', badge: 'cancelled' }, undone: { text: 'Undone', badge: 'cancelled' }
};
// Only what happened: parts that are zero are left out
const whatItDid = (r: Restore) => ([[r.result?.added, 'record', 'brought back'], [r.result?.changed, 'record', 'changed back'], [r.result?.removed, 'record', 'removed'], [r.files_restored, 'file', 'brought back']] as const)
  .filter(([n]) => Number(n)).map(([n, one, did]) => `${many(n, one)} ${did}`).join(', ') || 'Nothing needed changing';
const WORKING: Partial<Record<Restore['status'], string>> = {
  checking: 'Opening the backup and comparing it with what you have today. A big one takes a few minutes. You can leave this page.',
  applying: 'Restoring. It happens all at once, so nobody sees it half done.', undoing: 'Putting everything back as it was before the restore.'
};

function RestoreApp({ data, load, owner }: { data: Overview; load: () => void; owner: boolean }) {
  const router = useRouter();
  const { busy, run } = useSubmit();
  const open = data.restores.find((r) => OPEN_RESTORE.includes(r.status));
  const past = data.restores.filter((r) => r !== open);
  const act = (name: string, id: string, done: string) => run(async () => {
    try { await call(name, { p_restore: id }); toast.success(done); load(); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const undo = async (r: Restore) => {
    if (await confirmDialog(`Undo the restore from ${when(r.finished_at)}? The records it touched go back to how they were just before it, including changes made to them since. Files stay.`, { confirmLabel: 'Undo the restore', danger: true })) act('restore_undo', r.id, 'Undoing the restore');
  };
  const step = () => {
    if (open && WORKING[open.status]) return (
      <section className="card stack" role="status"><h2>{STATUS[open.status].text}: {open.file_name}</h2><p>{WORKING[open.status]}</p>
        {open.status === 'checking' && owner && <div><button type="button" disabled={busy} onClick={() => act('restore_cancel', open.id, 'Cancelled. Nothing was changed.')}>Cancel</button></div>}</section>
    );
    if (!owner) return <EmptyState icon="lock" title="Only the owner can restore" line="A restore changes records for everyone, so ask the company owner." compact />;
    if (open) return <RestoreReview key={open.id} restore={open} company={data.company} load={load} />;
    return router.isReady ? <RestoreStart data={data} from={String(router.query.from || '')} load={load} /> : null;
  };
  return (
    <>
      {step()}
      {past.length > 0 && (
        <section className="card stack" aria-labelledby="r-past">
          <h2 id="r-past">Earlier restores</h2>
          <div className="table-wrap"><table>
            <thead><tr><th>When</th><th>Backup</th><th>Result</th><th>What it did</th><th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{past.map((r) => (
              <tr key={r.id}>
                <td className="wrap" style={{ minWidth: 170 }}>{when(r.finished_at || r.created_at)}<div className="muted small" style={{ overflowWrap: 'anywhere' }}>{r.requested_email}</div></td>
                <td className="wrap">{r.file_name}</td>
                <td className="wrap"><span className={`badge ${STATUS[r.status].badge}`}>{STATUS[r.status].text}</span>{r.error && <div className="muted small">{r.error}</div>}</td>
                <td className="wrap">{r.result && whatItDid(r)}
                  {!!r.result?.links_cleared && <div className="muted small">{many(r.result.links_cleared, 'link')} to records that no longer exist were cleared</div>}
                  {!!r.result?.left_out && <div className="muted small">{many(r.result.left_out, 'record')} left out: what they belong to is gone</div>}
                  {!!r.result?.clashed && <div className="muted small">{many(r.result.clashed, 'record')} left out: a newer one uses the same number or name</div>}</td>
                <td className="num">{owner && r.can_undo && !open && <button type="button" className="small" disabled={busy} onClick={() => undo(r)}>Undo</button>}</td>
              </tr>
            ))}</tbody>
          </table></div>
        </section>
      )}
    </>
  );
}
