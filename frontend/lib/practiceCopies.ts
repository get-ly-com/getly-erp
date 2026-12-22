import { rpc } from './db';

// Practice copies: a company owner can have a masked copy of the company to try things in. This is the read-only list
// for platform admins; the copying itself is a background job.
export type JobKind = 'create' | 'refresh' | 'delete';
export type JobStatus = 'queued' | 'running' | 'done' | 'failed';
export type JobPhase = 'plan' | 'clear' | 'map' | 'copy' | 'finish' | 'done';
export type CopyJob = {
  id: string; kind: JobKind; status: JobStatus; phase: JobPhase;
  requested_at: string; started_at: string | null; finished_at: string | null;
  tables_total: number; tables_done: number; tables_skipped: number;
  rows_copied: number; rows_removed: number; masked_columns: number; message: string | null;
};
export type PracticeCopiesOverview = {
  copies: { test_tenant_id: string; test_name: string | null; source_tenant_id: string; source_name: string | null; created_at: string; refreshed_at: string | null }[];
  jobs: (CopyJob & { source_name: string | null; state: string | null })[];
  waiting: number;
  failed_30d: number;
};

export const loadPracticeCopies = () => rpc<PracticeCopiesOverview>('public', 'platform_sandbox_overview', {}, false);

export const JOB_LABEL: Record<JobKind, string> = { create: 'Make', refresh: 'Refresh', delete: 'Delete' };
export const JOB_STATUS: Record<JobStatus, { text: string; badge: string }> = {
  queued: { text: 'waiting', badge: 'pending' }, running: { text: 'running', badge: 'pending' },
  done: { text: 'done', badge: 'approved' }, failed: { text: 'failed', badge: 'rejected' }
};

const number = (n: number) => Math.max(0, Math.round(Number(n) || 0)).toLocaleString('en-GB');
const plural = (n: number, one: string, many: string) => `${number(n)} ${Math.round(n) === 1 ? one : many}`;
const when = (iso: string | null | undefined) => {
  if (!iso) return '';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return '';
  return d.toLocaleString('en-GB', { day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' });
};

const verb: Record<JobKind, string> = { create: 'Making the practice copy', refresh: 'Refreshing the practice copy', delete: 'Deleting the practice copy' };

// One plain sentence about the job
export function jobLine(job: CopyJob | null | undefined): string {
  if (!job) return '';
  if (job.status === 'queued') return `${verb[job.kind]}: waiting to start.`;
  if (job.status === 'failed') return job.message || 'The job stopped. Nothing in the live company was changed.';
  if (job.status === 'done') {
    if (job.kind === 'delete') return `Practice copy deleted ${when(job.finished_at)}.`;
    const skipped = job.tables_skipped ? `, ${plural(job.tables_skipped, 'table', 'tables')} not copied` : '';
    return `${job.kind === 'refresh' ? 'Refreshed' : 'Made'} ${when(job.finished_at)}: ${plural(job.rows_copied, 'row', 'rows')} copied, ${plural(job.masked_columns, 'personal data column', 'personal data columns')} masked${skipped}.`;
  }
  if (job.phase === 'plan') return `${verb[job.kind]}: planning which tables to copy.`;
  if (job.phase === 'clear') return `${verb[job.kind]}: removing the old practice rows (${plural(job.rows_removed, 'row', 'rows')} so far).`;
  if (job.phase === 'map') return `${verb[job.kind]}: giving every row a new id.`;
  if (job.phase === 'copy') return `${verb[job.kind]}: ${number(job.tables_done)} of ${plural(job.tables_total, 'table', 'tables')} done, ${plural(job.rows_copied, 'row', 'rows')} copied so far.`;
  if (job.phase === 'finish') return `${verb[job.kind]}: finishing.`;
  return verb[job.kind];
}
