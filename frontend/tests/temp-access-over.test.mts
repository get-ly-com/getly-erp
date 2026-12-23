import test from 'node:test';
import assert from 'node:assert/strict';
import { overFrom, whyOver } from '../lib/tempAccess.ts';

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
test('running out of time keeps its own message when the sign-in is lost afterwards', () => {
  assert.equal(whyOver('lost', true), 'ended');
  assert.equal(whyOver('again', true), 'ended');
  assert.equal(whyOver('lost', false), 'lost');
  assert.equal(whyOver('', false), '');
});
