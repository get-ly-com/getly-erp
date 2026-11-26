// Industry POS profiles (commerce.pos_industries, migration 1573). A profile is a list of feature tokens:
//   age_check:18  serials  warranty:12  service_ticket:Repair:5  rental:7  measurements:Chest|Waist
//   delivery  gift_note  instalments, plus links to screens that already exist (weighed, prescriptions, menu, ...)

export type PosFeature = {
  code: string;
  minAge?: number;
  months?: number;
  label?: string;
  days?: number;
  fields?: string[];
};

export type PosIndustry = {
  code: string; name: string; sector: string; features: string[]; quick_keys: string[];
  followups: string[]; receipt_note: string | null; return_days: number; sort: number;
  followup_details?: { key: string; event_key: string; name: string; delay_minutes: number; sms_body: string }[];
};

export type PosProfile = {
  can_edit: boolean;
  industry: PosIndustry | null;
  features?: string[];
  features_off?: string[];
  quick_keys?: string[];
  receipt_note?: string | null;
  followups_installed?: number;
  open_tickets?: number;
  rentals_out?: number;
};

export function parseFeature(token: string): PosFeature {
  const [code, a, b] = token.split(':');
  switch (code) {
    case 'age_check': return { code, minAge: Number(a) || 18 };
    case 'warranty': return { code, months: Number(a) || 12 };
    case 'service_ticket': return { code, label: a || 'Ticket', days: Number(b) || 3 };
    case 'rental': return { code, days: Number(a) || 1 };
    case 'measurements': return { code, fields: (a || '').split('|').filter(Boolean) };
    default: return { code };
  }
}

export const parseFeatures = (tokens: string[] | undefined | null) => (tokens || []).map(parseFeature);

export const findFeature = (features: PosFeature[], code: string) => features.find((f) => f.code === code) || null;

// What each feature means, and where an existing screen covers it
export const FEATURE_INFO: Record<string, { label: string; hint: string; href?: string }> = {
  age_check: { label: 'ID age check', hint: 'The till asks for an ID check before the sale.' },
  serials: { label: 'Serial and IMEI numbers', hint: 'Record the serial of each item sold.' },
  warranty: { label: 'Warranty', hint: 'Warranty end date kept on the sale; reminder before it ends.' },
  service_ticket: { label: 'Drop-off tickets', hint: 'Repairs, alterations and orders get a ticket and a ready-to-collect message.', href: '/dashboard/shop/tickets' },
  rental: { label: 'Rentals', hint: 'Return date on the sale; reminder the day before.', href: '/dashboard/shop/tickets' },
  measurements: { label: 'Measurements', hint: 'Sizes or prescriptions saved with the sale.' },
  delivery: { label: 'Delivery date and address', hint: 'Delivery details captured at the till.', href: '/dashboard/shop/delivery' },
  gift_note: { label: 'Gift note', hint: 'A gift message printed on the receipt.' },
  instalments: { label: 'Pay in instalments', hint: 'Split the price into instalments at the till.', href: '/dashboard/shop/instalments' },
  weighed: { label: 'Scale and weighed items', hint: 'Sell by weight from scale labels.', href: '/dashboard/shop/scale' },
  prescriptions: { label: 'Prescriptions', hint: 'Prescription and controlled medicines.', href: '/dashboard/shop/pharmacy' },
  menu: { label: 'Menu options', hint: 'Sizes, extras and choices on each item.', href: '/dashboard/shop/modifiers' },
  kitchen: { label: 'Kitchen screen', hint: 'Orders go to the kitchen display.', href: '/dashboard/shop/kitchen' },
  tables: { label: 'Tables', hint: 'Floor plan and table service.', href: '/dashboard/shop/floor' },
  bookings: { label: 'Bookings', hint: 'Appointments and reminders.', href: '/dashboard/scheduler' },
  loyalty: { label: 'Loyalty points', hint: 'Points earned and spent at the till.', href: '/dashboard/shop/settings' },
  gift_cards: { label: 'Gift cards', hint: 'Sell and redeem gift cards.', href: '/dashboard/shop/gift-cards' },
  jewellery: { label: 'Jewellery tools', hint: 'Gold rates, making charges and certificates.', href: '/dashboard/shop/jewellery' },
  car_wash: { label: 'Car wash tools', hint: 'Wash packages, bays and plates.', href: '/dashboard/shop/car-wash' },
  parking: { label: 'Parking tools', hint: 'Tickets, rates and validation.', href: '/dashboard/shop/parking' }
};

export function featureTitle(f: PosFeature): string {
  const base = FEATURE_INFO[f.code]?.label || f.code;
  if (f.code === 'age_check') return `${base} (${f.minAge}+)`;
  if (f.code === 'warranty') return `${base} (${f.months} months)`;
  if (f.code === 'service_ticket') return `${f.label} tickets (${f.days} ${f.days === 1 ? 'day' : 'days'})`;
  if (f.code === 'rental') return `${base} (${f.days} ${f.days === 1 ? 'day' : 'days'})`;
  if (f.code === 'measurements') return `${base}: ${(f.fields || []).join(', ')}`;
  return base;
}

export const addDays = (days: number) => {
  const d = new Date();
  d.setDate(d.getDate() + days);
  return d.toISOString().slice(0, 10);
};
