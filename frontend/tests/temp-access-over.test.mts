import test from 'node:test';
import assert from 'node:assert/strict';
import { overFrom } from '../lib/tempAccess.ts';

test('an ended link closes the page', () => assert.equal(overFrom({ code: 'PT403', details: 'revoked' }), 'ended'));
test('a new PIN asks for the link again', () => assert.equal(overFrom({ code: 'PT403', details: 'signed_out' }), 'again'));
test('a guest the browser has already signed out does not keep the page', () => {
  assert.equal(overFrom({ code: '42501', details: null }), 'lost');
  assert.equal(overFrom({ code: 'PGRST301' }), 'lost');
});
test('a network or server hiccup keeps the page', () => {
  assert.equal(overFrom({ code: '' }), '');
  assert.equal(overFrom({ code: 'PGRST002' }), '');
});
