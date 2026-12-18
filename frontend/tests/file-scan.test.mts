import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:net';
import { deflateRawSync, deflateSync, gzipSync } from 'node:zlib';
import { builtinEngine, extensionOf, scanFile, type ScanEngine } from '@/lib/fileScan';
import { detectKind, pdfFindings } from '@/lib/fileScanFormats';
import { clamdEngine, clamdFindings } from '@/lib/fileScanClamd';
import { enginesFromEnv, scanJob, sweep, type Job, type RecordArgs, type ScanDeps } from '@/lib/fileScanServer';
import { FileBlockedError, requestScan, scanUploads } from '@/lib/fileScanClient';

// File scanning (migration 8680). Fixtures are built here and only LOOK dangerous: a few magic bytes or
// names, never working malware.

// ---------------------------------------------------------------- tiny ZIP writer for fixtures
type ZipFile = { name: string; data: Buffer; store?: boolean; encrypted?: boolean; fakeSize?: number };
function zip(files: ZipFile[]): Buffer {
  const locals: Buffer[] = [];
  const centrals: Buffer[] = [];
  let offset = 0;
  for (const f of files) {
    const body = f.store ? f.data : deflateRawSync(f.data);
    const name = Buffer.from(f.name, 'utf8');
    const flags = f.encrypted ? 1 : 0;
    const method = f.store ? 0 : 8;
    const size = f.fakeSize ?? f.data.length;
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0); local.writeUInt16LE(20, 4); local.writeUInt16LE(flags, 6); local.writeUInt16LE(method, 8);
    local.writeUInt32LE(body.length, 18); local.writeUInt32LE(size, 22); local.writeUInt16LE(name.length, 26);
    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0); central.writeUInt16LE(20, 4); central.writeUInt16LE(20, 6); central.writeUInt16LE(flags, 8);
    central.writeUInt16LE(method, 10); central.writeUInt32LE(body.length, 20); central.writeUInt32LE(size, 24);
    central.writeUInt16LE(name.length, 28); central.writeUInt32LE(offset, 42);
    locals.push(local, name, body);
    centrals.push(central, name);
    offset += 30 + name.length + body.length;
  }
  const dir = Buffer.concat(centrals);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0); end.writeUInt16LE(files.length, 8); end.writeUInt16LE(files.length, 10);
  end.writeUInt32LE(dir.length, 12); end.writeUInt32LE(offset, 16);
  return Buffer.concat([...locals, dir, end]);
}

const PROGRAM = Buffer.concat([Buffer.from('MZ'), Buffer.alloc(200, 0x90)]); // looks like a Windows program header, does nothing
const PDF = (body: string) => Buffer.from(`%PDF-1.7\n1 0 obj << /Type /Catalog ${body} >> endobj\ntrailer << /Root 1 0 R >>\n%%EOF\n`, 'latin1');
const CONTENT_TYPES = { name: '[Content_Types].xml', data: Buffer.from('<?xml version="1.0"?><Types/>') };
const DOCX = (extra: ZipFile[] = []) => zip([CONTENT_TYPES, { name: 'word/document.xml', data: Buffer.from('<w:document/>') }, ...extra]);
const OLE = (inside: string) => Buffer.concat([Buffer.from([0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1]), Buffer.alloc(504), Buffer.from(inside, 'utf16le'), Buffer.alloc(64)]);
const JPEG = Buffer.concat([Buffer.from([0xff, 0xd8, 0xff, 0xe0]), Buffer.alloc(100)]);

const scan = (bytes: Buffer, fileName: string, claimedType?: string, maxBytes?: number) => scanFile({ bytes, fileName, claimedType, maxBytes });
const codes = (v: { findings: { code: string }[] }) => v.findings.map((f) => f.code);

// ---------------------------------------------------------------- real type vs name

test('a clean PDF, image, text and Office file pass', async () => {
  for (const [bytes, name] of [[PDF('/Pages 2 0 R'), 'bill.pdf'], [JPEG, 'receipt.jpg'], [Buffer.from('a,b\n1,2\n'), 'list.csv'], [DOCX(), 'cv.docx']] as const) {
    const v = await scan(bytes, name);
    assert.equal(v.status, 'clean', `${name}: ${v.reason}`);
    assert.match(v.sha256, /^[0-9a-f]{64}$/);
    assert.deepEqual(v.engines, ['builtin']);
  }
});

test('a program renamed to .pdf is quarantined with a plain reason', async () => {
  const v = await scan(PROGRAM, 'invoice.pdf');
  assert.equal(v.status, 'quarantined');
  assert.equal(v.kind, 'exe');
  assert.match(v.reason!, /named \.pdf but it is really a Windows program/);
});

test('Linux, Mac, Java programs, scripts, shortcuts and disk images are caught by their bytes', async () => {
  const iso = Buffer.alloc(0x8010); iso.write('CD001', 0x8001, 'latin1');
  const cases: [Buffer, string][] = [
    [Buffer.from([0x7f, 0x45, 0x4c, 0x46, 2, 1, 1]), 'elf'], [Buffer.from([0xcf, 0xfa, 0xed, 0xfe, 7, 0, 0, 1]), 'macho'],
    [Buffer.from([0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 52]), 'class'], [Buffer.from('#!/bin/sh\necho hi\n'), 'script'],
    [Buffer.from([0x4c, 0, 0, 0, 1, 0x14, 2, 0, 0, 0]), 'lnk'], [iso, 'iso']
  ];
  for (const [bytes, kind] of cases) {
    assert.equal(detectKind(bytes), kind);
    assert.equal((await scan(bytes, 'notes.txt')).status, 'quarantined', kind);
  }
});

test('a JPEG named .png is allowed (harmless mix-up) but a ZIP named .pdf is not', async () => {
  const v = await scan(JPEG, 'photo.png');
  assert.equal(v.status, 'clean');
  assert.deepEqual(codes(v), ['type_mismatch_minor']);
  assert.equal((await scan(zip([{ name: 'a.txt', data: Buffer.from('x') }]), 'contract.pdf')).status, 'quarantined');
});

test('web pages and script-carrying SVGs are blocked; plain SVGs pass', async () => {
  assert.equal((await scan(Buffer.from('<html><body><script>alert(1)</script></body></html>'), 'readme.txt')).status, 'quarantined');
  assert.equal((await scan(Buffer.from('<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"></svg>'), 'logo.svg')).status, 'quarantined');
  assert.equal((await scan(Buffer.from('<svg><a href="javascript:alert(1)"/></svg>'), 'logo.svg')).status, 'quarantined');
  assert.equal((await scan(Buffer.from('<svg xmlns="http://www.w3.org/2000/svg"><rect width="5" height="5"/></svg>'), 'logo.svg')).status, 'clean');
});

test('text uploaded as text/html is blocked so storage never serves it as a page', async () => {
  const v = await scan(Buffer.from('hello'), 'note.txt', 'text/html');
  assert.equal(v.status, 'quarantined');
  assert.deepEqual(codes(v), ['served_as_code']);
});

// ---------------------------------------------------------------- PDF

test('PDFs with JavaScript, launch actions or hidden files are quarantined', async () => {
  const js = await scan(PDF('/OpenAction << /S /JavaScript /JS (app.alert(1)) >>'), 'a.pdf');
  assert.equal(js.status, 'quarantined');
  assert.ok(codes(js).includes('pdf_javascript') && codes(js).includes('pdf_auto_action'));
  assert.ok(codes(await scan(PDF('/OpenAction << /S /Launch /F (cmd.exe) >>'), 'a.pdf')).includes('pdf_launch'));
  assert.ok(codes(await scan(PDF('/Names << /EmbeddedFiles 3 0 R >>'), 'a.pdf')).includes('pdf_embedded_file'));
});

test('PDF names hidden with #xx escapes or inside compressed object streams are still found', async () => {
  assert.ok(pdfFindings(PDF('/S /J#61vaScript')).some((f) => f.code === 'pdf_javascript'));
  const packed = deflateSync(Buffer.from('<< /S /JavaScript /JS (x) >>'));
  const pdf = Buffer.concat([Buffer.from('%PDF-1.7\n5 0 obj << /Type /ObjStm /N 1 /First 4 /Filter /FlateDecode >>\nstream\n', 'latin1'), packed, Buffer.from('\nendstream\nendobj\n%%EOF', 'latin1')]);
  const v = await scan(pdf, 'packed.pdf');
  assert.equal(v.status, 'quarantined', JSON.stringify(v.findings));
});

test('an XFA form is noted but not blocked', async () => {
  const v = await scan(PDF('/AcroForm << /XFA 4 0 R >>'), 'tax-form.pdf');
  assert.equal(v.status, 'clean');
  assert.deepEqual(codes(v), ['pdf_xfa']);
});

// ---------------------------------------------------------------- Office

test('Word/Excel files with macros are quarantined (new and old formats)', async () => {
  const docx = await scan(DOCX([{ name: 'word/vbaProject.bin', data: Buffer.from('x') }]), 'cv.docx');
  assert.equal(docx.status, 'quarantined');
  assert.match(docx.reason!, /macros/);
  assert.equal((await scan(OLE('_VBA_PROJECT_CUR'), 'old.xls')).status, 'quarantined');
  assert.equal((await scan(OLE('\u0001Ole10Native'), 'old.doc')).status, 'quarantined');
  assert.equal((await scan(OLE('WordDocument'), 'old.doc')).status, 'clean');
});

test('a Word file pulling a template from the internet is quarantined', async () => {
  const rels = '<Relationships><Relationship Id="r1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/attachedTemplate" Target="http://evil.example/t.dotm" TargetMode="External"/></Relationships>';
  const v = await scan(DOCX([{ name: 'word/_rels/settings.xml.rels', data: Buffer.from(rels) }]), 'letter.docx');
  assert.ok(codes(v).includes('office_remote_template'));
});

// ---------------------------------------------------------------- archives

test('archives holding programs, even renamed ones, are quarantined', async () => {
  assert.ok(codes(await scan(zip([{ name: 'docs/setup.exe', data: Buffer.from('x') }]), 'files.zip')).includes('archive_program'));
  const renamed = await scan(zip([{ name: 'readme.txt', data: PROGRAM }]), 'files.zip');
  assert.equal(renamed.status, 'quarantined');
  assert.match(renamed.reason!, /readme\.txt.*really a Windows program/);
});

test('zip bombs, password-protected and too-deep archives are quarantined', async () => {
  const bomb = await scan(zip([{ name: 'zeros.bin.txt', data: Buffer.alloc(20 * 1024 * 1024) }]), 'big.zip');
  assert.ok(codes(bomb).includes('zip_bomb'), JSON.stringify(bomb.findings));
  const lying = await scan(zip([{ name: 'a.txt', data: Buffer.from('x'), store: true, fakeSize: 2_000_000_000 }]), 'x.zip');
  assert.ok(codes(lying).includes('zip_bomb'));
  assert.ok(codes(await scan(zip([{ name: 'a.txt', data: Buffer.from('x'), encrypted: true }]), 'x.zip')).includes('zip_encrypted'));
  let nested = zip([{ name: 'deep.txt', data: Buffer.from('x') }]);
  for (let i = 0; i < 4; i += 1) nested = zip([{ name: `level${i}.zip`, data: nested }]);
  assert.ok(codes(await scan(nested, 'nest.zip')).includes('zip_nested'));
  assert.ok(codes(await scan(zip([{ name: '../../etc/x', data: Buffer.from('x') }]), 'x.zip')).includes('zip_path'));
  assert.equal((await scan(Buffer.from('PK\x03\x04broken', 'latin1'), 'x.zip')).status, 'quarantined');
});

test('RAR and 7z cannot be looked inside, so they are held; gzip of a program too', async () => {
  assert.match((await scan(Buffer.from('Rar!\x1a\x07\x00', 'latin1'), 'x.rar')).reason!, /can't look inside/);
  assert.equal((await scan(gzipSync(PROGRAM), 'x.gz')).status, 'quarantined');
  assert.equal((await scan(gzipSync(Buffer.from('hello')), 'x.gz')).status, 'clean');
});

test('files over the size that can be checked are quarantined, not opened', async () => {
  const v = await scan(Buffer.alloc(3 * 1024 * 1024), 'x.txt', null as any, 1024 * 1024);
  assert.deepEqual(codes(v), ['too_large']);
  assert.equal(v.status, 'quarantined');
});

// ---------------------------------------------------------------- engines

const failing: ScanEngine = { name: 'broken', scan: async () => { throw new Error('engine down'); } };

test('an engine failure leaves the file pending (error), unless another check already said no', async () => {
  const pending = await scanFile({ bytes: Buffer.from('fine'), fileName: 'a.txt' }, [builtinEngine, failing]);
  assert.equal(pending.status, 'error');
  assert.match(pending.error!, /broken: engine down/);
  const sure = await scanFile({ bytes: PROGRAM, fileName: 'a.txt' }, [builtinEngine, failing]);
  assert.equal(sure.status, 'quarantined');
});

test('engines from env: builtin always, ClamAV only when a host is set', () => {
  assert.deepEqual(enginesFromEnv({}).map((e) => e.name), ['builtin']);
  assert.deepEqual(enginesFromEnv({ FILE_SCAN_CLAMD_HOST: 'clamav.internal' }).map((e) => e.name), ['builtin', 'clamav']);
});

test('clamd replies: OK is clean, FOUND quarantines, anything else is an error', () => {
  assert.deepEqual(clamdFindings('stream: OK'), []);
  assert.match(clamdFindings('stream: Win.Test.EICAR_HDB-1 FOUND')[0].reason, /EICAR/);
  assert.throws(() => clamdFindings('INSTREAM size limit exceeded. ERROR'), /clamd/);
});

test('clamd INSTREAM protocol against a fake daemon', async () => {
  let received = Buffer.alloc(0);
  const server = createServer((socket) => {
    socket.on('data', (d) => { received = Buffer.concat([received, d]); });
    socket.on('end', () => socket.end('stream: Fake.Signature FOUND\0'));
  });
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()));
  const port = (server.address() as any).port;
  try {
    const v = await scanFile({ bytes: Buffer.from('harmless test bytes'), fileName: 'a.txt' }, [builtinEngine, clamdEngine({ host: '127.0.0.1', port })]);
    assert.equal(v.status, 'quarantined');
    assert.match(v.reason!, /Fake\.Signature/);
    assert.equal(received.subarray(0, 10).toString('latin1'), 'zINSTREAM\0');
    assert.equal(received.readUInt32BE(10), 19);
    assert.equal(received.subarray(received.length - 4).readUInt32BE(0), 0);
  } finally {
    server.close();
  }
  const down = await scanFile({ bytes: Buffer.from('x'), fileName: 'a.txt' }, [clamdEngine({ host: '127.0.0.1', port, timeoutMs: 2000 })]);
  assert.equal(down.status, 'error');
});

// ---------------------------------------------------------------- server flow (fake database and storage)

function fakeDeps(files: Record<string, Buffer>, jobs: Job[]) {
  const recorded: RecordArgs[] = [];
  const queue = [...jobs];
  const deps: ScanDeps = {
    engines: [builtinEngine],
    claim: async (bucket, name) => (bucket ? queue.filter((j) => j.bucket === bucket && j.name === name) : queue.splice(0, 2)),
    download: async (_b, name) => { if (!files[name]) throw new Error('Object not found'); return files[name]; },
    record: async (args) => {
      recorded.push(args);
      return { id: args.p_id, status: args.p_status === 'error' ? 'pending' : args.p_status, reason: args.p_reason ?? null };
    }
  };
  return { deps, recorded };
}
const job = (id: number, name: string): Job => ({ id, bucket: 'record-files', name, file_name: name.split('/').pop()!, claimed_type: null, attempts: 1, max_bytes: 104857600 });

test('scanJob records the verdict with hash and type; a missing file is an error, not clean', async () => {
  const { deps, recorded } = fakeDeps({ 't/bill.pdf': PROGRAM }, []);
  assert.equal((await scanJob(job(1, 't/bill.pdf'), deps)).status, 'quarantined');
  assert.equal(recorded[0].p_detected_type, 'exe');
  assert.match(String(recorded[0].p_sha256), /^[0-9a-f]{64}$/);
  assert.equal((await scanJob(job(2, 't/gone.pdf'), deps)).status, 'pending');
  assert.equal(recorded[1].p_status, 'error');
  assert.match(String(recorded[1].p_error), /download: Object not found/);
});

test('sweep works through everything waiting', async () => {
  const { deps } = fakeDeps({ 'a.txt': Buffer.from('ok'), 'b.txt': PROGRAM, 'c.txt': Buffer.from('ok') }, [job(1, 'a.txt'), job(2, 'b.txt'), job(3, 'c.txt')]);
  assert.deepEqual(await sweep(deps, 5000), { scanned: 3, quarantined: 1 });
});

// ---------------------------------------------------------------- browser upload hook

function fakeStorage() {
  const calls: string[] = [];
  return {
    calls,
    storage: {
      from: (bucket: string) => ({
        upload: async (path: string) => { calls.push(`${bucket}/${path}`); return { data: { path }, error: null }; },
        createSignedUrl: async () => ({ data: null, error: null })
      })
    }
  };
}
const answering = (body: unknown, ok = true) => (async () => ({ ok, json: async () => body })) as unknown as typeof fetch;

test('uploads to company buckets are checked; a dangerous one comes back as an error with the reason', async () => {
  const { storage } = fakeStorage();
  scanUploads(storage, answering({ status: 'quarantined', reason: 'The PDF contains JavaScript.' }));
  const r = await storage.from('record-files').upload('t/x.pdf', Buffer.from('x'));
  assert.ok(r.error instanceof FileBlockedError);
  assert.match(r.error.message, /blocked for safety\. The PDF contains JavaScript/);
});

test('clean, still-waiting and unreachable checks keep the upload; other buckets are not touched', async () => {
  for (const fetcher of [answering({ status: 'clean' }), answering({ status: 'pending' }), answering({}, false),
                         (async () => { throw new Error('offline'); }) as unknown as typeof fetch]) {
    const { storage } = fakeStorage();
    scanUploads(storage, fetcher);
    const r = await storage.from('hr-documents').upload('t/cv.pdf', Buffer.from('x'));
    assert.equal(r.error, null);
  }
  let asked = false;
  const { storage } = fakeStorage();
  scanUploads(storage, (async () => { asked = true; return { ok: true, json: async () => ({ status: 'quarantined' }) }; }) as unknown as typeof fetch);
  const r = await storage.from('shop-media').upload('t/p.png', Buffer.from('x'));
  assert.equal(r.error, null);
  assert.equal(asked, false);
});

test('requestScan gives up after the wait and reports pending', async () => {
  const slow = ((_u: string, init: any) => new Promise((_r, reject) => init.signal.addEventListener('abort', () => reject(new Error('aborted'))))) as unknown as typeof fetch;
  assert.deepEqual(await requestScan('record-files', 'x', slow, 20), { status: 'pending' });
});

test('extensionOf reads the last extension only', () => {
  assert.equal(extensionOf('t/a/Report.Final.PDF'), 'pdf');
  assert.equal(extensionOf('noext'), '');
});
