import test from 'node:test';
import assert from 'node:assert/strict';
import { keepOnPage, movePerson, newField, pageAt, problems, readPrep, removeBlank, removePerson, resizeBox, toRequest, wrapText } from '../lib/signLayout.ts';

const person = (key: string, role: 'signer' | 'copy' = 'signer', extra = {}) =>
  ({ key, name: key.toUpperCase(), email: `${key}@example.com`, phone: '', role, verify: false, ...extra });
const byLength = (s: string) => s.length;

test('a field dropped at a page corner is moved fully onto the page', () => {
  const f = newField('signature', 1, 1, 1, 'a', 'f1');
  assert.ok(f.x >= 0 && f.x + f.w <= 1.00001);
  assert.ok(f.y >= 0 && f.y + f.h <= 1.00001);
});

test('resizing stops at the page edge and never turns a box inside out', () => {
  const box = keepOnPage({ page: 1, x: 0.8, y: 0.9, w: 0.1, h: 0.05 });
  assert.equal(resizeBox(box, 5, 5).w, 0.2);
  assert.ok(resizeBox(box, -1, -1).w > 0);
});

test('dragging between pages picks the page under the pointer, or the nearest one', () => {
  const rects = [{ page: 1, left: 100, top: 0, width: 200, height: 300 }, { page: 2, left: 100, top: 320, width: 200, height: 300 }];
  assert.deepEqual(pageAt(rects, 200, 470), { page: 2, x: 0.5, y: 0.5 });
  assert.equal(pageAt(rects, 200, 315)?.page, 2);
  assert.equal(pageAt(rects, 0, 10)?.x, 0);
  assert.equal(pageAt([], 1, 1), null);
});

test('changing the signing order keeps each field with its person', () => {
  const people = [person('a'), person('b')];
  const fields = [newField('signature', 1, 0.5, 0.5, 'a', 'f1')];
  assert.equal(toRequest(people, fields).fields[0].signer, 1);
  assert.equal(toRequest(movePerson(people, 0, 1), fields).fields[0].signer, 2);
  assert.deepEqual(movePerson(people, 0, 9), people);
});

test('people who get a copy are kept apart and do not count as signers', () => {
  const out = toRequest([person('c', 'copy'), person('a')], [newField('initials', 1, 0.5, 0.5, 'a', 'f1')]);
  assert.deepEqual(out.signers.map((s) => s.name), ['A']);
  assert.deepEqual(out.copies, [{ name: 'C', email: 'c@example.com' }]);
  assert.equal(out.fields[0].signer, 1);
});

test('a request is ready only when every signer can sign and every field has a signer', () => {
  const people = [person('a'), person('b')];
  const one = [newField('signature', 1, 0.5, 0.5, 'a', 'f1')];
  assert.deepEqual(problems(people, one, 'Deal'), ['Place a signature or initials field for B.']);
  assert.deepEqual(problems(people, [...one, newField('initials', 1, 0.5, 0.5, 'b', 'f2')], 'Deal'), []);
  assert.ok(problems([person('a', 'signer', { email: 'nope' })], one, '').length >= 2);
  const field = [newField('signature', 1, 0.5, 0.5, 'a', 'f9')];
  assert.deepEqual(problems([person('a', 'signer', { email: '' })], field, 'Deal'), []);
  assert.equal(problems([person('a', 'signer', { email: '', verify: true })], field, 'Deal').length, 1);
  assert.equal(problems([person('a', 'signer'), person('c', 'copy', { email: '' })], field, 'Deal').length, 1);
  const left = removePerson(people, one, 'a');
  assert.ok(problems(left.people, left.fields, 'Deal').some((p) => p.includes('nobody')));
});

test('removing a blank page removes what was on it and nothing else', () => {
  const fields = [newField('date', 1, 0.5, 0.5, 'a', 'f1'), newField('date', 3, 0.5, 0.5, 'a', 'f2')];
  const out = removeBlank({ blanks: 1, texts: [] }, fields, 3);
  assert.equal(out.prep.blanks, 0);
  assert.deepEqual(out.fields.map((f) => f.id), ['f1']);
  assert.equal(removeBlank({ blanks: 0, texts: [] }, fields, 3).fields.length, 2);
});

test('text wraps at words, cuts very long words and keeps empty lines', () => {
  assert.deepEqual(wrapText('one two three', 7, byLength), ['one two', 'three']);
  assert.deepEqual(wrapText('abcdefghij', 4, byLength), ['abcd', 'efgh', 'ij']);
  assert.deepEqual(wrapText('a\n\nb', 9, byLength), ['a', '', 'b']);
});

test('saved page text that is damaged is dropped, not trusted', () => {
  assert.deepEqual(readPrep(null), { blanks: 0, texts: [] });
  assert.deepEqual(readPrep({ blanks: 900, texts: [{ id: 1 }, 'x'] }), { blanks: 20, texts: [] });
});
