// Server only: renders a scheduled report or dashboard as an email. Email programs drop SVG and
// most CSS, so charts become table rows with a bar drawn to scale by width, and colours are inline.
import { formatCell, formatValue, shape, Shaped, toCsv } from './dashboardTiles';

export type RenderInput = {
  schedule: string; title: string; target: 'report' | 'dashboard'; frequency: string; format: 'html' | 'html_csv';
  company: string; period: string; link: string;
  items: { title: string; kind: 'kpi' | 'line' | 'bar' | 'table'; result?: any; error?: string }[];
};

const esc = (v: unknown) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));

const INK = '#1f2328';
const MUTED = '#667085';
const LINE = '#e4e7ec';
const BAR = '#4f6bed';
const NEG = '#d92d20';

function bars(data: Shaped) {
  const points = data.points.slice(0, 24);
  const max = Math.max(0, ...points.map((p) => Math.abs(p.value))) || 1;
  return `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse">${points.map((p) => {
    const share = Math.round((Math.abs(p.value) / max) * 100);
    return `<tr>
      <td style="padding:3px 8px 3px 0;font-size:13px;color:${INK};width:34%;vertical-align:middle">${esc(p.label)}</td>
      <td style="padding:3px 0;vertical-align:middle"><div style="height:12px;width:${Math.max(share, p.value ? 1 : 0)}%;background:${p.value < 0 ? NEG : BAR};border-radius:3px"></div></td>
      <td style="padding:3px 0 3px 8px;font-size:13px;color:${INK};text-align:right;white-space:nowrap;width:22%">${esc(formatValue(p.value, data.money, data.currency))}</td>
    </tr>`;
  }).join('')}</table>`;
}

function table(data: Shaped) {
  const rows = data.rows.slice(0, 50);
  const numeric = (kind?: string) => !!kind && kind !== 'date' && kind !== 'text';
  return `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;font-size:13px">
    <tr>${data.columns.map((c) => `<th style="text-align:${numeric(c.kind) ? 'right' : 'left'};padding:6px 6px;border-bottom:1px solid ${LINE};color:${MUTED};font-weight:600">${esc(c.label)}</th>`).join('')}</tr>
    ${rows.map((r) => `<tr>${data.columns.map((c) => `<td style="text-align:${numeric(c.kind) ? 'right' : 'left'};padding:6px 6px;border-bottom:1px solid ${LINE};color:${INK}">${esc(formatCell(r[c.key], c.kind, data.currency))}</td>`).join('')}</tr>`).join('')}
  </table>${data.rows.length > 50 ? `<p style="font-size:12px;color:${MUTED}">Showing the first 50 of ${data.rows.length} rows.</p>` : ''}`;
}

export function renderEmail(input: RenderInput) {
  const blocks: string[] = [];
  const texts: string[] = [];
  const attachments: { filename: string; content: string }[] = [];

  input.items.forEach((item, n) => {
    const data = item.error ? null : shape(item.result);
    let body: string;
    if (!data) {
      body = `<p style="color:${MUTED};font-size:13px">${esc(item.error || 'This one couldn’t be worked out.')}</p>`;
      texts.push(`${item.title}: ${item.error || 'not available'}`);
    } else {
      const kpi = `<div style="font-size:28px;font-weight:700;color:${INK};letter-spacing:-0.5px">${esc(formatValue(data.kpi.value, data.money, data.currency))}</div>
        <div style="font-size:12px;color:${MUTED};margin-bottom:8px">${esc(data.kpi.label)}${data.kpi.note ? ` · ${esc(data.kpi.note)}` : ''}</div>`;
      if (item.kind === 'kpi') body = kpi;
      else if (item.kind === 'table') body = (input.target === 'report' ? kpi : '') + table(data);
      else body = kpi + (data.points.length ? bars(data) : `<p style="color:${MUTED};font-size:13px">Nothing to show for this period.</p>`);
      texts.push(`${item.title}: ${formatValue(data.kpi.value, data.money, data.currency)} (${data.kpi.label})`);
      if (input.format === 'html_csv' && data.rows.length) {
        const name = (item.title || `part-${n + 1}`).replace(/[^\w -]+/g, '').trim().replace(/\s+/g, '-').toLowerCase() || `part-${n + 1}`;
        attachments.push({ filename: `${name}.csv`, content: Buffer.from(`﻿${toCsv(data)}`, 'utf8').toString('base64') });
      }
    }
    blocks.push(`<tr><td style="padding:16px 20px;border:1px solid ${LINE};border-radius:10px;background:#ffffff">
      <div style="font-size:15px;font-weight:600;color:${INK};margin-bottom:6px">${esc(item.title)}</div>${body}
      ${data?.source ? `<div style="font-size:11px;color:${MUTED};margin-top:8px">${esc(data.source)}</div>` : ''}
    </td></tr><tr><td style="height:12px"></td></tr>`);
  });

  const dateLine = new Date().toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric' });
  const subject = `${input.title}: ${dateLine}`;
  const html = `<!doctype html><html><body style="margin:0;padding:0;background:#f4f5f7;font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif">
  <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f4f5f7"><tr><td align="center" style="padding:24px 12px">
    <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:640px">
      <tr><td style="padding:0 4px 14px">
        <div style="font-size:12px;color:${MUTED}">${esc(input.company)} · ${esc(dateLine)}</div>
        <div style="font-size:20px;font-weight:700;color:${INK};margin-top:2px">${esc(input.title)}</div>
      </td></tr>
      ${blocks.join('')}
      <tr><td style="padding:4px 4px 0;font-size:12px;color:${MUTED}">
        <a href="${esc(input.link)}" style="color:${BAR}">Open it in Get-ly</a> to see more.<br>
        You get this because someone at ${esc(input.company)} added you to the scheduled email "${esc(input.schedule)}". They can take you off it in Analytics, Scheduled emails.
      </td></tr>
    </table>
  </td></tr></table></body></html>`;
  const text = `${input.title} (${input.company}, ${dateLine})\n\n${texts.join('\n')}\n\nOpen it in Get-ly: ${input.link}`;
  return { subject, html, text, attachments };
}
