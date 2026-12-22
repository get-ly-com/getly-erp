// Server only. Takes waiting jobs one at a time until there are none or the time is nearly up.
import { explain } from './net';
import { makeBackup, type RunJob } from './makeBackup';
import { runRestore, type RestoreJob } from './restore';
import { inFolder, srv } from './server';
import { erpjoyStore } from './stores/erpjoy';

const LAST_START = 60000;
const BUDGET = 280000;

// Files uploaded for a restore are not kept once it is over
async function clearUploads() {
  for (const u of await srv<{ tenant: string; path: string; pass: string }[]>('old_uploads')) {
    try { await erpjoyStore({ tenant: u.tenant, pass: u.pass }).remove(u.path); } catch (err) { console.error('Backups: an uploaded file stayed:', explain(err)); }
  }
}

export async function work(started = Date.now()): Promise<{ id: string; type: string; ok: boolean }[]> {
  const done: { id: string; type: string; ok: boolean }[] = [];
  while (Date.now() - started < LAST_START) {
    const job = await srv<RunJob | RestoreJob | null>('claim');
    if (!job) break;
    try {
      await inFolder((dir) => (job.type === 'run' ? makeBackup(job, dir, started + BUDGET) : runRestore(job, dir)));
      done.push({ id: job.id, type: job.type, ok: true });
    } catch (err) {
      const reason = explain(err);
      console.error(`Backups: ${job.type} ${job.id} failed:`, (err as any)?.message || err);
      if (job.type === 'run') await srv('finish', { p_run: job.id, p_error: reason });
      else await srv('restore_step', { p_restore: job.id, p_step: 'fail', p_error: reason });
      done.push({ id: job.id, type: job.type, ok: false });
    }
  }
  await clearUploads().catch((err) => console.error('Backups: uploads were not cleared:', explain(err)));
  return done;
}
