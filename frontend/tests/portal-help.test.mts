import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { deviceOf } from '@/lib/portalLook';

test('the device is worked out from the browser', () => {
  assert.equal(deviceOf('Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) Mobile/15E148 Safari'), 'phone');
  assert.equal(deviceOf('Mozilla/5.0 (Linux; Android 15; Pixel 9) Chrome/140 Mobile Safari'), 'phone');
  assert.equal(deviceOf('Mozilla/5.0 (Linux; Android 15; SM-X910) Chrome/140 Safari'), 'tablet');
  assert.equal(deviceOf('Mozilla/5.0 (iPad; CPU OS 16_0 like Mac OS X) Mobile/15E148'), 'tablet');
  assert.equal(deviceOf('Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/140'), 'desktop');
  assert.equal(deviceOf(undefined), 'desktop');
});

test('every portal call the server makes is in the migration, open to it, and closed to the public by name', () => {
  const sql = readFileSync(new URL('../../supabase/migrations/9320_portal_help.sql', import.meta.url), 'utf8');
  const [revoked, granted] = [sql.lastIndexOf('revoke all on function'), sql.lastIndexOf('grant execute on function')];
  const code = ['data', 'action']
    .map((f) => readFileSync(new URL(`../pages/api/portal/${f}.ts`, import.meta.url), 'utf8'))
    .join('\n');
  for (const name of [
    'portal_help',
    'portal_help_article',
    'portal_help_vote',
    'portal_questions',
    'portal_question_ask',
    'portal_feedback',
    'portal_feedback_send',
    'portal_visit',
  ]) {
    assert.ok(code.includes(`'${name}'`), `${name} is called`);
    assert.ok(sql.slice(revoked, granted).includes(`marketing.${name}(`), `${name} is taken back from everyone first`);
    assert.ok(sql.slice(granted).includes(`marketing.${name}(`), `${name} is granted`);
  }
});
