import { code128Modules } from '@/lib/code128';
import { qrMatrix } from '@/lib/qr';
import type { El } from '@/lib/zatca/xml';
import { formatChave, formatCnpj, formatCpf } from './ids';
import { Pdf } from './pdf';
import { find, findAll, parseXml, val } from './xmlread';

// DANFE (A4 portrait) for NF-e and DANFE NFC-e (80 mm roll) for NFC-e, drawn from the stored XML
// (the <nfeProc> after authorisation, or the signed <NFe> before it).
// Sources: MOC 7.0 Anexo II "Manual de especificações técnicas do DANFE", NT 2026.010 (DANFE with
// the "Total do IBS/CBS/IS" block), Manual de especificações técnicas do DANFE NFC-e e QR Code.
// Server only.

const money = (s: string | number) => {
  const n = Number(s || 0);
  return n.toLocaleString('pt-BR', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
};
const qty = (s: string) => Number(s || 0).toLocaleString('pt-BR', { minimumFractionDigits: 0, maximumFractionDigits: 4 });
const date = (iso: string) => (iso ? `${iso.slice(8, 10)}/${iso.slice(5, 7)}/${iso.slice(0, 4)}` : '');
const time = (iso: string) => (iso ? iso.slice(11, 19) : '');
const doc = (e: El | null) => { const c = val(e, 'CNPJ'); const p = val(e, 'CPF'); return c ? formatCnpj(c) : p ? formatCpf(p) : val(e, 'idEstrangeiro'); };
const addrLine = (a: El | null) => [val(a, 'xLgr'), val(a, 'nro'), val(a, 'xCpl')].filter(Boolean).join(', ');

export type DanfeExtra = { cancelled?: boolean };

export function danfePdf(xml: string, extra: DanfeExtra = {}): Buffer {
  const root = parseXml(xml);
  const nfe = find(root, 'infNFe');
  if (!nfe) throw new Error('No NF-e in this file');
  return val(nfe, 'ide/mod') === '65' ? danfce(root, nfe, extra) : danfe(root, nfe, extra);
}

function danfe(root: El, nfe: El, extra: DanfeExtra): Buffer {
  const pdf = new Pdf(210, 297);
  const ide = find(nfe, 'ide');
  const emit = find(nfe, 'emit');
  const dest = find(nfe, 'dest');
  const tot = find(nfe, 'ICMSTot');
  const rtc = find(nfe, 'IBSCBSTot');
  const prot = find(root, 'infProt');
  const chave = (nfe.attrs?.Id || '').replace(/^NFe/, '');
  const homolog = val(ide, 'tpAmb') === '2';
  const L = 7;
  const W = 196;
  let y = 6;

  // Receipt stub (canhoto)
  pdf.field(L, y, 160, 9, `Recebemos de ${val(emit, 'xNome')} os produtos/serviços constantes da nota fiscal indicada ao lado`,
    `Emissão: ${date(val(ide, 'dhEmi'))}  Destinatário: ${val(dest, 'xNome')}  Valor total: R$ ${money(val(tot, 'vNF'))}`, { size: 6 });
  pdf.field(L, y + 9, 40, 9, 'Data de recebimento', '');
  pdf.field(L + 40, y + 9, 120, 9, 'Identificação e assinatura do recebedor', '');
  pdf.box(L + 160, y, 36, 18, 0.3);
  pdf.text(L + 178, y + 5, 'NF-e', 9, { bold: true, align: 'center' });
  pdf.text(L + 178, y + 10, `Nº ${num(val(ide, 'nNF'))}`, 8, { align: 'center' });
  pdf.text(L + 178, y + 14.5, `SÉRIE ${val(ide, 'serie').padStart(3, '0')}`, 8, { align: 'center' });
  y += 20;
  pdf.line(L, y, L + W, y, 0.3, true);
  y += 2;

  // Header: emitter, DANFE box, barcode
  pdf.box(L, y, 80, 32, 0.3);
  const ea = find(emit, 'enderEmit');
  pdf.text(L + 40, y + 6, val(emit, 'xNome'), 9, { bold: true, align: 'center', maxWidth: 76 });
  pdf.para(L + 3, y + 12, 74, `${addrLine(ea)} - ${val(ea, 'xBairro')} - ${val(ea, 'xMun')}/${val(ea, 'UF')} - CEP ${val(ea, 'CEP')}${val(ea, 'fone') ? ` - Fone ${val(ea, 'fone')}` : ''}`, 7, 1.3, 4);
  pdf.box(L + 80, y, 34, 32, 0.3);
  pdf.text(L + 97, y + 5, 'DANFE', 12, { bold: true, align: 'center' });
  pdf.text(L + 97, y + 9, 'Documento Auxiliar da', 6, { align: 'center' });
  pdf.text(L + 97, y + 11.6, 'Nota Fiscal Eletrônica', 6, { align: 'center' });
  pdf.text(L + 83, y + 16, '0 - Entrada', 6.5);
  pdf.text(L + 83, y + 19, '1 - Saída', 6.5);
  pdf.box(L + 104, y + 14, 6, 6, 0.3);
  pdf.text(L + 107, y + 18.6, val(ide, 'tpNF'), 9, { bold: true, align: 'center' });
  pdf.text(L + 97, y + 24.5, `Nº ${num(val(ide, 'nNF'))}`, 8, { bold: true, align: 'center' });
  pdf.text(L + 97, y + 28, `SÉRIE ${val(ide, 'serie').padStart(3, '0')}   FOLHA 1/1`, 6.5, { align: 'center' });
  pdf.box(L + 114, y, 82, 32, 0.3);
  if (chave.length === 44) pdf.bars(L + 118, y + 2, 74, 11, code128Modules(chave));
  pdf.field(L + 114, y + 14, 82, 8, 'Chave de acesso', formatChave(chave), { size: 7.5, align: 'center', bold: true });
  pdf.text(L + 155, y + 26, 'Consulta de autenticidade no portal nacional da NF-e', 6.2, { align: 'center' });
  pdf.text(L + 155, y + 29, 'www.nfe.fazenda.gov.br/portal ou no site da Sefaz Autorizadora', 6.2, { align: 'center' });
  y += 32;
  pdf.field(L, y, 114, 8, 'Natureza da operação', val(ide, 'natOp'));
  const protText = prot ? `${val(prot, 'nProt')} - ${date(val(prot, 'dhRecbto'))} ${time(val(prot, 'dhRecbto'))}` : 'NÃO AUTORIZADA - SEM PROTOCOLO';
  pdf.field(L + 114, y, 82, 8, 'Protocolo de autorização de uso', protText, { align: 'center' });
  y += 8;
  pdf.field(L, y, 66, 8, 'Inscrição estadual', val(emit, 'IE'));
  pdf.field(L + 66, y, 64, 8, 'Inscrição estadual do subst. trib.', val(emit, 'IEST'));
  pdf.field(L + 130, y, 66, 8, 'CNPJ', doc(emit));
  y += 10;

  // Recipient
  pdf.text(L, y, 'DESTINATÁRIO / REMETENTE', 6.5, { bold: true });
  y += 1;
  const da = find(dest, 'enderDest');
  pdf.field(L, y, 120, 8, 'Nome / razão social', val(dest, 'xNome'));
  pdf.field(L + 120, y, 46, 8, 'CNPJ / CPF', doc(dest));
  pdf.field(L + 166, y, 30, 8, 'Data da emissão', date(val(ide, 'dhEmi')));
  y += 8;
  pdf.field(L, y, 100, 8, 'Endereço', addrLine(da));
  pdf.field(L + 100, y, 46, 8, 'Bairro / distrito', val(da, 'xBairro'));
  pdf.field(L + 146, y, 20, 8, 'CEP', val(da, 'CEP'));
  pdf.field(L + 166, y, 30, 8, 'Data da saída/entrada', date(val(ide, 'dhSaiEnt')));
  y += 8;
  pdf.field(L, y, 80, 8, 'Município', val(da, 'xMun'));
  pdf.field(L + 80, y, 12, 8, 'UF', val(da, 'UF'));
  pdf.field(L + 92, y, 40, 8, 'Fone / fax', val(da, 'fone'));
  pdf.field(L + 132, y, 34, 8, 'Inscrição estadual', val(dest, 'IE'));
  pdf.field(L + 166, y, 30, 8, 'Hora da saída/entrada', time(val(ide, 'dhSaiEnt')));
  y += 10;

  // Tax totals
  pdf.text(L, y, 'CÁLCULO DO IMPOSTO', 6.5, { bold: true });
  y += 1;
  const cw = W / 7;
  const row1: [string, string][] = [['Base de cálc. do ICMS', 'vBC'], ['Valor do ICMS', 'vICMS'], ['Base de cálc. ICMS S.T.', 'vBCST'], ['Valor do ICMS subst.', 'vST'], ['V. imp. importação', 'vII'], ['Valor do PIS', 'vPIS'], ['Valor total dos produtos', 'vProd']];
  row1.forEach(([l, k], i) => pdf.field(L + i * cw, y, cw, 8, l, money(val(tot, k)), { align: 'right' }));
  y += 8;
  const row2: [string, string][] = [['Valor do frete', 'vFrete'], ['Valor do seguro', 'vSeg'], ['Desconto', 'vDesc'], ['Outras desp. acessórias', 'vOutro'], ['Valor total do IPI', 'vIPI'], ['Valor da COFINS', 'vCOFINS'], ['Valor total da nota', 'vNF']];
  row2.forEach(([l, k], i) => pdf.field(L + i * cw, y, cw, 8, l, money(val(tot, k)), { align: 'right', bold: k === 'vNF' }));
  y += 10;

  // NT 2026.010: totals of IBS / CBS / IS, when the NF-e has them
  if (rtc) {
    pdf.text(L, y, 'TOTAL DO IBS / CBS / IS', 6.5, { bold: true });
    y += 1;
    const c4 = W / 4;
    pdf.field(L, y, c4, 8, 'Valor da CBS', money(val(rtc, 'gCBS/vCBS')), { align: 'right' });
    pdf.field(L + c4, y, c4, 8, 'Valor do IBS UF', money(val(rtc, 'gIBSUF/vIBSUF')), { align: 'right' });
    pdf.field(L + 2 * c4, y, c4, 8, 'Valor do IBS município', money(val(rtc, 'gIBSMun/vIBSMun')), { align: 'right' });
    pdf.field(L + 3 * c4, y, c4, 8, 'Valor do imposto seletivo', money(val(find(nfe, 'ISTot'), 'vIS')), { align: 'right' });
    y += 10;
  }

  // Transport
  pdf.text(L, y, 'TRANSPORTADOR / VOLUMES TRANSPORTADOS', 6.5, { bold: true });
  y += 1;
  const mod: Record<string, string> = { '0': '0 - Por conta do emitente', '1': '1 - Por conta do destinatário', '2': '2 - Por conta de terceiros', '3': '3 - Próprio remetente', '4': '4 - Próprio destinatário', '9': '9 - Sem ocorrência de transporte' };
  pdf.field(L, y, 80, 8, 'Razão social', val(find(nfe, 'transporta'), 'xNome'));
  pdf.field(L + 80, y, 60, 8, 'Frete', mod[val(nfe, 'transp/modFrete')] || val(nfe, 'transp/modFrete'));
  pdf.field(L + 140, y, 56, 8, 'CNPJ / CPF', doc(find(nfe, 'transporta')));
  y += 10;

  // Items
  pdf.text(L, y, 'DADOS DOS PRODUTOS / SERVIÇOS', 6.5, { bold: true });
  y += 1;
  const cols: [string, number, 'left' | 'right' | 'center'][] = [['Código', 16, 'left'], ['Descrição do produto / serviço', 50, 'left'], ['NCM/SH', 14, 'center'], ['CST', 9, 'center'], ['CFOP', 9, 'center'], ['Un', 8, 'center'], ['Quant.', 14, 'right'], ['Valor unit.', 16, 'right'], ['Valor total', 16, 'right'], ['BC ICMS', 14, 'right'], ['V. ICMS', 12, 'right'], ['Alíq. ICMS', 9, 'right'], ['V. IPI', 9, 'right']];
  let x = L;
  pdf.box(L, y, W, 5, 0.3);
  cols.forEach(([h, w, a]) => { pdf.text(a === 'right' ? x + w - 0.8 : a === 'center' ? x + w / 2 : x + 0.8, y + 3.4, h.toUpperCase(), 4.6, { align: a, maxWidth: w - 1 }); x += w; });
  y += 5;
  for (const det of findAll(nfe, 'det')) {
    if (y > 268) { pdf.addPage(); y = 10; }
    const p = find(det, 'prod');
    const icms = find(det, 'ICMS');
    const g = icms?.children?.find((c) => typeof c !== 'string') as El | undefined;
    const cst = val(g, 'orig') + (val(g, 'CST') || val(g, 'CSOSN'));
    const vals = [val(p, 'cProd'), val(p, 'xProd'), val(p, 'NCM'), cst, val(p, 'CFOP'), val(p, 'uCom'), qty(val(p, 'qCom')), money(val(p, 'vUnCom')),
      money(val(p, 'vProd')), money(val(g, 'vBC')), money(val(g, 'vICMS')), val(g, 'pICMS') ? money(val(g, 'pICMS')) : '0,00', money(val(det, 'IPITrib/vIPI'))];
    x = L;
    cols.forEach(([, w, a], i) => { pdf.text(a === 'right' ? x + w - 0.8 : a === 'center' ? x + w / 2 : x + 0.8, y + 3.4, vals[i], 6, { align: a, maxWidth: w - 1 }); x += w; });
    pdf.line(L, y + 5, L + W, y + 5, 0.1);
    y += 5;
  }
  pdf.box(L, y - 5 * findAll(nfe, 'det').length - 5, W, 5 * findAll(nfe, 'det').length + 5, 0.3);

  // Additional information
  y = Math.max(y + 4, 250);
  if (y > 270) { pdf.addPage(); y = 10; }
  pdf.text(L, y, 'DADOS ADICIONAIS', 6.5, { bold: true });
  y += 1;
  pdf.box(L, y, 130, 30, 0.3);
  pdf.text(L + 0.8, y + 2.2, 'INFORMAÇÕES COMPLEMENTARES', 4.6);
  const refs = findAll(nfe, 'refNFe').map((r) => `Ref. NF-e ${formatChave(val(r, 'refNFe') || (r.children || []).join(''))}`);
  pdf.para(L + 1, y + 5, 127, [homolog ? 'EMITIDA EM AMBIENTE DE HOMOLOGAÇÃO - SEM VALOR FISCAL.' : '', ...refs, val(nfe, 'infAdic/infCpl')].filter(Boolean).join(' '), 6.2, 1.3, 9);
  pdf.box(L + 130, y, 66, 30, 0.3);
  pdf.text(L + 130.8, y + 2.2, 'RESERVADO AO FISCO', 4.6);

  if (homolog) pdf.watermark('SEM VALOR FISCAL');
  if (extra.cancelled) pdf.watermark('NF-e CANCELADA');
  return pdf.output();
}

const num = (n: string) => n.padStart(9, '0').replace(/(\d{3})(\d{3})(\d{3})/, '$1.$2.$3');

function danfce(root: El, nfe: El, extra: DanfeExtra): Buffer {
  const items = findAll(nfe, 'det');
  const height = 150 + items.length * 8;
  const pdf = new Pdf(80, height);
  const ide = find(nfe, 'ide');
  const emit = find(nfe, 'emit');
  const dest = find(nfe, 'dest');
  const tot = find(nfe, 'ICMSTot');
  const prot = find(root, 'infProt');
  const chave = (nfe.attrs?.Id || '').replace(/^NFe/, '');
  const homolog = val(ide, 'tpAmb') === '2';
  const C = 40;
  let y = 6;
  const ea = find(emit, 'enderEmit');
  pdf.text(C, y, val(emit, 'xNome'), 8, { bold: true, align: 'center', maxWidth: 74 }); y += 4;
  pdf.text(C, y, `CNPJ ${doc(emit)}  IE ${val(emit, 'IE')}`, 6.5, { align: 'center' }); y += 3.5;
  pdf.text(C, y, `${addrLine(ea)} - ${val(ea, 'xBairro')} - ${val(ea, 'xMun')}/${val(ea, 'UF')}`, 6, { align: 'center', maxWidth: 74 }); y += 4;
  pdf.line(3, y, 77, y, 0.2); y += 3.5;
  pdf.text(C, y, 'DANFE NFC-e - Documento Auxiliar da Nota Fiscal', 6.5, { bold: true, align: 'center' }); y += 3;
  pdf.text(C, y, 'de Consumidor Eletrônica', 6.5, { bold: true, align: 'center' }); y += 4;
  if (homolog) { pdf.text(C, y, 'EMITIDA EM AMBIENTE DE HOMOLOGAÇÃO - SEM VALOR FISCAL', 5.8, { bold: true, align: 'center' }); y += 4; }
  pdf.text(4, y, 'Descrição', 6, { bold: true }); pdf.text(52, y, 'Qtde', 6, { bold: true, align: 'right' }); pdf.text(76, y, 'Valor', 6, { bold: true, align: 'right' }); y += 3.5;
  for (const det of items) {
    const p = find(det, 'prod');
    pdf.text(4, y, `${val(p, 'cProd')} ${val(p, 'xProd')}`, 6, { maxWidth: 72 }); y += 3;
    pdf.text(52, y, `${qty(val(p, 'qCom'))} ${val(p, 'uCom')} x ${money(val(p, 'vUnCom'))}`, 6, { align: 'right' });
    pdf.text(76, y, money(val(p, 'vProd')), 6, { align: 'right' }); y += 4;
  }
  pdf.line(3, y, 77, y, 0.2); y += 3.5;
  pdf.text(4, y, 'Qtde. total de itens', 6.5); pdf.text(76, y, String(items.length), 6.5, { align: 'right' }); y += 3.5;
  if (Number(val(tot, 'vDesc'))) { pdf.text(4, y, 'Descontos R$', 6.5); pdf.text(76, y, money(val(tot, 'vDesc')), 6.5, { align: 'right' }); y += 3.5; }
  pdf.text(4, y, 'Valor a pagar R$', 7.5, { bold: true }); pdf.text(76, y, money(val(tot, 'vNF')), 7.5, { bold: true, align: 'right' }); y += 4.5;
  const tPag: Record<string, string> = { '01': 'Dinheiro', '02': 'Cheque', '03': 'Cartão de crédito', '04': 'Cartão de débito', '05': 'Crédito loja', '15': 'Boleto', '17': 'PIX', '90': 'Sem pagamento', '99': 'Outros' };
  for (const dp of findAll(nfe, 'detPag')) { pdf.text(4, y, tPag[val(dp, 'tPag')] || val(dp, 'xPag') || val(dp, 'tPag'), 6.5); pdf.text(76, y, money(val(dp, 'vPag')), 6.5, { align: 'right' }); y += 3.5; }
  pdf.line(3, y, 77, y, 0.2); y += 3.5;
  const url = val(root, 'urlChave');
  pdf.text(C, y, 'Consulte pela chave de acesso em', 6, { align: 'center' }); y += 3;
  pdf.text(C, y, url, 6, { align: 'center', maxWidth: 74 }); y += 3.5;
  pdf.text(C, y, formatChave(chave), 6.5, { bold: true, align: 'center' }); y += 4.5;
  const name = val(dest, 'xNome');
  const id = doc(dest);
  pdf.text(C, y, id ? `CONSUMIDOR ${id}${name ? ` - ${name}` : ''}` : 'CONSUMIDOR NÃO IDENTIFICADO', 6, { align: 'center', maxWidth: 74 }); y += 4;
  pdf.text(C, y, `NFC-e nº ${val(ide, 'nNF')} Série ${val(ide, 'serie')} ${date(val(ide, 'dhEmi'))} ${time(val(ide, 'dhEmi'))}`, 6.5, { bold: true, align: 'center' }); y += 3.5;
  pdf.text(C, y, prot ? `Protocolo de autorização: ${val(prot, 'nProt')}` : 'NÃO AUTORIZADA - SEM PROTOCOLO', 6, { align: 'center' }); y += 3;
  if (prot) { pdf.text(C, y, `Data de autorização: ${date(val(prot, 'dhRecbto'))} ${time(val(prot, 'dhRecbto'))}`, 6, { align: 'center' }); y += 3; }
  const qr = val(root, 'qrCode');
  if (qr) { y += 2; pdf.qr(C - 17, y, 34, qrMatrix(qr)); y += 36; }
  if (homolog) pdf.text(C, y + 2, 'SEM VALOR FISCAL', 9, { bold: true, align: 'center', gray: 0.5 });
  if (extra.cancelled) pdf.text(C, y + 7, 'NFC-e CANCELADA', 9, { bold: true, align: 'center', gray: 0.5 });
  return pdf.output();
}
