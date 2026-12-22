import { test } from 'node:test';
import assert from 'node:assert/strict';
import { jobLine, type CopyJob } from '@/lib/practiceCopies';

const job = (over: Partial<CopyJob>): CopyJob => ({
  id: 'j', kind: 'create', status: 'running', phase: 'copy', requested_at: '2026-12-07T10:00:00Z', started_at: '2026-12-07T10:00:05Z',
  finished_at: null, tables_total: 200, tables_done: 100, tables_skipped: 3, rows_copied: 12345, rows_removed: 0, masked_columns: 41,
  message: null, ...over
});

test('job line is plain English for each state', () => {
  assert.match(jobLine(job({ status: 'queued', phase: 'plan' })), /^Making the practice copy: waiting to start/);
  assert.match(jobLine(job({})), /100 of 200 tables done, 12,345 rows copied so far/);
  assert.match(jobLine(job({ kind: 'refresh', phase: 'clear', rows_removed: 1 })), /^Refreshing the practice copy: removing the old practice rows \(1 row so far\)/);
  assert.match(jobLine(job({ status: 'done', phase: 'done', finished_at: '2026-12-07T10:05:00Z' })), /^Made .*: 12,345 rows copied, 41 personal data columns masked, 3 tables not copied/);
  assert.match(jobLine(job({ status: 'done', phase: 'done', tables_skipped: 0, rows_copied: 1, masked_columns: 1, finished_at: '2026-12-07T10:05:00Z' })), /1 row copied, 1 personal data column masked\.$/);
  assert.match(jobLine(job({ kind: 'delete', status: 'done', phase: 'done', finished_at: '2026-12-07T10:05:00Z' })), /^Practice copy deleted/);
  assert.equal(jobLine(job({ status: 'failed', message: 'The copy stopped part way.' })), 'The copy stopped part way.');
  assert.match(jobLine(job({ status: 'failed', message: null })), /Nothing in the live company was changed/);
  assert.equal(jobLine(null), '');
});
