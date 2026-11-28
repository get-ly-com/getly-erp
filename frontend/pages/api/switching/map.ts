import type { NextApiRequest, NextApiResponse } from 'next';
import { aiFor, textOf, type AiGate } from '@/lib/aiGate';
import { call, limit, RouteError, sendError, signedIn, subOf } from '@/lib/serverDb';
import { fieldList, TARGETS, type Target } from '@/lib/switching';

// Claude reads the headers and a few rows of each file the rules weren't sure about, and says what
// the file is and which column holds what. Only those samples leave the browser, never whole files.
// Only when the company switched AI on in Settings → AI (aiFor: own key or Get-ly AI, capped and metered);
// otherwise the page keeps the rule-based matching and says why.

type FileSample = { name: string; headers: string[]; rows: string[][]; above?: string[] };

const cap = (value: unknown, n: number) => String(value ?? '').slice(0, n);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') return res.status(405).json({ error: 'Use POST' });
  try {
    const { token, tenant, db } = signedIn(req);
    limit(`switch-map:${subOf(token)}`, 20);
    // Only members of the company get to spend its AI calls
    await call(db, 'switch_imports_list', { p_tenant: tenant });
    let ai: AiGate;
    try {
      ai = await aiFor(db, tenant, 'import_mapping');
    } catch (err: any) {
      throw new RouteError(`Columns were matched by rules. ${err?.message || 'AI is off for your company.'} Check the matches before importing.`, 503);
    }

    const files: FileSample[] = (Array.isArray(req.body?.files) ? req.body.files : []).slice(0, 12).map((f: any) => ({
      name: cap(f?.name, 120),
      headers: (Array.isArray(f?.headers) ? f.headers : []).slice(0, 60).map((h: unknown) => cap(h, 80)),
      rows: (Array.isArray(f?.rows) ? f.rows : []).slice(0, 5).map((r: unknown) => (Array.isArray(r) ? r : []).slice(0, 60).map((c) => cap(c, 60))),
      above: (Array.isArray(f?.above) ? f.above : []).slice(0, 4).map((a: unknown) => cap(a, 120))
    }));
    if (!files.length) throw new RouteError('No files to look at');
    const source = cap(req.body?.source, 40);

    const targets = TARGETS.map(({ id, label }) => {
      const fields = fieldList(id).map((f) => `${f.key}${f.required ? '*' : ''} (${f.label})`).join(', ');
      return `- ${id}: ${label}. Fields: ${fields}`;
    }).join('\n');

    const prompt = [
      `A business is moving its books to Get-ly from ${source || 'another accounting system'} (QuickBooks, Xero, Sage, Tally, Odoo or a spreadsheet).`,
      'For each exported file below, say which kind of file it is and which column index (0-based) holds each field. Use -1 for a field the file does not have.',
      'Kinds and their fields (* = needed):',
      targets,
      'Notes: a trial balance needs either debit and credit columns or one balance column. Prefer year-to-date or closing columns over period movement columns. For open invoices and bills, "balance" is the amount still owed (amount due, open balance, residual), "total" is the original amount. A file that holds both customers and suppliers is "customers". Use null for a file that is none of these.',
      'Reply with JSON only, no prose: {"files":[{"index":0,"target":"trial_balance","mapping":{"name":0,"debit":1}}]}',
      '',
      ...files.map((f, i) => [
        `File ${i}: ${f.name}`,
        f.above?.length ? `Lines above the header: ${f.above.join(' | ')}` : '',
        `Headers: ${JSON.stringify(f.headers)}`,
        `First rows: ${JSON.stringify(f.rows)}`
      ].filter(Boolean).join('\n'))
    ].join('\n');

    const reply = await ai.call({ max_tokens: 2000, messages: [{ role: 'user', content: prompt }] });
    const text = textOf(reply.content);
    const json = JSON.parse((/\{[\s\S]*\}/.exec(text) || ['{}'])[0]);
    const known = new Set<string>(TARGETS.map((t) => t.id));
    const out = (Array.isArray(json?.files) ? json.files : []).map((f: any) => {
      const index = Number(f?.index);
      const file = files[index];
      if (!file) return null;
      const target = known.has(f?.target) ? (f.target as Target) : null;
      const mapping: Record<string, number> = {};
      if (target) {
        fieldList(target).forEach(({ key }) => {
          const at = Number(f?.mapping?.[key]);
          mapping[key] = Number.isInteger(at) && at >= 0 && at < file.headers.length ? at : -1;
        });
      }
      return { index, target, mapping };
    }).filter(Boolean);
    res.status(200).json({ files: out });
  } catch (err: any) {
    if (err instanceof SyntaxError) return res.status(502).json({ error: 'Claude’s answer couldn’t be read. The rule-based matching is kept.' });
    sendError(res, err);
  }
}
