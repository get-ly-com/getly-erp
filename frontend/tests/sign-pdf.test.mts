import test from 'node:test';
import assert from 'node:assert/strict';
import { PDFDocument, degrees } from 'pdf-lib';
import { applyPrep, filesToPdf, recordToPdf, sha256Hex, tidyPdf } from '../lib/signPdf.ts';

const make = async (pages: [number, number][], turn = 0) => {
  const pdf = await PDFDocument.create();
  for (const size of pages) { const p = pdf.addPage(size); p.drawText('Hello'); if (turn) p.setRotation(degrees(turn)); }
  return pdf.save();
};
const quote = {
  type: 'quote' as const, id: 'q', number: 'Q-1', title: 'Quote Q-1', status: 'sent', date: '2026-12-01', until: '2026-12-31', currency: 'AED',
  lines: Array.from({ length: 70 }, (_, n) => ({ description: `Deep clean, floor ${n + 1}`, quantity: 1, unit_price: 100 })),
  subtotal: 7000, tax: 350, total: 7350, notes: null, customer: 'Blue Café', signer_name: 'Sam', signer_email: 's@example.com', print: 'x', open_request: null
};

test('a sideways scan is turned upright so fields land where they are placed', async () => {
  const tidy = await tidyPdf((await make([[600, 800]], 90)).buffer as ArrayBuffer);
  assert.equal(tidy.changed, true);
  const out = await PDFDocument.load(tidy.bytes);
  const page = out.getPage(0);
  assert.equal(page.getRotation().angle, 0);
  assert.deepEqual([Math.round(page.getWidth()), Math.round(page.getHeight())], [800, 600]);
});

test('an ordinary PDF is not touched, so its fingerprint stays the same', async () => {
  const bytes = await make([[600, 800]]);
  const tidy = await tidyPdf(bytes.slice().buffer as ArrayBuffer);
  assert.equal(tidy.changed, false);
  assert.deepEqual(tidy.bytes, bytes);
});

test('more than 20 pages is refused with a clear message', async () => {
  const bytes = await make(Array.from({ length: 21 }, () => [200, 200] as [number, number]));
  await assert.rejects(tidyPdf(bytes.buffer as ArrayBuffer), /up to 20 pages/);
});

test('a file that is not a PDF is refused', async () => {
  await assert.rejects(tidyPdf(new TextEncoder().encode('not a pdf').buffer as ArrayBuffer), /could not be read/);
  await assert.rejects(filesToPdf([new File(['x'], 'notes.exe')], ['png']), /can’t be used/);
});

test('several PDFs become one document', async () => {
  const files = [new File([await make([[200, 200]])], 'a.pdf'), new File([await make([[300, 300], [300, 300]])], 'b.PDF')];
  assert.equal((await PDFDocument.load(await filesToPdf(files, []))).getPageCount(), 3);
});

test('blank pages and text are added to a copy of the document', async () => {
  const base = await make([[600, 800]]);
  const text = { id: 't', page: 2, x: 0.1, y: 0.1, w: 0.5, text: 'First point\nSecond point', size: 12, font: 'serif' as const, bold: true, italic: false, underline: true, align: 'right' as const, list: 'number' as const };
  const out = await PDFDocument.load(await applyPrep(base, { blanks: 2, texts: [text] }));
  assert.equal(out.getPageCount(), 3);
  assert.equal(out.getPage(2).getWidth(), 600);
  assert.equal((await PDFDocument.load(base)).getPageCount(), 1);
});

test('a long quote runs onto more pages and leaves room to sign on the last one', async () => {
  const { bytes, signPage, signY } = await recordToPdf(quote, { company: 'Shine Co', paper: 'A4' });
  assert.equal((await PDFDocument.load(bytes)).getPageCount(), signPage);
  assert.ok(signPage > 1);
  assert.ok(signY > 0 && signY < 0.9);
});

test('the fingerprint changes when one byte changes', async () => {
  const a = new Uint8Array([1, 2, 3]);
  assert.equal(await sha256Hex(a), await sha256Hex(new Uint8Array([1, 2, 3])));
  assert.notEqual(await sha256Hex(a), await sha256Hex(new Uint8Array([1, 2, 4])));
});

test('cover and closing pages go around the quote and the signature stays on the quote itself', async () => {
  const short = { ...quote, lines: quote.lines.slice(0, 2) };
  const pages = async (brand: Parameters<typeof recordToPdf>[1], source = short) => {
    const out = await recordToPdf(source, brand);
    return { count: (await PDFDocument.load(out.bytes)).getPageCount(), sign: out.signPage };
  };
  const both = { cover: true, cover_title: 'Our proposal', cover_text: 'Hello\nthere', closing: true };
  assert.deepEqual(await pages({ company: 'Shine Co' }), { count: 1, sign: 1 });
  assert.deepEqual(await pages({ company: 'Shine Co', accent_color: '#1f6feb', options: { quote: both } }), { count: 3, sign: 2 });
  assert.deepEqual(await pages({ company: 'Shine Co', options: { quote: { ...both, cover: false } } }), { count: 2, sign: 1 });
  // Another document's setting does not leak in
  assert.deepEqual(await pages({ company: 'Shine Co', options: { contract: both } }), { count: 1, sign: 1 });
});
