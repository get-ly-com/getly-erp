import type { NextApiRequest, NextApiResponse } from 'next';
import { buildSale, Canonical, dashed, EtimsBuildError, EtimsEnv, EtimsSettings, etimsCall, initDevice, itemRegistration, PIN, plainResult, receiptQr } from '@/lib/einvoiceDirect/etims';
import { handle, HttpError, isUuid, srv, userClient } from '@/lib/zatca/server';

// Kenya KRA eTIMS (OSCU), one action per call:
//   init      initialise the device with the KRA PIN, branch and device serial; stores the
//             communication key (cmcKey) in Vault, never in the browser
//   reset_key paste a communication key KRA gave you (when the device was initialised elsewhere)
//   register  register the company's item codes with KRA (saveItem)
//   send      send one invoice as a sale (saveTrnsSalesOsdc) and keep KRA's receipt number,
//             internal data, signature and the QR link
// Demo companies never call KRA. See lib/einvoiceDirect/etims.ts for the sources.

export const config = { maxDuration: 60 };

type Ctx = { profile: { environment: EtimsEnv; status: string; settings: EtimsSettings; device: Record<string, any> }; secrets: Record<string, string | null>; is_demo: boolean; company: string };

export default handle(async (req: NextApiRequest, res: NextApiResponse) => {
  if (req.method !== 'POST') throw new HttpError(405, 'Use POST');
  const { tenant, action, invoice_id, cmc_key } = req.body || {};
  if (!isUuid(tenant)) throw new HttpError(400, 'Choose a company first');
  const db = userClient(req);
  const ctx = await srv<Ctx>(db, 'srv_direct_context', { p_tenant: tenant, p_scheme: 'etims' });
  const p = ctx.profile;
  const s = p.settings || ({} as EtimsSettings);
  const env = p.environment;

  const check = async (ok: boolean, step: string, message: string, detail?: unknown, extra: Record<string, unknown> = {}) =>
    srv(db, 'srv_direct_setup', { p_tenant: tenant, p_scheme: 'etims', p_data: { ...extra, check: { ok, step, message, detail, at: new Date().toISOString() } } });

  if (action === 'init') {
    if (!PIN.test(String(s.tin || ''))) throw new HttpError(400, 'Enter the company’s KRA PIN first (like P051234567X)');
    if (!/^\d{2}$/.test(String(s.bhf_id || ''))) throw new HttpError(400, 'Enter the branch ID (00 for head office)');
    if (!s.device_serial) throw new HttpError(400, 'Enter the device serial number from your approved OSCU service request');
    if (ctx.is_demo) {
      await srv(db, 'srv_direct_secrets', { p_tenant: tenant, p_scheme: 'etims', p_data: { cmc_key: 'demo' } });
      await check(true, 'init', 'Demo company: the device was set up locally. Nothing was sent to KRA.', null,
        { status: 'active', device: { demo: true, sdcId: 'KRACU-DEMO', mrcNo: 'DEMO', taxprNm: ctx.company } });
      res.json({ status: 'active', demo: true });
      return;
    }
    const r = await initDevice(env, s.tin, s.bhf_id, s.device_serial);
    if (!r.ok || !r.data?.info?.cmcKey) {
      const message = r.network ? `KRA couldn’t be reached: ${r.network}` : plainResult(r.resultCd, r.resultMsg);
      await check(false, 'init', message, { http: r.http, resultCd: r.resultCd, resultMsg: r.resultMsg });
      throw new HttpError(400, message);
    }
    const info = r.data.info;
    await srv(db, 'srv_direct_secrets', { p_tenant: tenant, p_scheme: 'etims', p_data: { cmc_key: String(info.cmcKey) } });
    const device = Object.fromEntries(['taxprNm', 'bsnsActv', 'bhfNm', 'bhfOpenDt', 'prvncNm', 'dstrtNm', 'sctrNm', 'locDesc', 'hqYn', 'dvcId', 'sdcId', 'mrcNo']
      .map((k) => [k, info[k] ?? null]));
    await check(true, 'init', `Device initialised with KRA for ${info.taxprNm || s.tin} (CU ID ${info.sdcId}).`, null, { status: 'active', device });
    res.json({ status: 'active', device });
    return;
  }

  if (action === 'reset_key') {
    const key = String(cmc_key || '').trim();
    if (!/^[A-Za-z0-9]{16,255}$/.test(key)) throw new HttpError(400, 'Paste the communication key exactly as KRA gave it');
    await srv(db, 'srv_direct_secrets', { p_tenant: tenant, p_scheme: 'etims', p_data: { cmc_key: key } });
    await check(true, 'key', 'Communication key saved.', null, { status: 'active' });
    res.json({ status: 'active' });
    return;
  }

  const cmcKey = ctx.secrets.cmc_key;
  const headers = cmcKey ? { tin: s.tin, bhfId: s.bhf_id, cmcKey } : null;
  if (!ctx.is_demo && (!headers || p.status !== 'active')) throw new HttpError(400, 'Initialise the device with KRA first');

  if (action === 'register') {
    const { codes } = req.body || {};
    const list: Record<string, any>[] = Array.isArray(codes) ? codes.slice(0, 200) : [];
    const results = [];
    for (const c of list) {
      if (!c?.item_code || !c?.item_class_code) { results.push({ item_code: c?.item_code || '?', ok: false, message: 'Needs an item code and a classification code' }); continue; }
      if (ctx.is_demo) { results.push({ item_code: c.item_code, ok: true, message: 'Demo: not sent' }); continue; }
      const r = await etimsCall(env, 'saveItem', itemRegistration(s, c, c.label || c.item_name, Number(c.price || 0)), headers!);
      results.push({ item_code: c.item_code, ok: r.ok || r.resultCd === '994', message: r.network || plainResult(r.resultCd, r.resultMsg) });
    }
    res.json({ results });
    return;
  }

  if (action === 'send') {
    if (!isUuid(invoice_id)) throw new HttpError(400, 'Choose an invoice');
    const src = await srv<Canonical & { number: string }>(db, 'srv_direct_source', { p_tenant: tenant, p_scheme: 'etims', p_invoice: invoice_id });
    // Check the invoice can be built before taking a number from the branch's sequence
    try { buildSale(src, s, 1, new Date()); } catch (err: any) { throw new HttpError(400, err instanceof EtimsBuildError ? err.message : 'This invoice can’t be turned into an eTIMS sale'); }
    const claimed = await srv<{ id: string; seq_no: number }>(db, 'srv_direct_claim', { p_tenant: tenant, p_scheme: 'etims', p_invoice: invoice_id, p_number: src.number, p_seq: true });
    const sale = buildSale(src, s, Number(claimed.seq_no), new Date());

    if (ctx.is_demo) {
      const sign = 'DEMO' + claimed.id.replace(/-/g, '').slice(0, 12).toUpperCase();
      await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: {
        status: 'demo', payload: sale, official_id: String(claimed.seq_no), qr: receiptQr(env, s.tin, s.bhf_id, sign),
        receipt: { rcpt_no: String(claimed.seq_no), rcpt_sign: sign, demo: true }, errors: [] } });
      res.json({ id: claimed.id, status: 'demo' });
      return;
    }

    // KRA must know each item before the sale; an item it already has comes back as 994 (duplicate)
    const warnings: { code: string; plain: string }[] = [];
    const seen = new Set<string>();
    for (let i = 0; i < sale.itemList.length; i++) {
      const codes = (src.line_codes || [])[i] || {};
      if (!codes.item_code || seen.has(codes.item_code) || codes.registered === env) continue;
      seen.add(codes.item_code);
      const r = await etimsCall(env, 'saveItem', itemRegistration(s, codes, src.lines[i].description, sale.itemList[i].prc), headers!);
      if (!r.ok && r.resultCd !== '994') warnings.push({ code: `ITEM_${r.resultCd || 'NET'}`, plain: `Registering item ${codes.item_code}: ${r.network || plainResult(r.resultCd, r.resultMsg)}` });
    }

    const r = await etimsCall(env, 'saveTrnsSalesOsdc', sale, headers!);
    if (r.ok) {
      const d = r.data || {};
      const receipt = {
        rcpt_no: String(d.curRcptNo ?? d.rcptNo ?? ''), tot_rcpt_no: String(d.totRcptNo ?? ''),
        intrl_data: d.intrlData || null, rcpt_sign: d.rcptSign || null, sdc_date_time: d.sdcDateTime || d.vsdcRcptPbctDate || null,
        sdc_id: p.device?.sdcId || d.sdcId || null, mrc_no: p.device?.mrcNo || d.mrcNo || null,
        intrl_data_printed: dashed(d.intrlData || ''), rcpt_sign_printed: dashed(d.rcptSign || ''), invc_no: claimed.seq_no
      };
      await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: {
        status: 'valid', payload: sale, official_id: receipt.sdc_id ? `${receipt.sdc_id}/${receipt.rcpt_no}` : receipt.rcpt_no,
        qr: d.rcptSign ? receiptQr(env, s.tin, s.bhf_id, d.rcptSign) : null, receipt, response: r.raw, errors: warnings } });
      res.json({ id: claimed.id, status: 'valid', receipt, warnings });
      return;
    }
    // 921: KRA already has this invoice number declared (an earlier try got through but its answer was lost)
    const retry = !!r.network || r.http >= 500 || ['990', '991', '999'].includes(r.resultCd);
    const status = retry ? 'failed' : 'rejected';
    const errors = [...warnings, { code: r.resultCd || 'NETWORK', plain: r.network ? `KRA couldn’t be reached: ${r.network}. Try again; the same invoice number is reused.` : plainResult(r.resultCd, r.resultMsg) }];
    await srv(db, 'srv_direct_result', { p_tenant: tenant, p_id: claimed.id, p_data: { status, payload: sale, response: r.raw, errors } });
    res.status(retry ? 502 : 400).json({ id: claimed.id, status, errors, error: errors[errors.length - 1].plain });
    return;
  }

  throw new HttpError(400, 'Unknown eTIMS action');
});
