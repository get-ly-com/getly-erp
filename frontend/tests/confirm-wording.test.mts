import { test } from 'node:test';
import assert from 'node:assert/strict';
import { confirmWording } from '@/lib/confirmWording';

test('splits title and detail, and spots destructive questions', () => {
  const w = confirmWording('Delete this invoice? This can’t be undone.');
  assert.equal(w.title, 'Delete this invoice?');
  assert.equal(w.detail, 'This can’t be undone.');
  assert.equal(w.confirmLabel, 'Delete');
  assert.equal(w.cancelLabel, 'Cancel');
  assert.equal(w.danger, true);
});

test('cancel questions never get two Cancel buttons', () => {
  const w = confirmWording("Cancel Sara's booking?");
  assert.equal(w.confirmLabel, 'Yes, cancel');
  assert.equal(w.cancelLabel, 'Go back');
  assert.equal(w.danger, true);
});

test('safe actions use the verb and are not red', () => {
  const w = confirmWording('Send 12 reminders now?');
  assert.equal(w.confirmLabel, 'Send');
  assert.equal(w.danger, false);
  assert.equal(w.detail, undefined);
});

test('first line becomes the title when the message has line breaks', () => {
  const w = confirmWording('Apply these pay changes?\n3 people get a new salary from next month.');
  assert.equal(w.title, 'Apply these pay changes?');
  assert.equal(w.detail, '3 people get a new salary from next month.');
  assert.equal(w.confirmLabel, 'Apply');
});

test('two-word verbs and unknown openings', () => {
  assert.equal(confirmWording('Turn off the rule?').confirmLabel, 'Turn off');
  assert.equal(confirmWording('Write off 3 balances?').confirmLabel, 'Write off');
  assert.equal(confirmWording('Are you sure? Everyone loses access.').confirmLabel, 'Yes, continue');
  assert.equal(confirmWording('Is this right?').confirmLabel, 'Confirm');
});

test('options override the guesses and empty messages still read', () => {
  const w = confirmWording('Remove it?', { confirmLabel: 'Remove line', danger: false });
  assert.equal(w.confirmLabel, 'Remove line');
  assert.equal(w.danger, false);
  assert.equal(confirmWording('').title, 'Are you sure?');
  assert.equal(confirmWording(undefined).title, 'Are you sure?');
});
