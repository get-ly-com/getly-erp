// Browser side of the command box: turns a checked plan into an address to open. For "prepare"
// it matches typed names to the company's own records (with the same lists the palette's record
// search already reads), builds the create form's starting values and hands them over with
// lib/prefill. It never saves anything; the form opens for a person to check and save.

import { ApiError, api, today } from '@/lib/api';
import { cachedGet } from '@/lib/cache';
import { currentTenantId, rpc } from '@/lib/db';
import { setPrefill } from '@/lib/prefill';
import { getSupabase } from '@/lib/supabase';
import type { Plan, PrepareFields } from '@/lib/commandParser';

const safe = <T,>(work: Promise<T>) => work.catch(() => null as T | null);
const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9 ]/g, ' ').replace(/\s+/g, ' ').trim();

// Best name match: exact, then starts with, then contains (either way round)
export function bestMatch<T extends Record<string, any>>(rows: T[] | null | undefined, name: string | undefined, key = 'name'): T | null {
  if (!rows?.length || !name) return null;
  const want = norm(name);
  if (!want) return null;
  const scored = rows.map((row) => {
    const have = norm(String(row[key] || ''));
    if (!have) return { row, score: 0 };
    if (have === want) return { row, score: 100 };
    if (have.startsWith(`${want} `) || have.startsWith(want)) return { row, score: 80 - have.length / 100 };
    if (have.includes(want)) return { row, score: 60 };
    if (want.length >= 4 && want.includes(have)) return { row, score: 40 };
    return { row, score: 0 };
  }).filter((x) => x.score > 0).sort((a, b) => b.score - a.score);
  return scored[0]?.row || null;
}

const addDays = (iso: string, n: number) => {
  const d = new Date(`${iso}T00:00:00`);
  d.setDate(d.getDate() + n);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};
const str = (n: number | undefined) => (n === undefined ? '' : String(n));
const title = (s: string) => s.replace(/\b\w/g, (c) => c.toUpperCase());

export type Prepared = { path: string; notes: string[] };

// Fills fields and returns where to go. notes say what could not be matched, shown on the form.
export async function prepare(action: string, f: PrepareFields): Promise<Prepared> {
  const notes: string[] = [];
  const day = today();

  if (action === 'invoice' || action === 'expense') {
    if (action === 'expense') {
      setPrefill('expense', { amount: str(f.value), description: f.description || '', expense_date: f.date || day, _notes: notes });
      return { path: '/dashboard/accounting?prepared=expense', notes };
    }
    const [customers, items] = await Promise.all([safe(cachedGet('/api/accounting/customers', 60_000)), safe(cachedGet('/api/inventory/items', 60_000))]);
    const customer = bestMatch((customers as any[] || []).filter((c) => c.is_active !== false), f.party);
    if (f.party && !customer) notes.push(`No customer matches “${title(f.party)}”, so choose one.`);
    const item = bestMatch(items as any[], f.item);
    setPrefill('invoice', {
      customer_id: customer?.id || '',
      invoice_date: f.date || day,
      due_date: f.end_date || '',
      line_items: [{
        description: f.description || item?.name || '',
        quantity: str(f.quantity) || '1',
        unit_price: str(f.unit_price) || (item?.price ? String(item.price) : ''),
        tax_rate_id: ''
      }],
      _notes: notes
    });
    return { path: '/dashboard/accounting?prepared=invoice', notes };
  }

  if (action === 'bill' || action === 'purchase_order') {
    const [vendors, items] = await Promise.all([safe(cachedGet('/api/accounting/vendors', 60_000)), safe(cachedGet('/api/inventory/items', 60_000))]);
    const activeVendors = ((vendors as any[]) || []).filter((v) => v.is_active !== false);
    let vendor = bestMatch(activeVendors, f.party);
    if (f.party && !vendor) notes.push(`No vendor matches “${title(f.party)}”, so choose one.`);
    let lines: any[] = [];
    if (action === 'purchase_order' && f.low_stock) {
      const low = ((items as any[]) || []).filter((i) => Number(i.reorder_level) > 0 && Number(i.quantity) <= Number(i.reorder_level));
      if (!low.length) notes.push('Nothing is at or below its reorder level right now, so add lines yourself.');
      // One order goes to one vendor: the one named, else the vendor most low items come from
      if (!vendor) {
        const counts = new Map<string, number>();
        low.forEach((i) => i.vendor_id && counts.set(i.vendor_id, (counts.get(i.vendor_id) || 0) + 1));
        const top = Array.from(counts.entries()).sort((a, b) => b[1] - a[1])[0]?.[0];
        vendor = activeVendors.find((v) => v.id === top) || null;
      }
      const forVendor = vendor ? low.filter((i) => !i.vendor_id || i.vendor_id === vendor!.id) : low;
      if (vendor && forVendor.length < low.length) notes.push(`${low.length - forVendor.length} more low items come from other vendors; prepare another order for them.`);
      lines = forVendor.slice(0, 50).map((i) => {
        const target = Number(i.reorder_to) > Number(i.quantity) ? Number(i.reorder_to) : Number(i.reorder_level) * 2;
        const need = Math.max(1, Math.ceil(target - Number(i.quantity)));
        return { description: `${i.name}${i.sku ? ` (${i.sku})` : ''}`, account_id: '', quantity: String(need), unit_price: i.avg_cost ? String(Number(i.avg_cost)) : (i.price ? String(i.price) : ''), tax_rate_id: '', cost_center_id: '' };
      });
      if (lines.length) notes.push('Quantities top each item up to its reorder target; prices are your average cost.');
    } else {
      const item = bestMatch(items as any[], f.item);
      const qty = f.quantity || 1;
      const price = f.unit_price ?? (item?.avg_cost ? Number(item.avg_cost) : undefined);
      lines = action === 'bill'
        ? [{ description: f.description || item?.name || '', account_id: '', amount: price !== undefined ? String(Math.round(qty * price * 100) / 100) : '', tax_rate_id: '', cost_center_id: '' }]
        : [{ description: f.description || item?.name || '', account_id: '', quantity: String(qty), unit_price: price !== undefined ? String(price) : '', tax_rate_id: '', cost_center_id: '' }];
    }
    if (!lines.length) lines = [action === 'bill'
      ? { description: '', account_id: '', amount: '', tax_rate_id: '', cost_center_id: '' }
      : { description: '', account_id: '', quantity: '1', unit_price: '', tax_rate_id: '', cost_center_id: '' }];
    if (action === 'bill') {
      setPrefill('bill', { vendor_id: vendor?.id || '', bill_date: f.date || day, due_date: f.end_date || '', line_items: lines, _notes: notes });
      return { path: '/dashboard/accounting/bills?prepared=bill', notes };
    }
    setPrefill('purchase_order', { vendor_id: vendor?.id || '', order_date: day, expected_date: f.end_date || '', line_items: lines, _notes: notes });
    return { path: '/dashboard/accounting/purchase-orders?prepared=purchase_order', notes };
  }

  if (action === 'quote' || action === 'deal' || action === 'task') {
    const found: any = f.party ? await safe(api.get(`/api/crm/search?q=${encodeURIComponent(f.party)}`)) : null;
    const company = bestMatch(found?.companies, f.party);
    const contact = company ? null : bestMatch(found?.contacts, f.party);
    if (f.party && !company && !contact) notes.push(`No company or contact matches “${title(f.party)}”, so choose one.`);
    if (action === 'quote') {
      const items = await safe(cachedGet('/api/inventory/items', 60_000));
      const item = bestMatch(items as any[], f.item);
      setPrefill('quote', {
        company_id: company?.id || '', contact_id: contact?.id || '', issue_date: f.date || day,
        line_items: [{ item_id: item?.id || '', description: f.description || item?.name || '', quantity: str(f.quantity) || '1', unit_price: str(f.unit_price) || (item?.price ? String(item.price) : ''), discount: '0', tax_rate_id: '' }],
        _notes: notes
      });
      return { path: '/dashboard/crm/quotes?prepared=quote', notes };
    }
    if (action === 'deal') {
      setPrefill('deal', {
        title: f.title || (f.party ? `${title(f.party)} deal` : ''), value: str(f.value),
        company_id: company?.id || '', contact_id: contact?.id || '', expected_close: f.date || '', _notes: notes
      });
      return { path: '/dashboard/crm/pipeline?prepared=deal', notes };
    }
    setPrefill('task', {
      subject: f.title || '', due_on: f.date || day, kind: /\bcall\b/i.test(f.title || '') ? 'call' : /\bmeet/i.test(f.title || '') ? 'meeting' : /\bemail\b/i.test(f.title || '') ? 'email' : 'call',
      links: { company_id: company?.id, contact_id: contact?.id }, _notes: notes
    });
    return { path: '/dashboard/crm/tasks?prepared=task', notes };
  }

  if (action === 'leave') {
    setPrefill('leave', { start_date: f.date || '', end_date: f.end_date || '', reason: f.description || '', _notes: notes });
    return { path: '/dashboard/hr/leave?prepared=leave', notes };
  }
  throw new ApiError('That can’t be prepared here yet', 400);
}

// The model fallback (pages/api/command/plan)
export async function planWithModel(text: string): Promise<{ plan: any; ai: 'on' | 'off' | 'demo'; reply?: string }> {
  const [{ data }, tenant] = await Promise.all([getSupabase().auth.getSession(), currentTenantId()]);
  const response = await fetch('/api/command/plan', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${data.session?.access_token || ''}` },
    body: JSON.stringify({ tenant, text })
  }).catch(() => null);
  if (!response) throw new ApiError('We can’t reach Get-ly right now. Check your connection and try again.', 0);
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new ApiError(json?.error || 'That didn’t work. Please try again.', response.status);
  return json;
}

// Learning log, private to the person. Fire and forget: it must never slow or break the box.
export const logCommand = (text: string, intent: string, plan: Plan | Record<string, never>, source: string, ms: number) =>
  rpc<string>('core', 'log_command', { p_text: text.slice(0, 500), p_intent: intent, p_plan: plan, p_source: source, p_ms: Math.round(ms) }).catch(() => null);

export const logOutcome = (id: string | null, outcome: 'opened' | 'answered' | 'dismissed' | 'failed') => {
  if (id) rpc('core', 'command_outcome', { p_id: id, p_outcome: outcome }).catch(() => null);
};
