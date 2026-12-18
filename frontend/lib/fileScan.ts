// File scanning (migration 8680). Decides whether an uploaded file is safe to open: clean or quarantined, with
// a plain-English reason. Server only (Node crypto/zlib). Nothing here sends file content anywhere.
//
// Engines are pluggable. Each one looks at the bytes and returns findings; any finding with block: true
// quarantines the file. An engine that throws makes the result 'error': the file stays pending (unopenable)
// and is tried again later, so a broken scanner never lets a file through and never loses it.
//   builtin  structural checks below (always on)
//   clamav   self-hosted clamd, when FILE_SCAN_CLAMD_HOST is set (lib/fileScanClamd.ts)
// To add one (for example a hash-only lookup against a public malware list), implement ScanEngine and add it
// in enginesFromEnv(). Hash blocklists already apply in the database (security.file_hash_blocklist).
import { createHash } from 'crypto';
import {
  detectKind, gunzipLimited, oleFindings, pdfFindings, svgThreat, zipEntries, zipRead, ZIP64, ZipError, type Kind
} from './fileScanFormats';

export type Finding = { code: string; reason: string; block: boolean };
export type ScanInput = { bytes: Buffer; fileName: string; claimedType?: string | null; maxBytes?: number | null };
export type ScanContext = { kind: Kind; sha256: string };
export interface ScanEngine { name: string; scan(input: ScanInput, ctx: ScanContext): Promise<Finding[]> }
export type Verdict = {
  status: 'clean' | 'quarantined' | 'error';
  kind: Kind; sha256: string; reason: string | null; findings: Finding[]; engines: string[]; error: string | null;
};

// Limits for archives (zip bombs and hiding places)
export const LIMITS = {
  maxEntries: 5000,
  maxTotalUnpacked: 1024 * 1024 * 1024, // 1 GB unpacked in total
  maxRatio: 100,                         // one entry 100x bigger unpacked than packed...
  ratioMinSize: 10 * 1024 * 1024,        // ...and over 10 MB unpacked
  maxDepth: 2,                           // archives inside archives inside archives
  innerReadBytes: 20 * 1024 * 1024       // inner files read to check what they really are
};

const PROGRAM_KINDS = new Set<Kind>(['exe', 'elf', 'macho', 'script', 'class', 'lnk', 'iso']);
const KIND_WORDS: Partial<Record<Kind, string>> = {
  exe: 'a Windows program', elf: 'a Linux program', macho: 'a Mac program', script: 'a script', class: 'a Java program',
  lnk: 'a Windows shortcut that can run commands', iso: 'a disk image', html: 'a web page', svg: 'an SVG image',
  pdf: 'a PDF', zip: 'a ZIP archive', ooxml: 'an Office file', ole: 'an old-style Office file', rar: 'a RAR archive',
  '7z': 'a 7-Zip archive', gzip: 'a compressed file', jpeg: 'a JPEG image', png: 'a PNG image', text: 'plain text'
};
const kindWords = (k: Kind) => KIND_WORDS[k] || 'a different kind of file';

// What each extension must really be. Extensions not listed are not compared.
const EXPECTED: Record<string, Kind[]> = {
  pdf: ['pdf'], jpg: ['jpeg'], jpeg: ['jpeg'], jfif: ['jpeg'], png: ['png'], gif: ['gif'], webp: ['webp'],
  heic: ['heic'], heif: ['heic'], avif: ['heic'], bmp: ['bmp'], tif: ['tiff'], tiff: ['tiff'], ico: ['ico'],
  doc: ['ole'], xls: ['ole'], ppt: ['ole'], msg: ['ole'],
  docx: ['ooxml'], xlsx: ['ooxml'], pptx: ['ooxml'], odt: ['zip'], ods: ['zip'], odp: ['zip'],
  zip: ['zip', 'ooxml'], gz: ['gzip'], tgz: ['gzip'],
  txt: ['text'], csv: ['text'], tsv: ['text'], json: ['text'], xml: ['text', 'svg'], md: ['text'], log: ['text'],
  svg: ['svg'], eml: ['text', 'html'],
  mp3: ['audio'], m4a: ['audio', 'video'], wav: ['audio'], ogg: ['audio'], oga: ['audio'], flac: ['audio'],
  mp4: ['video', 'audio'], mov: ['video'], webm: ['video', 'audio'], avi: ['video'], '3gp': ['video']
};
const IMAGE = new Set<Kind>(['jpeg', 'png', 'gif', 'webp', 'heic', 'bmp', 'tiff', 'ico']);
const MEDIA = new Set<Kind>(['audio', 'video']);
const DANGEROUS_INNER = /\.(exe|com|bat|cmd|scr|pif|msi|msp|cpl|dll|sys|ocx|vbs|vbe|js|jse|jar|wsf|wsh|ps1|psm1|sh|apk|app|dmg|pkg|deb|rpm|lnk|reg|hta|inf|scf|iso|img|vhdx?|appx|msix|docm|xlsm|pptm|dotm|xltm|xlam)$/i;

export const extensionOf = (name: string) => {
  const base = name.split('/').pop() || '';
  return base.includes('.') ? base.split('.').pop()!.toLowerCase().trim() : '';
};

const block = (code: string, reason: string): Finding => ({ code, reason, block: true });
const note = (code: string, reason: string): Finding => ({ code, reason, block: false });

// ---------------------------------------------------------------------------------------------------- builtin

function archiveFindings(b: Buffer, depth: number): Finding[] {
  let entries;
  try {
    entries = zipEntries(b, LIMITS.maxEntries);
  } catch (err) {
    const why = err instanceof ZipError ? err.message : 'damaged';
    if (why === 'too many entries') return [block('zip_too_many', `The archive holds more than ${LIMITS.maxEntries.toLocaleString('en')} files, a sign of an archive bomb.`)];
    if (why === 'zip64') return [block('zip_too_big', 'The archive is too big to check.')];
    return [block('zip_damaged', 'The archive is damaged, so it could not be checked.')];
  }
  const out: Finding[] = [];
  let total = 0;
  for (const e of entries) {
    const name = e.name.replace(/\\/g, '/');
    if (e.flags & 1) { out.push(block('zip_encrypted', 'The archive is password-protected, so what is inside cannot be checked.')); break; }
    if (e.size === ZIP64 || e.compressed === ZIP64) { out.push(block('zip_too_big', 'A file inside the archive is too big to check.')); break; }
    total += e.size;
    if (e.size >= LIMITS.ratioMinSize && e.size > LIMITS.maxRatio * Math.max(1, e.compressed)) {
      out.push(block('zip_bomb', `"${name}" unpacks to ${Math.round(e.size / 1048576)} MB from ${Math.max(1, Math.round(e.compressed / 1024))} KB, a sign of an archive bomb.`));
      break;
    }
    if (/(^|\/)vbaProject\.bin$/i.test(name)) out.push(block('office_macro', 'The Office file contains macros, small programs that run inside Word, Excel or PowerPoint.'));
    else if (/(^|\/)activeX\//i.test(name)) out.push(block('office_activex', 'The Office file contains ActiveX controls, which can run code.'));
    else if (/(^|\/)embeddings\/oleObject\d*\.bin$/i.test(name)) out.push(note('office_embedded', 'The Office file has other files embedded in it.'));
    if (DANGEROUS_INNER.test(name)) out.push(block('archive_program', `The archive contains "${name}", a program or script.`));
    if (name.includes('../') || name.startsWith('/')) out.push(block('zip_path', 'The archive tries to write files outside its own folder.'));

    if (/_rels\/settings\.xml\.rels$|_rels\/document\.xml\.rels$/i.test(name)) {
      const rels = zipRead(b, e, 1024 * 1024)?.toString('utf8') || '';
      if (/attachedTemplate[^>]*TargetMode="External"|TargetMode="External"[^>]*attachedTemplate/i.test(rels)) {
        out.push(block('office_remote_template', 'The Office file loads a template from the internet when opened, a known way to slip in macros.'));
      }
    }
    // Look at what inner files really are (a program renamed to .txt inside a ZIP)
    if (e.size > 0 && e.size <= LIMITS.innerReadBytes && !name.endsWith('/') && !/\.(xml|rels)$/i.test(name)) {
      const inner = zipRead(b, e, LIMITS.innerReadBytes);
      if (inner) {
        const k = detectKind(inner);
        if (PROGRAM_KINDS.has(k)) out.push(block('archive_program', `The archive contains "${name}", which is really ${kindWords(k)}.`));
        else if (k === 'zip' || k === 'ooxml') {
          if (depth >= LIMITS.maxDepth) out.push(block('zip_nested', 'The archive has archives inside archives too many levels deep to check.'));
          else out.push(...archiveFindings(inner, depth + 1));
        } else if (k === 'rar' || k === '7z') {
          out.push(block('archive_unreadable', `The archive contains "${name}", ${kindWords(k)} that can't be checked.`));
        } else if (k === 'ole') out.push(...oleFindings(inner));
        else if (k === 'pdf') out.push(...pdfFindings(inner).filter((f) => f.block));
      }
    }
    if (out.some((f) => f.block && f.code.startsWith('zip_'))) break;
  }
  if (total > LIMITS.maxTotalUnpacked) out.push(block('zip_bomb', `The archive unpacks to more than ${Math.round(LIMITS.maxTotalUnpacked / 1073741824)} GB, a sign of an archive bomb.`));
  return out;
}

function typeFindings(input: ScanInput, kind: Kind): Finding[] {
  const ext = extensionOf(input.fileName);
  const out: Finding[] = [];
  if (PROGRAM_KINDS.has(kind)) {
    out.push(block('program', ext ? `The file is named .${ext} but it is really ${kindWords(kind)}.` : `The file is really ${kindWords(kind)}.`));
    return out;
  }
  if (kind === 'html') out.push(block('web_page', 'The file is a web page with code in it. Opened from our storage it could act as you.'));
  if (kind === 'svg') {
    const threat = svgThreat(input.bytes);
    if (threat) out.push(block('svg_script', `The SVG image contains a ${threat}, code that would run when it is opened.`));
  }
  const claimed = String(input.claimedType || '').toLowerCase();
  if (/^(text\/html|application\/xhtml|application\/x-msdownload|application\/javascript|text\/javascript)/.test(claimed) && kind !== 'html') {
    out.push(block('served_as_code', `The upload asked to be served as ${claimed}, which browsers would run.`));
  }
  const expected = EXPECTED[ext];
  if (expected && !expected.includes(kind) && kind !== 'html' && kind !== 'svg') {
    const harmless = (IMAGE.has(kind) && expected.some((k) => IMAGE.has(k))) || (MEDIA.has(kind) && expected.some((k) => MEDIA.has(k)))
      || (kind === 'text' && ['csv', 'tsv', 'txt', 'json', 'md', 'log'].includes(ext));
    if (harmless) out.push(note('type_mismatch_minor', `The file is named .${ext} but is really ${kindWords(kind)}.`));
    else out.push(block('type_mismatch', `The file is named .${ext} but it is really ${kindWords(kind)}. Files that pretend to be something else are not accepted.`));
  }
  return out;
}

export const builtinEngine: ScanEngine = {
  name: 'builtin',
  async scan(input, { kind }) {
    const out = typeFindings(input, kind);
    if (out.some((f) => f.code === 'program')) return out;
    if (kind === 'pdf') out.push(...pdfFindings(input.bytes));
    if (kind === 'ole') out.push(...oleFindings(input.bytes));
    if (kind === 'zip' || kind === 'ooxml') out.push(...archiveFindings(input.bytes, 0));
    if (kind === 'rar' || kind === '7z') {
      out.push(block('archive_unreadable', `We can't look inside ${kindWords(kind)}. Please send the files themselves, or a ZIP.`));
    }
    if (kind === 'gzip') {
      const inner = gunzipLimited(input.bytes, LIMITS.maxTotalUnpacked);
      if (!inner) out.push(block('zip_bomb', 'The compressed file is damaged or unpacks to more than 1 GB.'));
      else if (PROGRAM_KINDS.has(detectKind(inner))) out.push(block('archive_program', `The compressed file holds ${kindWords(detectKind(inner))}.`));
    }
    return out;
  }
};

// ---------------------------------------------------------------------------------------------------- run

export const sha256Of = (b: Buffer) => createHash('sha256').update(b).digest('hex');

export async function scanFile(input: ScanInput, engines: ScanEngine[] = [builtinEngine]): Promise<Verdict> {
  const sha256 = sha256Of(input.bytes);
  const kind = detectKind(input.bytes);
  const findings: Finding[] = [];
  const used: string[] = [];
  let error: string | null = null;

  if (input.maxBytes && input.bytes.length > input.maxBytes) {
    findings.push(block('too_large', `The file is ${Math.ceil(input.bytes.length / 1048576)} MB, over the ${Math.round(input.maxBytes / 1048576)} MB that can be checked here.`));
  } else {
    for (const engine of engines) {
      try {
        findings.push(...(await engine.scan(input, { kind, sha256 })));
        used.push(engine.name);
      } catch (err: any) {
        error = `${engine.name}: ${String(err?.message || err).slice(0, 200)}`;
      }
    }
  }
  const blocking = findings.filter((f) => f.block);
  // A sure "no" wins over an engine error; an error without a sure "no" leaves the file pending
  const status = blocking.length ? 'quarantined' : error ? 'error' : 'clean';
  return {
    status, kind, sha256, findings, engines: used, error,
    reason: blocking.length ? [...new Set(blocking.map((f) => f.reason))].slice(0, 3).join(' ').slice(0, 500) : null
  };
}
