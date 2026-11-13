// Reads the first sheet of an Excel .xlsx file in the browser, with no library: an .xlsx file is a
// zip of XML files. The zip is read from its central directory and each part is unpacked with the
// browser's own DecompressionStream. Dates stay as Excel serial numbers; the import turns them
// into dates for date columns.

const u16 = (b: DataView, o: number) => b.getUint16(o, true);
const u32 = (b: DataView, o: number) => b.getUint32(o, true);

async function inflate(data: Uint8Array): Promise<Uint8Array> {
  if (typeof (globalThis as any).DecompressionStream === 'undefined') throw new Error('This browser can’t open Excel files. Save the sheet as CSV and choose that instead.');
  const stream = new Blob([data as unknown as BlobPart]).stream().pipeThrough(new (globalThis as any).DecompressionStream('deflate-raw'));
  return new Uint8Array(await new Response(stream).arrayBuffer());
}

async function unzip(buffer: ArrayBuffer): Promise<Map<string, () => Promise<string>>> {
  const view = new DataView(buffer);
  const bytes = new Uint8Array(buffer);
  let end = -1;
  for (let i = buffer.byteLength - 22; i >= Math.max(0, buffer.byteLength - 66000); i -= 1) {
    if (u32(view, i) === 0x06054b50) { end = i; break; }
  }
  if (end < 0) throw new Error('That isn’t an Excel .xlsx file. Save it as .xlsx or CSV and try again.');
  const count = u16(view, end + 10);
  let at = u32(view, end + 16);
  const files = new Map<string, () => Promise<string>>();
  const decoder = new TextDecoder();
  for (let n = 0; n < count; n += 1) {
    if (u32(view, at) !== 0x02014b50) break;
    const method = u16(view, at + 10);
    const size = u32(view, at + 20);
    const nameLength = u16(view, at + 28);
    const extra = u16(view, at + 30);
    const comment = u16(view, at + 32);
    const local = u32(view, at + 42);
    const name = decoder.decode(bytes.subarray(at + 46, at + 46 + nameLength));
    files.set(name, async () => {
      const start = local + 30 + u16(view, local + 26) + u16(view, local + 28);
      const raw = bytes.subarray(start, start + size);
      return decoder.decode(method === 0 ? raw : await inflate(raw));
    });
    at += 46 + nameLength + extra + comment;
  }
  return files;
}

const colIndex = (ref: string) => {
  const letters = ref.replace(/[0-9]/g, '');
  let n = 0;
  for (const ch of letters) n = n * 26 + (ch.charCodeAt(0) - 64);
  return n - 1;
};

export async function readXlsx(file: File): Promise<string[][]> {
  const files = await unzip(await file.arrayBuffer());
  const parse = (xml: string) => new DOMParser().parseFromString(xml, 'application/xml');
  const shared: string[] = [];
  const sharedPart = files.get('xl/sharedStrings.xml');
  if (sharedPart) {
    const doc = parse(await sharedPart());
    Array.from(doc.getElementsByTagName('si')).forEach((si) => {
      shared.push(Array.from(si.getElementsByTagName('t')).map((t) => t.textContent || '').join(''));
    });
  }
  // The first sheet in the workbook's order
  let sheetPath = 'xl/worksheets/sheet1.xml';
  const workbook = files.get('xl/workbook.xml');
  const rels = files.get('xl/_rels/workbook.xml.rels');
  if (workbook && rels) {
    const first = parse(await workbook()).getElementsByTagName('sheet')[0];
    const rid = first?.getAttribute('r:id');
    const rel = Array.from(parse(await rels()).getElementsByTagName('Relationship')).find((r) => r.getAttribute('Id') === rid);
    const target = rel?.getAttribute('Target');
    if (target) sheetPath = target.startsWith('/') ? target.slice(1) : `xl/${target.replace(/^\.\//, '')}`;
  }
  const sheet = files.get(sheetPath);
  if (!sheet) throw new Error('The workbook has no sheet to read.');
  const doc = parse(await sheet());
  const rows: string[][] = [];
  Array.from(doc.getElementsByTagName('row')).forEach((row) => {
    const out: string[] = [];
    Array.from(row.getElementsByTagName('c')).forEach((c) => {
      const i = colIndex(c.getAttribute('r') || 'A');
      const type = c.getAttribute('t');
      let value = '';
      if (type === 's') value = shared[Number(c.getElementsByTagName('v')[0]?.textContent || -1)] ?? '';
      else if (type === 'inlineStr') value = Array.from(c.getElementsByTagName('t')).map((t) => t.textContent || '').join('');
      else value = c.getElementsByTagName('v')[0]?.textContent || '';
      while (out.length < i) out.push('');
      out[i] = value;
    });
    rows.push(out);
  });
  return rows;
}

// Excel stores dates as days since 30 December 1899
export const excelDate = (serial: number) => {
  const ms = Math.round((serial - 25569) * 86400000);
  return new Date(ms).toISOString().slice(0, 10);
};
