// Export guard (migration 8660): the check every download made with downloadCsv (lib/csv.ts) or downloadXlsx
// (lib/xlsxWrite.ts) passes through, like the AI guard sits inside send() in lib/claude.ts.
//
//   allow           the file is made; columns the company hides for this role are replaced with [hidden], a
//                   watermark line is added when the company turned it on, and the export is logged.
//   needs_approval  nothing is downloaded; the person can send a request to the owner and export again once approved.
//   block           nothing is downloaded; the plain reason is shown.
//
// If the guard cannot be asked (signed out, a public page, the database function not there yet, the network
// failed) the download goes ahead as it always did. Only a "block" or "needs approval" answer stops it.
import { confirmDialog } from '@/components/ConfirmDialog';
import { toast } from '@/components/Toast';
import { currentTenantId, rpc } from './db';
import { getSupabase } from './supabase';
import { guestSession } from './tempAccess';
import { HIDDEN, maskColumns, sensitiveColumns, watermarkLine, type Cell } from './exportGuard';

export type ExportFormat = 'csv' | 'xlsx' | 'pdf' | 'json' | 'other';
type Check = { decision: 'allow' | 'needs_approval' | 'block'; mask: string[]; reason: string | null; watermark: boolean; request_id: string | null };
export type Guarded<T> = { sheets: T[][][]; watermark: string | null; done: () => void };

const plain = (c: unknown): Cell => (c && typeof c === 'object' && 'v' in (c as any) ? (c as any).v : (c as Cell));
const label = (source: string) => source.replace(/\.(csv|xlsx)$/i, '');

// sheets: one or more tables, each with its header line first. hide() makes the replacement for a hidden cell.
export async function guardExport<T>(source: string, format: ExportFormat, sheets: T[][][], hide: (cell: T) => T): Promise<Guarded<T> | null> {
  const passThrough: Guarded<T> = { sheets, watermark: null, done: () => {} };
  if (typeof window === 'undefined') return passThrough;
  if (await guestSession()) { toast.error('Downloads aren’t part of temporary access', { detail: 'Ask the company if you need a copy.' }); return null; }
  const tenant = await currentTenantId().catch(() => '');
  if (!tenant) return passThrough;

  const rowCount = sheets.reduce((n, s) => n + Math.max(s.length - 1, 0), 0);
  const columns = Array.from(new Set(sheets.flatMap((s) => (s[0] || []).map((h) => String(plain(h) ?? '').trim()).filter(Boolean))));
  const sensitive = Object.assign({}, ...sheets.map((s) => sensitiveColumns(s.map((r) => r.map(plain)))));

  let check: Check;
  try {
    check = await rpc<Check>('public', 'export_guard_check', {
      p_source: source, p_format: format, p_rows: rowCount, p_columns: columns, p_sensitive: sensitive
    });
    if (!check || !check.decision) return passThrough;
  } catch (err: any) {
    console.warn('Export guard not reached, export goes ahead:', err?.message);
    return passThrough;
  }

  if (check.decision === 'block') {
    toast.error('This export was stopped', { detail: check.reason || 'Your company does not allow this export.' });
    return null;
  }
  if (check.decision === 'needs_approval') {
    const ask = await confirmDialog('This export needs an owner’s approval', {
      detail: `${check.reason || ''} Send a request? The owner sees it on the Export guard screen; export again once it is approved.`.trim(),
      confirmLabel: 'Request approval', cancelLabel: 'Not now'
    });
    if (!ask) return null;
    try {
      const sent = await rpc<{ already: boolean }>('public', 'export_guard_request', {
        p_source: source, p_format: format, p_rows: rowCount, p_columns: columns, p_reason: null
      });
      toast.info(sent?.already ? 'Your request is already waiting for the owner' : 'Request sent to the owner', {
        detail: `${label(source)}, ${rowCount.toLocaleString()} rows. Export again once it is approved.`
      });
    } catch (err: any) {
      toast.error('The request was not sent', { detail: err?.message });
    }
    return null;
  }

  const mask = check.mask || [];
  let who = '';
  if (check.watermark) {
    who = await getSupabase().auth.getSession().then(({ data }) => data.session?.user?.email || '').catch(() => '');
  }
  return {
    sheets: mask.length ? sheets.map((s) => maskColumns(s, mask, hide)) : sheets,
    watermark: check.watermark ? watermarkLine(who) : null,
    done: () => {
      rpc('public', 'export_guard_record', {
        p_source: source, p_format: format, p_rows: rowCount, p_columns: columns, p_masked: mask, p_request: check.request_id
      }).catch((err) => console.warn('Export guard log failed:', err?.message));
      if (mask.length) toast.info('Some columns were hidden', { detail: `${mask.join(', ')}: your role does not see these in exports.` });
    }
  };
}

export const HIDDEN_CELL = HIDDEN;
