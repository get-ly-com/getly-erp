import { test } from 'node:test';
import assert from 'node:assert/strict';
import { unzipSync, strFromU8 } from 'fflate';
import {
  buildDocx, changesToSuggestions, locate, readDocxFile, readTrackedChanges, segments, toCodePoints, toUtf16, trimChange, uniqueAnchor
} from '@/lib/redline';

const BODY = 'The Supplier shall deliver within 30 days.\nPayment terms are net 60 days.\nThe Supplier shall keep records.';

test('code point and UTF-16 positions match the database', () => {
  const s = 'a😀b c';
  assert.equal(toCodePoints(s, 3), 2);
  assert.equal(toUtf16(s, 2), 3);
  assert.equal(toUtf16(s, toCodePoints(s, 5)), 5);
});

test('locate uses the remembered place, else the only match, else gives up', () => {
  assert.equal(locate(BODY, 'net 60', BODY.indexOf('net 60')), BODY.indexOf('net 60'));
  assert.equal(locate(BODY, 'net 60', 0), BODY.indexOf('net 60'));
  assert.equal(locate(BODY, 'The Supplier shall', 0), 0);
  assert.equal(locate(BODY, 'The Supplier shall', 5), -1, 'appears twice and the remembered place is wrong');
  assert.equal(locate(BODY, 'nowhere', null), -1);
});

test('uniqueAnchor grows to whole words until the passage is unique', () => {
  const at = BODY.lastIndexOf('Supplier');
  const u = uniqueAnchor(BODY, at + 2, at + 5);
  assert.ok(u.anchor.includes('Supplier'));
  assert.equal(BODY.split(u.anchor).length, 2, 'appears once');
  assert.ok(u.start <= at && u.end >= at + 'Supplier'.length);
  const ins = uniqueAnchor(BODY, BODY.indexOf(' days.'), BODY.indexOf(' days.'));
  assert.ok(ins.anchor.length > 0, 'an insertion point still gets a passage');
});

test('segments draws changes in order and leaves out overlaps', () => {
  const { segments: segs, unplaced } = segments(BODY, [
    { id: 'b', anchor: 'net 60', at: null, suggestion: 'net 45' },
    { id: 'a', anchor: '30 days', at: null, suggestion: '14 days' },
    { id: 'c', anchor: 'net 60 days', at: null, suggestion: 'net 90 days' },
    { id: 'd', anchor: 'missing text', at: null, suggestion: 'x' }
  ]);
  assert.deepEqual(segs.filter((s) => s.kind === 'change').map((s) => (s as any).id), ['a', 'b']);
  assert.deepEqual(unplaced.map((s) => s.id), ['c', 'd']);
  assert.equal(segs.map((s) => (s.kind === 'text' ? s.text : (s as any).old)).join(''), BODY, 'nothing lost');
});

test('trimChange keeps only the part that differs', () => {
  assert.deepEqual(trimChange('net 60 days', 'net 45 days'), { before: 'net ', del: '60', ins: '45', after: ' days' });
  assert.deepEqual(trimChange('keep records', 'keep'), { before: 'keep', del: ' records', ins: '', after: '' });
});

test('Word export carries real tracked changes and reads back the same', () => {
  const bytes = buildDocx('MSA', BODY, [
    { id: '1', anchor: 'net 60 days', at: null, suggestion: 'net 45 days', author: 'Pat <Acme>', created_at: '2026-12-01T10:00:00Z' },
    { id: '2', anchor: 'shall keep records', at: null, suggestion: 'shall keep records for 7 years', author: 'Pat <Acme>' },
    { id: '3', anchor: 'within 30 days', at: null, suggestion: 'within', author: 'Us' }
  ]);
  const xml = strFromU8(unzipSync(bytes)['word/document.xml']);
  assert.match(xml, /<w:del w:id="\d+" w:author="Pat &lt;Acme&gt;" w:date="2026-12-01T10:00:00Z"><w:r><w:delText xml:space="preserve">60<\/w:delText>/);
  assert.match(xml, /<w:ins [^>]*><w:r><w:t xml:space="preserve">45<\/w:t>/);
  const read = readDocxFile(bytes);
  assert.equal(read.base, BODY, 'rejecting every change gives back our text');
  assert.equal(read.changes.length, 3);
  assert.deepEqual(read.changes.map((c) => [c.old, c.new, c.author]), [
    [' 30 days', '', 'Us'], ['60', '45', 'Pat <Acme>'], ['', ' for 7 years', 'Pat <Acme>']
  ]);
});

test('tracked changes from Word become placeable suggestions', () => {
  const doc = '<w:document><w:body>'
    + '<w:p><w:r><w:t>Payment terms are net </w:t></w:r><w:del w:author="Kim"><w:r><w:delText>60</w:delText></w:r></w:del><w:ins w:author="Kim"><w:r><w:t>30</w:t></w:r></w:ins><w:r><w:t> days.</w:t></w:r></w:p>'
    + '<w:p><w:r><w:t>Fees are due in 60 days.</w:t></w:r><w:ins w:author="Kim"><w:r><w:t> No interest.</w:t></w:r></w:ins></w:p>'
    + '</w:body></w:document>';
  const read = readTrackedChanges(doc);
  assert.equal(read.base, 'Payment terms are net 60 days.\nFees are due in 60 days.');
  const body = read.base;
  const { suggestions, skipped } = changesToSuggestions(body, read);
  assert.equal(skipped.length, 0);
  assert.equal(suggestions.length, 2);
  for (const s of suggestions) {
    assert.equal(body.split(s.anchor).length, 2, `"${s.anchor}" is unique`);
    assert.equal(body.slice(toUtf16(body, s.at), toUtf16(body, s.at) + s.anchor.length), s.anchor);
  }
  const applied = suggestions.slice().sort((a, b) => b.at - a.at)
    .reduce((t, s) => t.slice(0, toUtf16(t, s.at)) + s.suggestion + t.slice(toUtf16(t, s.at) + s.anchor.length), body);
  assert.equal(applied, 'Payment terms are net 30 days.\nFees are due in 60 days. No interest.');
});

test('a Word file whose text drifted still places changes that are unique, and skips the rest', () => {
  const read = readTrackedChanges('<w:body><w:p><w:r><w:t>Term is 12 months.</w:t></w:r><w:del w:author="A"><w:r><w:delText> Renews.</w:delText></w:r></w:del></w:p></w:body>');
  const { suggestions } = changesToSuggestions('Intro line.\nTerm is 12 months. Renews.', read);
  assert.equal(suggestions.length, 1);
  assert.ok(!suggestions[0].suggestion.includes('Renews'));
});
