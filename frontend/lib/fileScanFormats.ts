// File scanning (migration 8680): reading inside files without running them. Magic bytes, ZIP and OOXML
// directories, PDF names, OLE (old Office) storage names. Pure Node: Buffer and zlib only, no network.
import { inflateRawSync, inflateSync, gunzipSync } from 'zlib';

export type Kind =
  | 'pdf' | 'jpeg' | 'png' | 'gif' | 'webp' | 'heic' | 'bmp' | 'tiff' | 'ico'
  | 'zip' | 'ooxml' | 'ole' | 'rar' | '7z' | 'gzip'
  | 'exe' | 'elf' | 'macho' | 'script' | 'class' | 'iso' | 'lnk'
  | 'html' | 'svg' | 'text' | 'audio' | 'video' | 'unknown';

const ascii = (b: Buffer, from: number, to: number) => b.toString('latin1', from, Math.min(to, b.length));
const startsWith = (b: Buffer, bytes: number[], at = 0) => bytes.every((x, i) => b[at + i] === x);

// What the bytes really are, whatever the name says
export function detectKind(b: Buffer): Kind {
  if (b.length === 0) return 'text';
  if (ascii(b, 0, 1024).includes('%PDF-')) return 'pdf';
  if (startsWith(b, [0xff, 0xd8, 0xff])) return 'jpeg';
  if (startsWith(b, [0x89, 0x50, 0x4e, 0x47])) return 'png';
  if (ascii(b, 0, 6) === 'GIF87a' || ascii(b, 0, 6) === 'GIF89a') return 'gif';
  if (ascii(b, 0, 4) === 'RIFF' && ascii(b, 8, 12) === 'WEBP') return 'webp';
  if (ascii(b, 0, 4) === 'RIFF' && (ascii(b, 8, 12) === 'WAVE' || ascii(b, 8, 12) === 'AVI ')) return ascii(b, 8, 12) === 'WAVE' ? 'audio' : 'video';
  if (ascii(b, 4, 8) === 'ftyp') {
    const brand = ascii(b, 8, 12);
    if (/^(heic|heix|hevc|heim|heis|mif1|msf1|avif)$/.test(brand)) return 'heic';
    return /^M4[AB] /.test(brand) ? 'audio' : 'video';
  }
  if (startsWith(b, [0x1a, 0x45, 0xdf, 0xa3])) return 'video';
  if (ascii(b, 0, 3) === 'ID3' || (b[0] === 0xff && (b[1] & 0xe0) === 0xe0) || ascii(b, 0, 4) === 'OggS' || ascii(b, 0, 4) === 'fLaC') return 'audio';
  if (ascii(b, 0, 2) === 'BM' && b.length > 26 && b.readUInt32LE(2) <= b.length + 1024) return 'bmp';
  if (ascii(b, 0, 4) === 'II*\0' || ascii(b, 0, 4) === 'MM\0*') return 'tiff';
  if (startsWith(b, [0, 0, 1, 0])) return 'ico';
  if (ascii(b, 0, 2) === 'MZ') return 'exe';
  if (startsWith(b, [0x7f, 0x45, 0x4c, 0x46])) return 'elf';
  if ([[0xfe, 0xed, 0xfa, 0xce], [0xfe, 0xed, 0xfa, 0xcf], [0xce, 0xfa, 0xed, 0xfe], [0xcf, 0xfa, 0xed, 0xfe]].some((m) => startsWith(b, m))) return 'macho';
  if (startsWith(b, [0xca, 0xfe, 0xba, 0xbe])) return b.length > 8 && b.readUInt32BE(4) < 40 ? 'macho' : 'class';
  if (startsWith(b, [0x4c, 0, 0, 0, 0x01, 0x14, 0x02, 0])) return 'lnk';
  if (ascii(b, 0x8001, 0x8006) === 'CD001' || ascii(b, 0x8801, 0x8806) === 'CD001' || ascii(b, 0x9001, 0x9006) === 'CD001') return 'iso';
  if (startsWith(b, [0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1])) return 'ole';
  if (ascii(b, 0, 4) === 'PK\x03\x04' || ascii(b, 0, 4) === 'PK\x05\x06') {
    return zipNames(b).some((n) => n === '[Content_Types].xml') ? 'ooxml' : 'zip';
  }
  if (ascii(b, 0, 4) === 'Rar!') return 'rar';
  if (startsWith(b, [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c])) return '7z';
  if (startsWith(b, [0x1f, 0x8b])) return 'gzip';
  if (ascii(b, 0, 2) === '#!') return 'script';
  return textKind(b);
}

// Text, a web page or an SVG; 'unknown' for binary we do not recognise
function textKind(b: Buffer): Kind {
  const head = b.subarray(0, 65536);
  let control = 0;
  for (const x of head) if (x === 0 || (x < 9) || (x > 13 && x < 32 && x !== 27)) control += 1;
  // UTF-16 text has many zero bytes; treat a BOM as text
  const utf16 = startsWith(b, [0xff, 0xfe]) || startsWith(b, [0xfe, 0xff]);
  if (!utf16 && control > head.length * 0.02) return 'unknown';
  const t = (utf16 ? head.toString('utf16le') : head.toString('utf8')).replace(/^﻿/, '').toLowerCase();
  if (/<svg[\s>]/.test(t)) return 'svg';
  if (/^\s*(<!doctype html|<html[\s>]|<head[\s>]|<body[\s>]|<script[\s>])/.test(t) || /<script[\s>]|<iframe[\s>]|<object[\s>]|<embed[\s>]/.test(t)) return 'html';
  return 'text';
}

// Script in an SVG: script tags, event handlers, javascript: links, foreign HTML
export function svgThreat(b: Buffer): string | null {
  const t = b.toString('utf8').toLowerCase();
  if (/<script[\s>]/.test(t)) return 'script';
  if (/\son[a-z]+\s*=/.test(t)) return 'event handler';
  if (/javascript:|vbscript:|data:text\/html/.test(t)) return 'script link';
  if (/<foreignobject[\s>]/.test(t)) return 'embedded web page';
  return null;
}

// ---------------------------------------------------------------------------------------------------- ZIP

export type ZipEntry = { name: string; flags: number; method: number; compressed: number; size: number; offset: number };

const EOCD = 0x06054b50;
const CEN = 0x02014b50;
const LOC = 0x04034b50;
export const ZIP64 = 0xffffffff;

export class ZipError extends Error {}

// The central directory. Throws ZipError when it cannot be read.
export function zipEntries(b: Buffer, maxEntries = 100000): ZipEntry[] {
  let end = -1;
  for (let i = b.length - 22; i >= Math.max(0, b.length - 65557); i -= 1) {
    if (b.readUInt32LE(i) === EOCD) { end = i; break; }
  }
  if (end < 0) throw new ZipError('no directory');
  const count = b.readUInt16LE(end + 10);
  const dirOffset = b.readUInt32LE(end + 16);
  if (count === 0xffff || dirOffset === ZIP64) throw new ZipError('zip64');
  if (count > maxEntries) throw new ZipError('too many entries');
  const out: ZipEntry[] = [];
  let p = dirOffset;
  for (let i = 0; i < count; i += 1) {
    if (p + 46 > b.length || b.readUInt32LE(p) !== CEN) throw new ZipError('damaged directory');
    const nameLen = b.readUInt16LE(p + 28);
    const extraLen = b.readUInt16LE(p + 30);
    const commentLen = b.readUInt16LE(p + 32);
    out.push({
      flags: b.readUInt16LE(p + 8), method: b.readUInt16LE(p + 10),
      compressed: b.readUInt32LE(p + 20), size: b.readUInt32LE(p + 24), offset: b.readUInt32LE(p + 42),
      name: b.toString('utf8', p + 46, p + 46 + nameLen)
    });
    p += 46 + nameLen + extraLen + commentLen;
  }
  return out;
}

export function zipNames(b: Buffer): string[] {
  try { return zipEntries(b).map((e) => e.name); } catch { return []; }
}

// One entry's bytes, at most maxOut long. Null when it cannot be read (encrypted, unknown method, damaged).
export function zipRead(b: Buffer, e: ZipEntry, maxOut: number): Buffer | null {
  if (e.flags & 1) return null;
  const p = e.offset;
  if (p + 30 > b.length || b.readUInt32LE(p) !== LOC) return null;
  const start = p + 30 + b.readUInt16LE(p + 26) + b.readUInt16LE(p + 28);
  const data = b.subarray(start, start + e.compressed);
  try {
    if (e.method === 0) return data.subarray(0, maxOut);
    if (e.method === 8) return inflateRawSync(data, { maxOutputLength: maxOut });
  } catch {
    return null; // damaged, or bigger than maxOut
  }
  return null;
}

// ---------------------------------------------------------------------------------------------------- PDF

// PDF names can be written with #xx escapes (/J#61vaScript); undo them before looking
const pdfNames = (s: string) => s.replace(/\/([A-Za-z0-9#]+)/g, (_m, n: string) => '/' + n.replace(/#([0-9a-fA-F]{2})/g, (_x, h) => String.fromCharCode(parseInt(h, 16))));

const PDF_RULES: { re: RegExp; code: string; reason: string; block: boolean }[] = [
  { re: /\/(JavaScript|JS)\b/, code: 'pdf_javascript', reason: 'The PDF contains JavaScript, which runs when it is opened.', block: true },
  { re: /\/Launch\b/, code: 'pdf_launch', reason: 'The PDF tries to start a program on the computer that opens it.', block: true },
  { re: /\/EmbeddedFiles?\b/, code: 'pdf_embedded_file', reason: 'The PDF has another file hidden inside it.', block: true },
  { re: /\/RichMedia\b/, code: 'pdf_rich_media', reason: 'The PDF contains Flash or other active media.', block: true },
  { re: /\/ImportData\b/, code: 'pdf_import', reason: 'The PDF loads data from outside the file.', block: true },
  { re: /\/XFA\b/, code: 'pdf_xfa', reason: 'The PDF is an XFA form, which can carry scripts.', block: false },
  { re: /\/SubmitForm\b/, code: 'pdf_submit', reason: 'The PDF form can send what is typed into it to a web address.', block: false }
];

export type PdfFinding = { code: string; reason: string; block: boolean };

// Plain text of the PDF plus the inside of its compressed object streams (where names can hide)
function pdfText(b: Buffer, maxInflated: number): { text: string; unread: number } {
  const raw = b.toString('latin1');
  let text = raw;
  let budget = maxInflated;
  let unread = 0;
  const re = /\/(ObjStm|Filter\s*\/FlateDecode)[\s\S]{0,400}?stream\r?\n/g;
  let m: RegExpExecArray | null;
  let n = 0;
  while ((m = re.exec(raw)) && n < 500) {
    n += 1;
    const start = m.index + m[0].length;
    const stop = raw.indexOf('endstream', start);
    if (stop < 0) break;
    if (!/\/ObjStm/.test(m[0]) && !/\/Type\s*\/(ObjStm|XObject)/.test(raw.slice(Math.max(0, m.index - 200), m.index))) {
      // Only object streams and small streams can hold names; skip big image/content streams
      if (stop - start > 2 * 1024 * 1024) continue;
    }
    if (budget <= 0) { unread += 1; continue; }
    try {
      const out = inflateSync(b.subarray(start, stop), { maxOutputLength: budget });
      budget -= out.length;
      text += '\n' + out.toString('latin1');
    } catch { /* not deflate or damaged: the raw text was still checked */ }
    re.lastIndex = stop;
  }
  return { text, unread };
}

export function pdfFindings(b: Buffer, maxInflated = 32 * 1024 * 1024): PdfFinding[] {
  const { text, unread } = pdfText(b, maxInflated);
  const names = pdfNames(text);
  const out: PdfFinding[] = PDF_RULES.filter((r) => r.re.test(names)).map(({ code, reason, block }) => ({ code, reason, block }));
  if (/\/(OpenAction|AA)\b/.test(names) && out.some((f) => f.code === 'pdf_javascript' || f.code === 'pdf_launch')) {
    out.push({ code: 'pdf_auto_action', reason: 'It is set to run that as soon as the PDF opens.', block: true });
  }
  if (unread) out.push({ code: 'pdf_partly_read', reason: 'Some compressed parts were too big to read fully.', block: false });
  return out;
}

// ---------------------------------------------------------------------------------------------------- OLE

// Old Office files (.doc, .xls, .ppt) keep macros in storages named _VBA_PROJECT / Macros, stored as UTF-16
const utf16 = (s: string) => Buffer.from(s, 'utf16le');
const OLE_MACRO = [utf16('_VBA_PROJECT'), utf16('VBA'), utf16('Macros')];
const OLE_PACKAGE = utf16('\u0001Ole10Native');

export function oleFindings(b: Buffer): PdfFinding[] {
  const out: PdfFinding[] = [];
  if (b.includes(OLE_MACRO[0]) || (b.includes(OLE_MACRO[2]) && b.includes(OLE_MACRO[1]))) {
    out.push({ code: 'office_macro', reason: 'The Office file contains macros, small programs that run inside Word, Excel or PowerPoint.', block: true });
  }
  if (b.includes(OLE_PACKAGE)) {
    out.push({ code: 'office_package', reason: 'The Office file has another file packed inside it, a common way to hide a program.', block: true });
  }
  return out;
}

export const gunzipLimited = (b: Buffer, maxOut: number): Buffer | null => {
  try { return gunzipSync(b, { maxOutputLength: maxOut }); } catch { return null; }
};
