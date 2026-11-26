// SAT catalogues used by CFDI 4.0 (catCFDI.xsd), with plain English labels next to the official
// Spanish ones. Only the codes a company picks by hand are listed; c_ClaveProdServ (about 52,000
// codes) and c_ClaveUnidad (about 2,400) are typed as codes, with the common ones suggested here.
// Safe for the browser.

export type Code = { code: string; es: string; en: string };

// c_RegimenFiscal. f = allowed for individuals (persona física), m = companies (persona moral)
export const REGIMENES: (Code & { f: boolean; m: boolean })[] = [
  { code: '601', es: 'General de Ley Personas Morales', en: 'General regime for companies', f: false, m: true },
  { code: '603', es: 'Personas Morales con Fines no Lucrativos', en: 'Non-profit organisations', f: false, m: true },
  { code: '605', es: 'Sueldos y Salarios e Ingresos Asimilados a Salarios', en: 'Salaries and wages', f: true, m: false },
  { code: '606', es: 'Arrendamiento', en: 'Rental income', f: true, m: false },
  { code: '607', es: 'Régimen de Enajenación o Adquisición de Bienes', en: 'Sale or purchase of goods', f: true, m: false },
  { code: '608', es: 'Demás ingresos', en: 'Other income', f: true, m: false },
  { code: '610', es: 'Residentes en el Extranjero sin Establecimiento Permanente en México', en: 'Foreign residents without a permanent establishment', f: true, m: true },
  { code: '611', es: 'Ingresos por Dividendos (socios y accionistas)', en: 'Dividend income', f: true, m: false },
  { code: '612', es: 'Personas Físicas con Actividades Empresariales y Profesionales', en: 'Individuals with business and professional activities', f: true, m: false },
  { code: '614', es: 'Ingresos por intereses', en: 'Interest income', f: true, m: false },
  { code: '615', es: 'Régimen de los ingresos por obtención de premios', en: 'Prize income', f: true, m: false },
  { code: '616', es: 'Sin obligaciones fiscales', en: 'No tax obligations', f: true, m: false },
  { code: '620', es: 'Sociedades Cooperativas de Producción que optan por diferir sus ingresos', en: 'Production cooperatives deferring income', f: false, m: true },
  { code: '621', es: 'Incorporación Fiscal', en: 'Tax incorporation regime (RIF)', f: true, m: false },
  { code: '622', es: 'Actividades Agrícolas, Ganaderas, Silvícolas y Pesqueras', en: 'Farming, livestock, forestry and fishing', f: false, m: true },
  { code: '623', es: 'Opcional para Grupos de Sociedades', en: 'Optional regime for groups of companies', f: false, m: true },
  { code: '624', es: 'Coordinados', en: 'Coordinated (transport groups)', f: false, m: true },
  { code: '625', es: 'Régimen de las Actividades Empresariales con ingresos a través de Plataformas Tecnológicas', en: 'Business income through digital platforms', f: true, m: false },
  { code: '626', es: 'Régimen Simplificado de Confianza', en: 'Simplified trust regime (RESICO)', f: true, m: true }
];

// c_UsoCFDI (what the customer will use the invoice for)
export const USOS: Code[] = [
  { code: 'G01', es: 'Adquisición de mercancías', en: 'Purchase of goods' },
  { code: 'G02', es: 'Devoluciones, descuentos o bonificaciones', en: 'Returns, discounts or rebates' },
  { code: 'G03', es: 'Gastos en general', en: 'General expenses' },
  { code: 'I01', es: 'Construcciones', en: 'Construction' },
  { code: 'I02', es: 'Mobiliario y equipo de oficina por inversiones', en: 'Office furniture and equipment' },
  { code: 'I03', es: 'Equipo de transporte', en: 'Transport equipment' },
  { code: 'I04', es: 'Equipo de computo y accesorios', en: 'Computer equipment' },
  { code: 'I05', es: 'Dados, troqueles, moldes, matrices y herramental', en: 'Dies, moulds and tooling' },
  { code: 'I06', es: 'Comunicaciones telefónicas', en: 'Telephone communications' },
  { code: 'I07', es: 'Comunicaciones satelitales', en: 'Satellite communications' },
  { code: 'I08', es: 'Otra maquinaria y equipo', en: 'Other machinery and equipment' },
  { code: 'D01', es: 'Honorarios médicos, dentales y gastos hospitalarios', en: 'Medical, dental and hospital fees' },
  { code: 'D02', es: 'Gastos médicos por incapacidad o discapacidad', en: 'Medical costs for disability' },
  { code: 'D03', es: 'Gastos funerales', en: 'Funeral costs' },
  { code: 'D04', es: 'Donativos', en: 'Donations' },
  { code: 'D05', es: 'Intereses reales efectivamente pagados por créditos hipotecarios (casa habitación)', en: 'Mortgage interest (home)' },
  { code: 'D06', es: 'Aportaciones voluntarias al SAR', en: 'Voluntary retirement contributions' },
  { code: 'D07', es: 'Primas por seguros de gastos médicos', en: 'Medical insurance premiums' },
  { code: 'D08', es: 'Gastos de transportación escolar obligatoria', en: 'Compulsory school transport' },
  { code: 'D09', es: 'Depósitos en cuentas para el ahorro, primas que tengan como base planes de pensiones', en: 'Savings and pension plan deposits' },
  { code: 'D10', es: 'Pagos por servicios educativos (colegiaturas)', en: 'School fees' },
  { code: 'S01', es: 'Sin efectos fiscales', en: 'No tax effect' },
  { code: 'CP01', es: 'Pagos', en: 'Payments (payment receipts only)' },
  { code: 'CN01', es: 'Nómina', en: 'Payroll' }
];

// c_FormaPago (how it was paid)
export const FORMAS_PAGO: Code[] = [
  { code: '01', es: 'Efectivo', en: 'Cash' },
  { code: '02', es: 'Cheque nominativo', en: 'Cheque' },
  { code: '03', es: 'Transferencia electrónica de fondos', en: 'Bank transfer' },
  { code: '04', es: 'Tarjeta de crédito', en: 'Credit card' },
  { code: '05', es: 'Monedero electrónico', en: 'Electronic wallet' },
  { code: '06', es: 'Dinero electrónico', en: 'Electronic money' },
  { code: '08', es: 'Vales de despensa', en: 'Grocery vouchers' },
  { code: '12', es: 'Dación en pago', en: 'Payment in kind' },
  { code: '13', es: 'Pago por subrogación', en: 'Payment by subrogation' },
  { code: '14', es: 'Pago por consignación', en: 'Payment by consignment' },
  { code: '15', es: 'Condonación', en: 'Debt forgiveness' },
  { code: '17', es: 'Compensación', en: 'Offset' },
  { code: '23', es: 'Novación', en: 'Novation' },
  { code: '24', es: 'Confusión', en: 'Merger of debtor and creditor' },
  { code: '25', es: 'Remisión de deuda', en: 'Debt remission' },
  { code: '26', es: 'Prescripción o caducidad', en: 'Expiry' },
  { code: '27', es: 'A satisfacción del acreedor', en: 'To the creditor’s satisfaction' },
  { code: '28', es: 'Tarjeta de débito', en: 'Debit card' },
  { code: '29', es: 'Tarjeta de servicios', en: 'Service card' },
  { code: '30', es: 'Aplicación de anticipos', en: 'Applying an advance payment' },
  { code: '31', es: 'Intermediario pagos', en: 'Payment intermediary' },
  { code: '99', es: 'Por definir', en: 'To be decided (pay later, PPD)' }
];

export const METODOS_PAGO: Code[] = [
  { code: 'PUE', es: 'Pago en una sola exhibición', en: 'Paid in full now' },
  { code: 'PPD', es: 'Pago en parcialidades o diferido', en: 'Paid later or in instalments' }
];

// c_ObjetoImp (is the line subject to tax)
export const OBJETOS_IMP: Code[] = [
  { code: '01', es: 'No objeto de impuesto', en: 'Not subject to tax' },
  { code: '02', es: 'Sí objeto de impuesto', en: 'Subject to tax' },
  { code: '03', es: 'Sí objeto del impuesto y no obligado al desglose', en: 'Subject to tax, no breakdown required' },
  { code: '04', es: 'Sí objeto del impuesto y no causa impuesto', en: 'Subject to tax, but no tax arises' },
  { code: '05', es: 'Sí objeto del impuesto, IVA crédito PODEBI', en: 'Subject to tax, VAT credit PODEBI' },
  { code: '06', es: 'Sí objeto del IVA, No traslado IVA', en: 'Subject to VAT, VAT not charged' },
  { code: '07', es: 'No traslado del IVA, Sí desglose IEPS', en: 'VAT not charged, IEPS shown' },
  { code: '08', es: 'No traslado del IVA, No desglose IEPS', en: 'VAT not charged, IEPS not shown' }
];

export const EXPORTACION: Code[] = [
  { code: '01', es: 'No aplica', en: 'Not an export' },
  { code: '02', es: 'Definitiva con clave A1', en: 'Definitive export (A1)' },
  { code: '03', es: 'Temporal', en: 'Temporary export' },
  { code: '04', es: 'Definitiva con clave distinta a A1 o cuando no existe enajenación en términos del CFF', en: 'Definitive export, other key or no sale' }
];

export const TIPOS_RELACION: Code[] = [
  { code: '01', es: 'Nota de crédito de los documentos relacionados', en: 'Credit note for the related invoices' },
  { code: '02', es: 'Nota de débito de los documentos relacionados', en: 'Debit note for the related invoices' },
  { code: '03', es: 'Devolución de mercancía sobre facturas o traslados previos', en: 'Return of goods' },
  { code: '04', es: 'Sustitución de los CFDI previos', en: 'Replaces earlier CFDI' },
  { code: '05', es: 'Traslados de mercancías facturados previamente', en: 'Transfer of goods already invoiced' },
  { code: '06', es: 'Factura generada por los traslados previos', en: 'Invoice for earlier transfers' },
  { code: '07', es: 'CFDI por aplicación de anticipo', en: 'Applying an advance payment' }
];

// c_Motivo for cancellation
export const MOTIVOS_CANCELACION: (Code & { needsReplacement: boolean })[] = [
  { code: '01', es: 'Comprobante emitido con errores con relación', en: 'Issued with errors, replaced by a new CFDI', needsReplacement: true },
  { code: '02', es: 'Comprobante emitido con errores sin relación', en: 'Issued with errors, no replacement', needsReplacement: false },
  { code: '03', es: 'No se llevó a cabo la operación', en: 'The sale did not happen', needsReplacement: false },
  { code: '04', es: 'Operación nominativa relacionada en una factura global', en: 'Named sale included in a global invoice', needsReplacement: false }
];

export const UNIDADES: Code[] = [
  { code: 'H87', es: 'Pieza', en: 'Piece' },
  { code: 'E48', es: 'Unidad de servicio', en: 'Service unit' },
  { code: 'ACT', es: 'Actividad', en: 'Activity' },
  { code: 'XUN', es: 'Unidad', en: 'Unit' },
  { code: 'HUR', es: 'Hora', en: 'Hour' },
  { code: 'DAY', es: 'Día', en: 'Day' },
  { code: 'MON', es: 'Mes', en: 'Month' },
  { code: 'KGM', es: 'Kilogramo', en: 'Kilogram' },
  { code: 'GRM', es: 'Gramo', en: 'Gram' },
  { code: 'TNE', es: 'Tonelada', en: 'Tonne' },
  { code: 'LTR', es: 'Litro', en: 'Litre' },
  { code: 'MTR', es: 'Metro', en: 'Metre' },
  { code: 'MTK', es: 'Metro cuadrado', en: 'Square metre' },
  { code: 'MTQ', es: 'Metro cúbico', en: 'Cubic metre' },
  { code: 'KWH', es: 'Kilowatt hora', en: 'Kilowatt hour' },
  { code: 'SET', es: 'Conjunto', en: 'Set' },
  { code: 'XBX', es: 'Caja', en: 'Box' },
  { code: 'PR', es: 'Par', en: 'Pair' }
];

// Generic RFCs (Anexo 20 guide): sales to the general public and to foreign customers
export const RFC_PUBLICO = 'XAXX010101000';
export const RFC_EXTRANJERO = 'XEXX010101000';
// RFC: 3 letters (companies) or 4 (individuals), YYMMDD, 3 characters of homoclave. Ñ and & are allowed.
export const RFC_RE = /^[A-ZÑ&]{3,4}[0-9]{2}(0[1-9]|1[0-2])(0[1-9]|[12][0-9]|3[01])[A-Z0-9]{2}[0-9A]$/;
export const isPersonaMoral = (rfc: string) => rfc.length === 12;

export const label = (list: Code[], code: string | null | undefined) => {
  const c = list.find((x) => x.code === code);
  return c ? `${c.code} ${c.en}` : code || '';
};
