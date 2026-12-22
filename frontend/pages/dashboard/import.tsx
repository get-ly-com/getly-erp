import Link from 'next/link';
import { useRouter } from 'next/router';
import { ChangeEvent, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { celebrate } from '@/components/Celebrate';
import ImportAuditNote from '@/components/ImportAuditNote';
import { expenseCell, ExpenseDateOrder, ExpenseNotice, RepeatChoice } from '@/components/ImportExpenses';
import { ItemExample, ItemNotice, ItemPlan } from '@/components/ImportItems';
import ErrorNotice from '@/components/ErrorNotice';
import SwitchWizard from '@/components/SwitchWizard';
import EmptyState from '@/components/EmptyState';
import { saveCreditLimit } from '@/components/PartyList';
import Icon from '@/components/Icon';
import { toast } from '@/components/Toast';
import { api, today } from '@/lib/api';
import { downloadCsv, parseCsv } from '@/lib/csv';
import { ITEM_COLUMN_NAMES, ITEM_FIELDS, ItemLists, planItems } from '@/lib/importItems';
import { isPlanLocked, useModuleState } from '@/lib/installedModules';
import { itemSaver, loadItemLists } from '@/lib/saveItems';
import { buildExpense, buildLead, ExpenseAccount, expenseKey, numberRepeats, readAllPages, settledDateFormat } from '@/lib/importLists';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/settings.module.css';

// Moves records in from another product's CSV export, using the same create calls the app's own
// forms use. Opening balances are not part of this: they go in as one journal entry.

type Kind = 'leads' | 'contacts' | 'companies' | 'customers' | 'vendors' | 'accounts' | 'items' | 'expenses';
type Field = { key: string; label: string; hint?: string };
type Presets = Record<string, string[]>;

const MAX_ROWS = 5000;
const BATCH = 10;

const KINDS: { id: Kind; label: string; what: string }[] = [
  { id: 'leads', label: 'Leads', what: 'leads' },
  { id: 'contacts', label: 'CRM contacts', what: 'people' },
  { id: 'companies', label: 'CRM companies', what: 'companies' },
  { id: 'customers', label: 'Customers (accounting)', what: 'customers' },
  { id: 'vendors', label: 'Vendors (accounting)', what: 'vendors' },
  { id: 'accounts', label: 'Chart of accounts', what: 'accounts' },
  { id: 'items', label: 'Inventory items', what: 'items' },
  { id: 'expenses', label: 'Expenses', what: 'expenses' }
];

// Lists that belong to a business module: not offered while the free plan locks every module that uses them
const KIND_MODULES: Partial<Record<Kind, string[]>> = { items: ['inventory'], expenses: ['accounting', 'finance'] };

// Matched by their usual column names, so they are offered for every source
const ANY_SOURCE: Kind[] = ['leads', 'expenses'];

const FIELDS: Record<Kind, Field[]> = {
  leads: [
    { key: 'name', label: 'Full name', hint: 'Or use first and last name' },
    { key: 'first_name', label: 'First name' },
    { key: 'last_name', label: 'Last name' },
    { key: 'email', label: 'Email' },
    { key: 'phone', label: 'Phone' },
    { key: 'company', label: 'Company' },
    { key: 'job_title', label: 'Job title' },
    { key: 'source', label: 'Lead source', hint: 'Saved as Import when empty' }
  ],
  contacts: [
    { key: 'name', label: 'Full name', hint: 'Or use first and last name' },
    { key: 'first_name', label: 'First name' },
    { key: 'last_name', label: 'Last name' },
    { key: 'email', label: 'Email' },
    { key: 'phone', label: 'Phone' },
    { key: 'job_title', label: 'Job title' },
    { key: 'company', label: 'Company', hint: 'Linked to a CRM company, which is added if it is new' }
  ],
  companies: [
    { key: 'name', label: 'Company name' },
    { key: 'website', label: 'Website' },
    { key: 'phone', label: 'Phone' },
    { key: 'industry', label: 'Industry' }
  ],
  customers: [
    { key: 'name', label: 'Name' },
    { key: 'email', label: 'Email' },
    { key: 'phone', label: 'Phone' },
    { key: 'address', label: 'Address' },
    { key: 'city', label: 'Town or city' },
    { key: 'region', label: 'State or region' },
    { key: 'postcode', label: 'Postcode or ZIP' },
    { key: 'country', label: 'Country' }
  ],
  vendors: [],
  accounts: [
    { key: 'code', label: 'Account code' },
    { key: 'name', label: 'Account name' },
    { key: 'type', label: 'Account type', hint: 'Read as asset, liability, equity, income or expense' }
  ],
  items: ITEM_FIELDS,
  expenses: [
    { key: 'date', label: 'Date spent' },
    { key: 'amount', label: 'Amount' },
    { key: 'description', label: 'Description' },
    { key: 'category', label: 'Category' },
    { key: 'account', label: 'Expense account', hint: 'The code or name of one of your expense accounts. General Expenses when empty.' }
  ]
};
FIELDS.vendors = FIELDS.customers;
FIELDS.customers = [...FIELDS.customers, { key: 'credit_limit', label: 'Credit limit', hint: 'Leave empty for no limit' }];

const REQUIRED: Record<Kind, string> = {
  leads: 'a name (full, or first and last) or an email',
  contacts: 'a name (full, or first and last) or an email',
  companies: 'a company name',
  customers: 'a name',
  vendors: 'a name',
  accounts: 'an account code, a name and a type',
  items: 'an item name and a SKU',
  expenses: 'a date and an amount'
};

// Header names other tools use, tried after the source's own ones
const GENERIC: Presets = {
  ...ITEM_COLUMN_NAMES,
  name: ['name', 'full name', 'contact name', 'display name', 'customer name', 'vendor name', 'supplier name', 'company name', 'account name', 'item name', 'product name'],
  first_name: ['first name', 'firstname', 'given name'],
  last_name: ['last name', 'lastname', 'surname', 'family name'],
  email: ['email', 'e-mail', 'email address', 'emailaddress', 'emailid', 'work email'],
  phone: ['phone', 'phone number', 'telephone', 'mobile', 'mobile phone', 'work phone'],
  job_title: ['job title', 'title', 'position', 'job position', 'role'],
  company: ['company', 'company name', 'account name', 'organization', 'organisation', 'related company'],
  website: ['website', 'website url', 'web site', 'domain', 'company domain name'],
  industry: ['industry'],
  address: ['address', 'billing address', 'street', 'address line 1', 'street address'],
  city: ['city', 'town', 'town / city'],
  region: ['state', 'region', 'province', 'county', 'state/region'],
  postcode: ['postcode', 'postal code', 'zip', 'zip code', 'postal / zip code'],
  country: ['country', 'country/region'],
  credit_limit: ['credit limit', 'creditlimit', 'credit_limit', 'credit line', 'limit'],
  code: ['code', 'account code', 'account number', 'account #', 'number', 'no.'],
  type: ['type', 'account type'],
  sku: ['sku', 'item code', 'product code', 'internal reference', 'reference', 'part number'],
  barcode: ['barcode', 'upc', 'ean', 'gtin'],
  price: ['price', 'selling price', 'sales price', 'unit price', 'rate', 'sale price', 'list price'],
  unit: ['unit', 'unit of measure', 'usage unit', 'uom'],
  source: ['source', 'lead source', 'original source'],
  date: ['date', 'expense date', 'date spent', 'transaction date', 'spent date'],
  amount: ['amount', 'expense amount', 'total', 'total amount', 'gross', 'cost'],
  description: ['description', 'expense description', 'memo', 'memo/description', 'details', 'notes', 'note'],
  category: ['category', 'expense category', 'category name', 'product category', 'item group', 'group name'],
  account: ['account', 'expense account', 'account code']
};

type Source = { id: string; label: string; howTo: string; presets: Partial<Record<Kind, Presets>> };

// The standard export headers of each product. Each list is tried in order; anything not found
// falls back to the common names above, and everything can be changed by hand.
const SOURCES: Source[] = [
  {
    id: 'quickbooks',
    label: 'QuickBooks Online',
    howTo: 'Customers, vendors and products: open the list, then use the export icon. Chart of accounts: Reports > Account List > Export to CSV. Turn on account numbers (Settings > Advanced) first, so each account has a code.',
    presets: {
      contacts: { name: ['Customer', 'Customer full name', 'Name'], email: ['Email'], phone: ['Phone', 'Phone Numbers', 'Mobile'], company: ['Company', 'Company name'] },
      companies: { name: ['Company', 'Company name', 'Customer'], phone: ['Phone'], website: ['Website'] },
      customers: { name: ['Customer', 'Customer full name', 'Name'], email: ['Email'], phone: ['Phone', 'Phone Numbers', 'Mobile'], address: ['Billing Address', 'Billing Street', 'Full Address'], city: ['Billing City'], region: ['Billing State'], postcode: ['Billing ZIP', 'Billing Zip'], country: ['Billing Country'] },
      vendors: { name: ['Vendor', 'Vendor full name', 'Name'], email: ['Email'], phone: ['Phone', 'Phone Numbers', 'Mobile'], address: ['Address', 'Street Address'], city: ['City'], region: ['State'], postcode: ['ZIP', 'Zip'], country: ['Country'] },
      accounts: { code: ['Account #', 'Account Number', 'Number', 'Num'], name: ['Account', 'Full name', 'Name'], type: ['Type', 'Account Type'] },
      items: { name: ['Product/Service Name', 'Product/Service', 'Name'], sku: ['SKU'], price: ['Sales Price / Rate', 'Sales Price/Rate', 'Price'], unit: ['Unit'] }
    }
  },
  {
    id: 'xero',
    label: 'Xero',
    howTo: 'Contacts: Contacts > All contacts > Export. Chart of accounts: Accounting > Chart of accounts > Export. Items: Business > Products and services > Export.',
    presets: {
      contacts: { name: ['*ContactName', 'ContactName'], first_name: ['FirstName'], last_name: ['LastName'], email: ['EmailAddress'], phone: ['PhoneNumber', 'MobileNumber'] },
      companies: { name: ['*ContactName', 'ContactName'], phone: ['PhoneNumber'], website: ['Website'] },
      customers: { name: ['*ContactName', 'ContactName'], email: ['EmailAddress'], phone: ['PhoneNumber', 'MobileNumber'], address: ['POAddressLine1', 'SAAddressLine1'], city: ['POCity', 'SACity'], region: ['PORegion', 'SARegion'], postcode: ['POPostalCode', 'SAPostalCode'], country: ['POCountry', 'SACountry'] },
      vendors: { name: ['*ContactName', 'ContactName'], email: ['EmailAddress'], phone: ['PhoneNumber', 'MobileNumber'], address: ['POAddressLine1', 'SAAddressLine1'], city: ['POCity', 'SACity'], region: ['PORegion', 'SARegion'], postcode: ['POPostalCode', 'SAPostalCode'], country: ['POCountry', 'SACountry'] },
      accounts: { code: ['*Code', 'Code'], name: ['*Name', 'Name'], type: ['*Type', 'Type'] },
      items: { name: ['ItemName', '*ItemName'], sku: ['*ItemCode', 'ItemCode'], price: ['SalesUnitPrice'] }
    }
  },
  {
    id: 'zoho',
    label: 'Zoho (CRM, Books or Inventory)',
    howTo: 'Zoho CRM: Setup > Data Administration > Export, pick Contacts or Accounts. Zoho Books or Inventory: open Customers, Vendors, Chart of Accounts or Items, then use the menu > Export.',
    presets: {
      contacts: { first_name: ['First Name'], last_name: ['Last Name'], name: ['Full Name', 'Contact Name', 'Display Name'], email: ['Email', 'EmailID'], phone: ['Phone', 'Mobile', 'MobilePhone'], job_title: ['Title', 'Designation'], company: ['Account Name', 'Company Name'] },
      companies: { name: ['Account Name', 'Company Name'], phone: ['Phone'], website: ['Website'], industry: ['Industry'] },
      customers: { name: ['Display Name', 'Customer Name', 'Company Name'], email: ['EmailID', 'Email'], phone: ['Phone', 'MobilePhone'], address: ['Billing Address', 'Billing Street'], city: ['Billing City'], region: ['Billing State'], postcode: ['Billing Code', 'Billing Zip'], country: ['Billing Country'] },
      vendors: { name: ['Display Name', 'Vendor Name', 'Company Name'], email: ['EmailID', 'Email'], phone: ['Phone', 'MobilePhone'], address: ['Billing Address', 'Billing Street'], city: ['Billing City'], region: ['Billing State'], postcode: ['Billing Code', 'Billing Zip'], country: ['Billing Country'] },
      accounts: { code: ['Account Code'], name: ['Account Name'], type: ['Account Type'] },
      items: { name: ['Item Name', 'Name'], sku: ['SKU'], barcode: ['UPC', 'EAN', 'ISBN'], price: ['Rate', 'Selling Price'], unit: ['Unit', 'Usage unit'] }
    }
  },
  {
    id: 'hubspot',
    label: 'HubSpot',
    howTo: 'Open Contacts, Companies or Products, then Export (or Actions > Export) and pick CSV.',
    presets: {
      contacts: { first_name: ['First Name'], last_name: ['Last Name'], email: ['Email'], phone: ['Phone Number', 'Mobile Phone Number'], job_title: ['Job Title'], company: ['Company Name', 'Associated Company'] },
      companies: { name: ['Company name', 'Name'], website: ['Website URL', 'Company Domain Name'], phone: ['Phone Number'], industry: ['Industry'] },
      customers: { name: ['Company name', 'Name'], phone: ['Phone Number'], address: ['Street Address'], city: ['City'], region: ['State/Region'], postcode: ['Postal Code'], country: ['Country/Region'] },
      items: { name: ['Name'], sku: ['SKU'], price: ['Unit price', 'Price'] }
    }
  },
  {
    id: 'odoo',
    label: 'Odoo',
    howTo: 'Open the list (Contacts, Chart of Accounts or Products), select the rows, then Action > Export and save as CSV. Pick the fields shown here when Odoo asks which to export.',
    presets: {
      contacts: { name: ['Name', 'Display Name'], email: ['Email'], phone: ['Phone', 'Mobile'], job_title: ['Job Position'], company: ['Company Name', 'Related Company', 'Company'] },
      companies: { name: ['Name', 'Display Name'], website: ['Website'], phone: ['Phone'], industry: ['Industry'] },
      customers: { name: ['Name', 'Display Name'], email: ['Email'], phone: ['Phone', 'Mobile'], address: ['Street'], city: ['City'], region: ['State'], postcode: ['Zip'], country: ['Country'] },
      vendors: { name: ['Name', 'Display Name'], email: ['Email'], phone: ['Phone', 'Mobile'], address: ['Street'], city: ['City'], region: ['State'], postcode: ['Zip'], country: ['Country'] },
      accounts: { code: ['Code'], name: ['Account Name', 'Name'], type: ['Type', 'Account Type'] },
      items: { name: ['Name', 'Product'], sku: ['Internal Reference'], barcode: ['Barcode'], price: ['Sales Price'], unit: ['Unit of Measure', 'Unit'] }
    }
  },
  { id: 'csv', label: 'Other (any CSV file)', howTo: 'Any CSV with a header row works. Pick which column holds what in the next step.', presets: {} }
];

// The other product's account type, read as one of ours. Checked in this order, so
// "Cost of revenue" is an expense and "Other current liability" is not an asset.
const TYPE_WORDS: [string, string[]][] = [
  ['liability', ['payable', 'liabilit', 'credit card', 'output tax', 'tax payable', 'loan', 'accrual']],
  ['equity', ['equity', 'earnings', 'capital', 'drawings', 'retained']],
  ['expense', ['cost', 'expense', 'overhead', 'depreciation', 'direct costs', 'purchases']],
  ['revenue', ['income', 'revenue', 'sales']],
  ['asset', ['asset', 'receivable', 'bank', 'cash', 'stock', 'inventory', 'prepay', 'input tax', 'clearing', 'current']]
];

const accountType = (value: string) => {
  const text = value.trim().toLowerCase();
  if (!text) return null;
  return TYPE_WORDS.find(([, words]) => words.some((word) => text.includes(word)))?.[0] || null;
};

const isCashType = (value: string) => /\b(bank|cash)\b/i.test(value);

const clean = (header: string) => header.replace(/^﻿/, '').trim().replace(/^\*/, '').toLowerCase();

const guessColumn = (headers: string[], names: string[]) => {
  const wanted = names.map(clean);
  for (const name of wanted) {
    const found = headers.findIndex((header) => clean(header) === name);
    if (found >= 0) return found;
  }
  return -1;
};

// Some reports put a title and the company name above the header row
const findHeaderRow = (rows: string[][], fields: Field[], presets: Presets) => {
  const names = new Set(fields.flatMap(({ key }) => [...(presets[key] || []), ...(GENERIC[key] || [])]).map(clean));
  let best = 0;
  let bestScore = -1;
  rows.slice(0, 10).forEach((row, index) => {
    const score = row.filter((cell) => names.has(clean(cell))).length;
    if (score > bestScore) {
      best = index;
      bestScore = score;
    }
  });
  if (bestScore > 0) return best;
  const wide = rows.findIndex((row) => row.filter((cell) => cell.trim()).length >= 2);
  return wide >= 0 ? wide : 0;
};

const parsePrice = (value: string) => {
  const text = value.replace(/[^0-9.\-]/g, '');
  if (!text) return null;
  const amount = Number(text);
  return Number.isFinite(amount) && amount >= 0 ? Math.round(amount * 100) / 100 : NaN;
};

const lower = (value: unknown) => String(value || '').trim().toLowerCase();

// rows: every row of the file behind this record, when there is more than one
type Planned = { index: number; body: any; key: string; company?: string; rows?: number[] };
type Failed = { index: number; reason: string };

// Turns one row into what the create call takes, or says why it can't be imported
const buildRow = (kind: Exclude<Kind, 'expenses' | 'items'>, get: (key: string) => string): { body?: any; key?: string; company?: string; problem?: string } => {
  if (kind === 'leads') return buildLead(get);
  if (kind === 'contacts') {
    const email = lower(get('email'));
    const name = get('name') || `${get('first_name')} ${get('last_name')}`.trim() || email;
    if (!name) return { problem: 'No name or email' };
    if (email && !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return { problem: `The email "${email}" doesn't look right` };
    return {
      body: { name, email: email || null, phone: get('phone') || null, job_title: get('job_title') || null },
      key: email || `name:${lower(name)}`,
      company: get('company') || undefined
    };
  }
  if (kind === 'companies') {
    const name = get('name');
    if (!name) return { problem: 'No company name' };
    return { body: { name, website: get('website') || null, phone: get('phone') || null, industry: get('industry') || null }, key: lower(name) };
  }
  if (kind === 'customers' || kind === 'vendors') {
    const name = get('name');
    if (!name) return { problem: 'No name' };
    const email = lower(get('email'));
    const address = ['address', 'city', 'region', 'postcode', 'country'].map(get).filter(Boolean).join(', ');
    const rawLimit = kind === 'customers' ? get('credit_limit') : '';
    const credit_limit = rawLimit ? parsePrice(rawLimit) : null;
    if (credit_limit !== null && (Number.isNaN(credit_limit) || credit_limit < 0)) return { problem: `The credit limit "${rawLimit}" isn't a number` };
    return {
      body: { name, email: email || null, phone: get('phone') || null, address: address || null, ...(credit_limit !== null ? { credit_limit } : {}) },
      key: email || `name:${lower(name)}`
    };
  }
  const code = get('code');
  const name = get('name');
  const rawType = get('type');
  if (!code) return { problem: 'No account code' };
  if (!name) return { problem: 'No account name' };
  const type = accountType(rawType);
  if (!type) return { problem: rawType ? `Account type "${rawType}" isn't one we recognise` : 'No account type' };
  return { body: { code, name, type, is_cash: type === 'asset' && isCashType(rawType) }, key: lower(code) };
};

const LIST_PATH: Record<Kind, string> = {
  leads: '/api/crm/leads',
  contacts: '/api/crm/contacts',
  companies: '/api/crm/companies',
  customers: '/api/accounting/customers',
  vendors: '/api/accounting/vendors',
  accounts: '/api/accounting/accounts',
  items: '/api/inventory/items',
  expenses: '/api/accounting/expenses'
};

// The keys already in the app, so those rows are skipped
const existingKeys = (kind: Kind, rows: any[]) => {
  const keys = new Set<string>();
  rows.forEach((row) => {
    if (kind === 'accounts') keys.add(lower(row.code));
    else if (kind === 'items') keys.add(lower(row.sku));
    else if (kind === 'companies') keys.add(lower(row.name));
    else {
      if (row.email) keys.add(lower(row.email));
      keys.add(`name:${lower(row.name)}`);
    }
  });
  return keys;
};

// Read page by page: the list calls can stop at a row limit, and a missed row would be added twice
const readSaved = async (schema: string, table: string, columns: string) => {
  const { tenant } = await api.get('/api/me');
  return readAllPages<any>((from, to) => getSupabase().schema(schema).from(table)
    .select(columns).eq('tenant_id', tenant.id).order('id').range(from, to));
};

const savedExpenseKeys = async () => {
  const rows = await readSaved('accounting', 'expenses', 'expense_date, amount, description, category');
  const numbered = numberRepeats();
  return new Set(rows.map((row) => numbered(expenseKey(row))));
};

const DUPLICATE_BY: Record<Kind, string> = {
  leads: 'email (or name when there is no email)',
  contacts: 'email (or name when there is no email)',
  companies: 'name',
  customers: 'email (or name when there is no email)',
  vendors: 'email (or name when there is no email)',
  accounts: 'account code',
  items: 'SKU',
  expenses: 'date, amount, description and category'
};

export default function Import() {
  return <AppShell><ImportPage /></AppShell>;
}

// Two ways in: everything from the old system at once (with opening balances and undo), or one list
function ImportPage() {
  const wanted = useRouter().query.list;
  const asked = KINDS.find(({ id }) => id === wanted)?.id;
  const [picked, setMode] = useState<'switch' | 'list' | null>(null);
  // ?list=items (from the Items screen) opens that list straight away
  const mode = picked || (asked ? 'list' : 'switch');
  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Move your data in</h1>
          <p className="muted">Bring your books from QuickBooks, Xero, Sage, Tally, Odoo or a spreadsheet. Nothing changes in the old system.</p>
        </div>
      </div>
      <ImportAuditNote />
      <div className="row-actions" role="tablist" aria-label="How to import" style={{ justifyContent: 'flex-start' }}>
        <button role="tab" aria-selected={mode === 'switch'} className={mode === 'switch' ? 'primary' : ''} onClick={() => setMode('switch')}>Switch everything at once</button>
        <button role="tab" aria-selected={mode === 'list'} className={mode === 'list' ? 'primary' : ''} onClick={() => setMode('list')}>Add one list</button>
      </div>
      {mode === 'switch' ? <SwitchWizard /> : <ImportApp key={asked} startWith={asked} />}
    </div>
  );
}

function ImportApp({ startWith }: { startWith?: Kind }) {
  const [sourceId, setSourceId] = useState(startWith ? 'csv' : 'quickbooks');
  const [kind, setKind] = useState<Kind>(startWith || 'customers');
  const [fileName, setFileName] = useState('');
  const [headers, setHeaders] = useState<string[]>([]);
  const [rows, setRows] = useState<string[][]>([]);
  const [mapping, setMapping] = useState<Record<string, number>>({});
  const [dateFormat, setDateFormat] = useState('');
  const [addRepeats, setAddRepeats] = useState(false);
  const [itemLists, setItemLists] = useState<ItemLists | null>(null);
  const [plan, setPlan] = useState<{ add: Planned[]; duplicates: Planned[]; failed: Failed[] } | null>(null);
  const [progress, setProgress] = useState({ done: 0, total: 0 });
  const [summary, setSummary] = useState<{ added: number; duplicates: number; failed: Failed[] } | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const doneRef = useRef<HTMLDivElement>(null);

  const source =SOURCES.find(({ id }) => id === sourceId) || SOURCES[0];
  const fields = FIELDS[kind];
  const presets = source.presets[kind] || {};
  const modules = useModuleState(useAccount()?.tenantId || '');
  const allowed = KINDS.filter(({ id }) => !KIND_MODULES[id]?.every((key) => isPlanLocked(key, modules)));
  const offered = source.id === 'csv' ? allowed : allowed.filter(({ id }) => source.presets[id] || ANY_SOURCE.includes(id));

  const reset = () => {
    setFileName('');
    setHeaders([]);
    setRows([]);
    setMapping({});
    setPlan(null);
    setSummary(null);
    setProgress({ done: 0, total: 0 });
    setError('');
  };

  const pickSource = (id: string) => {
    const next = SOURCES.find((option) => option.id === id) || SOURCES[0];
    setSourceId(id);
    if (next.id !== 'csv' && !next.presets[kind] && !ANY_SOURCE.includes(kind)) setKind((Object.keys(next.presets)[0] as Kind) || 'contacts');
    reset();
  };

  const pickKind = (id: Kind) => {
    setKind(id);
    reset();
  };

  const readFile = async (event: ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    event.target.value = '';
    if (!file) return;
    reset();
    try {
      const all = parseCsv(await file.text());
      if (!all.length) throw new Error('That file is empty.');
      const headerAt = findHeaderRow(all, fields, presets);
      const head = all[headerAt].map((cell) => cell.replace(/^﻿/, '').trim());
      const body = all.slice(headerAt + 1);
      if (!body.length) throw new Error('That file has a header row but no rows under it.');
      if (body.length > MAX_ROWS) throw new Error(`That file has ${body.length.toLocaleString()} rows. Split it into files of up to ${MAX_ROWS.toLocaleString()} rows and import them one at a time.`);
      const guessed: Record<string, number> = {};
      fields.forEach(({ key }) => {
        const fromSource = guessColumn(head, presets[key] || []);
        guessed[key] = fromSource >= 0 ? fromSource : guessColumn(head, GENERIC[key] || []);
      });
      // A "Company Name" column is the contact's company, not the person's name
      if ((kind === 'contacts' || kind === 'leads') && guessed.name >= 0 && guessed.name === guessed.company) guessed.name = -1;
      setFileName(file.name);
      setHeaders(head);
      setRows(body);
      setMapping(guessed);
      if (kind === 'expenses') setDateFormat(settledDateFormat(body.map((row) => row[guessed.date] || '')));
    } catch (err: any) {
      setError(err.message || 'That file could not be read. Save it as CSV and try again.');
    }
  };

  const valueOf = (row: string[], key: string) => {
    const column = mapping[key];
    return column >= 0 ? (row[column] || '').trim() : '';
  };

  const pickColumn = (key: string, column: number) => {
    setMapping({ ...mapping, [key]: column });
    setPlan(null);
    if (kind === 'expenses' && key === 'date') setDateFormat(settledDateFormat(rows.map((row) => row[column] || '')));
  };

  const preview = useMemo(() => rows.slice(0, 10), [rows]);
  const mappedFields = fields.filter(({ key }) => mapping[key] >= 0);

  const check = () => run(async () => {
    setError('');
    setSummary(null);
    setAddRepeats(false);
    try {
      const expenses = kind === 'expenses';
      if (kind === 'items') {
        const [saved, suppliers] = await Promise.all([readSaved('inventory', 'items', 'id, sku, barcode'), readSaved('accounting', 'vendors', 'id, name')]);
        const lists = await loadItemLists(saved, suppliers);
        setItemLists(lists);
        setPlan(planItems(rows.map((row) => (key: string) => valueOf(row, key)), lists, existingKeys(kind, saved)));
        return;
      }
      const existing = expenses ? await savedExpenseKeys() : existingKeys(kind, kind === 'leads' ? await readSaved('crm', 'leads', 'name, email') : await api.get(LIST_PATH[kind]));
      const accounts: ExpenseAccount[] = expenses
        ? (await api.get('/api/accounting/accounts')).filter((row: any) => row.type === 'expense' && row.is_active !== false)
        : [];
      const numbered = numberRepeats();
      const seen = new Set<string>();
      const add: Planned[] = [];
      const duplicates: Planned[] = [];
      const failed: Failed[] = [];
      rows.forEach((row, index) => {
        const get = (key: string) => valueOf(row, key);
        const built: ReturnType<typeof buildRow> = kind === 'expenses' ? buildExpense(get, dateFormat, accounts) : buildRow(kind as Exclude<Kind, 'expenses' | 'items'>, get);
        if (built.problem) return failed.push({ index, reason: built.problem });
        if (expenses) built.key = numbered(built.key);
        // The same record twice in the file counts once
        const item = { index, body: built.body, key: built.key, company: built.company };
        if (existing.has(built.key) || seen.has(built.key)) return duplicates.push(item);
        seen.add(built.key);
        add.push(item);
      });
      setPlan({ add, duplicates, failed });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const toAdd = plan ? [...plan.add, ...(addRepeats ? plan.duplicates : [])] : [];
  const needsDateOrder = kind === 'expenses' && mapping.date >= 0 && !dateFormat;

  const start = () => run(async () => {
    if (!plan) return;
    setError('');
    const failed = [...plan.failed];
    let added = 0;
    let already = 0;
    setProgress({ done: 0, total: toAdd.length });

    // Contacts are linked to CRM companies by name; a missing company is added once
    const companyIds = new Map<string, Promise<string>>();
    if (kind === 'contacts' && plan.add.some(({ company }) => company)) {
      try {
        (await api.get('/api/crm/companies')).forEach((company: any) => companyIds.set(lower(company.name), Promise.resolve(company.id)));
      } catch (err: any) {
        setError(`Could not read your CRM companies: ${err.message}`);
        return;
      }
    }
    const companyId = (name: string) => {
      const key = lower(name);
      if (!companyIds.has(key)) {
        const made = api.post('/api/crm/companies', { name }).then((company: any) => company.id);
        // A failed company can be tried again by a later row
        made.catch(() => companyIds.delete(key));
        companyIds.set(key, made);
      }
      return companyIds.get(key);
    };

    const saveItem = itemLists && itemSaver(itemLists);

    const send = async (item: Planned) => {
      if (kind === 'items' && saveItem) {
        await saveItem(item.body);
        return true;
      }
      // The lead import also skips anyone who is already a contact
      if (kind === 'leads') {
        const { created } = await api.post('/api/crm/leads/import', { rows: [item.body] });
        return created > 0;
      }
      let body = item.body;
      if (item.company) {
        try {
          body = { ...body, company_id: await companyId(item.company) };
        } catch (err: any) {
          throw new Error(`Could not add the company "${item.company}": ${err.message}`);
        }
      }
      const { credit_limit, ...rest } = body;
      const made = await api.post(LIST_PATH[kind], rest);
      if (credit_limit != null && made?.id) await saveCreditLimit(made.id, credit_limit);
      return true;
    };

    for (let at = 0; at < toAdd.length; at += BATCH) {
      const batch = toAdd.slice(at, at + BATCH);
      const results = await Promise.allSettled(batch.map(send));
      results.forEach((result, i) => {
        if (result.status === 'fulfilled' && result.value) added += 1;
        else if (result.status === 'fulfilled') already += 1;
        else (batch[i].rows || [batch[i].index]).forEach((index) => failed.push({ index, reason: result.reason?.message || 'Could not be saved' }));
      });
      setProgress({ done: Math.min(at + BATCH, toAdd.length), total: toAdd.length });
    }

    failed.sort((a, b) => a.index - b.index);
    setSummary({ added, duplicates: plan.add.length + plan.duplicates.length - toAdd.length + already, failed });
    setPlan(null);
    // A finished move is a real win: one burst and a toast, once per import
    if (added > 0) {
      const what = KINDS.find(({ id }) => id === kind)?.what || 'records';
      toast.success('Import finished', {
        detail: `${added.toLocaleString()} ${what} added${failed.length ? `, ${failed.length.toLocaleString()} need a look` : ''}.`
      });
      setTimeout(() => celebrate({ from: doneRef.current?.querySelector('[data-celebrate]') }), 120);
    } else if (failed.length) {
      toast.error('Nothing was imported', { detail: 'Download the rows to see why each one was skipped.' });
    }
  });

  const downloadFailed = () => {
    if (!summary) return;
    downloadCsv(`import-${kind}-not-imported-${today()}.csv`, [
      [...headers, 'Why it was not imported'],
      ...summary.failed.map(({ index, reason }) => [...headers.map((_, column) => rows[index]?.[column] ?? ''), reason])
    ]);
  };

  const kindLabel = KINDS.find(({ id }) => id === kind);
  const running = busy && progress.total > 0;
  const stepNow = summary ? 3 : plan ? 2 : headers.length ? 1 : 0;
  const percent = progress.total ? Math.round((progress.done / progress.total) * 100) : 0;

  return (
    <div className="stack">
      <div className="card" style={{ display: 'grid', gap: 14 }}>
        <ol className={s.stepper} aria-label="Import steps">
          {STEPS.map((name, n) => (
            <li key={name} className={n === stepNow ? s.now : n < stepNow ? s.past : ''} aria-current={n === stepNow ? 'step' : undefined}>
              <i>{n < stepNow ? <Icon name="check" size={13} strokeWidth={2.75} /> : n + 1}</i>{name}
            </li>
          ))}
        </ol>
        <p className="muted small" style={{ margin: 0 }}>
          It&apos;s safe to run an import again, and records already here are skipped. For opening balances, open invoices and bills, use{' '}
          <strong>Switch everything at once</strong>, or enter them as one opening <Link href="/dashboard/accounting/journal">journal entry</Link>.
        </p>
      </div>

      <p className="muted small" style={{ margin: 0 }}>
        Bringing in staff? <Link href="/dashboard/setup/import?dataset=employees">Import employees</Link>. You can match columns there too.
      </p>

      <ErrorNotice title="Import stopped" message={error} />

      <div className="card stack">
        <div>
          <h2 style={{ margin: 0 }}>Where is your data coming from?</h2>
          <p className="muted small" style={{ margin: '4px 0 0' }}>{source.howTo}</p>
        </div>
        <div className="form-grid">
          <label>From
            <select value={sourceId} disabled={busy} onChange={(e) => pickSource(e.target.value)}>
              {SOURCES.map(({ id, label }) => <option key={id} value={id}>{label}</option>)}
            </select>
          </label>
          <label>What to bring in
            <select value={kind} disabled={busy} onChange={(e) => pickKind(e.target.value as Kind)}>
              {offered.map(({ id, label }) => <option key={id} value={id}>{label}</option>)}
            </select>
          </label>
        </div>
        <label className={s.drop}>
          <Icon name="import" size={22} />
          <strong style={{ color: 'var(--text)' }}>{fileName ? `Read ${rows.length.toLocaleString()} rows from ${fileName}` : 'Choose a CSV file'}</strong>
          <span className="small">{fileName ? 'Pick another file to start over.' : `Up to ${MAX_ROWS.toLocaleString()} rows, with a header row.`}</span>
          <input type="file" accept=".csv,text/csv" disabled={busy} onChange={readFile} />
        </label>
        {kind === 'items' && !headers.length && <ItemExample />}
      </div>

      {headers.length > 0 && !summary && (
        <div className="card stack">
          <div>
            <h2 style={{ margin: 0 }}>Check which column is which</h2>
            <p className="muted small" style={{ margin: '4px 0 0' }}>
              {source.presets[kind] ? `We matched the columns from a standard ${source.label} export.` : 'We matched the columns by their usual names.'} Change any that are wrong. Each row needs {REQUIRED[kind]}.
            </p>
          </div>
          <div className="form-grid" style={{ alignItems: 'start' }}>
            {fields.map(({ key, label, hint }) => (
              <label key={key}>{label}
                <select value={mapping[key] ?? -1} disabled={busy} onChange={(e) => pickColumn(key, Number(e.target.value))}>
                  <option value={-1}>Not in this file</option>
                  {headers.map((header, column) => <option key={column} value={column}>{header || `Column ${column + 1}`}</option>)}
                </select>
                {hint && <span className="muted small">{hint}</span>}
              </label>
            ))}
            {kind === 'expenses' && (
              <ExpenseDateOrder value={dateFormat} disabled={busy} onChange={(format) => { setDateFormat(format); setPlan(null); }} />
            )}
          </div>
          {kind === 'items' && <ItemNotice />}
          {kind === 'expenses' && <ExpenseNotice needsDateOrder={needsDateOrder} />}
          {kind === 'accounts' && (
            <p className="muted small">
              Account types are read from words like bank, receivable, payable, equity, income, sales, cost and expense.
              A type we can&apos;t read is listed in the summary so you can add that account by hand.
            </p>
          )}

          <h3 style={{ margin: 0 }}>First {preview.length} rows, as they will be saved</h3>
          <div className="table-wrap">
            <table>
              <thead><tr><th className="num">Row</th>{mappedFields.map(({ key, label }) => <th key={key}>{label}</th>)}</tr></thead>
              <tbody>
                {preview.map((row, index) => (
                  <tr key={index}>
                    <td className="num muted">{index + 1}</td>
                    {mappedFields.map(({ key }) => <td key={key} className="wrap">{(kind === 'expenses' ? expenseCell(key, valueOf(row, key), dateFormat) : valueOf(row, key)) || <span className="muted">Empty</span>}</td>)}
                  </tr>
                ))}
                {!mappedFields.length && <tr><td className="empty">Pick at least one column above</td></tr>}
              </tbody>
            </table>
          </div>
        </div>
      )}

      {headers.length > 0 && !summary && (
        <div className="card stack">
          <div>
            <h2 style={{ margin: 0 }}>Look for records you already have</h2>
            <p className="muted small" style={{ margin: '4px 0 0' }}>Rows are skipped when the {DUPLICATE_BY[kind]} is already here{kind === 'items' ? '' : ', or appears earlier in the file'}.</p>
          </div>
          {!plan && <div><button className="primary" disabled={busy || !mappedFields.length || needsDateOrder} onClick={check}>{busy ? 'Checking…' : 'Check for duplicates'}</button></div>}
          {plan && (
            <>
              <div className="stats">
                <div className="card"><div className="stat-label">New {kindLabel?.what} to add</div><div className="stat-value">{plan.add.length.toLocaleString()}</div></div>
                <div className="card"><div className="stat-label">Already here</div><div className="stat-value">{plan.duplicates.length.toLocaleString()}</div></div>
                <div className="card"><div className="stat-label">Missing something</div><div className="stat-value">{plan.failed.length.toLocaleString()}</div></div>
              </div>
              {itemLists && kind === 'items' && <ItemPlan bodies={plan.add.map(({ body }) => body)} categories={itemLists.categories} />}
              {kind === 'expenses' && <RepeatChoice count={plan.duplicates.length} checked={addRepeats} disabled={busy} onChange={setAddRepeats} />}
              {running && (
                <div role="progressbar" aria-label="Import progress" aria-valuemin={0} aria-valuemax={progress.total} aria-valuenow={progress.done}>
                  <div className={s.progress}><span style={{ width: `${percent}%` }} /></div>
                  <div className={s.progressText} aria-live="polite">
                    <span>Added {progress.done.toLocaleString()} of {progress.total.toLocaleString()}. Keep this page open until it finishes.</span>
                    <span>{percent}%</span>
                  </div>
                </div>
              )}
              <div className="row-actions" style={{ justifyContent: 'flex-start' }}>
                <button className="primary" disabled={busy || !toAdd.length} onClick={start}>
                  {running ? 'Importing…' : `Import ${toAdd.length.toLocaleString()} ${kindLabel?.what}`}
                </button>
                <button disabled={busy} onClick={() => setPlan(null)}>Back</button>
              </div>
            </>
          )}
        </div>
      )}

      {summary && (
        <div className="card" ref={doneRef}>
          <EmptyState
            tone={summary.added > 0 ? 'done' : 'plain'}
            icon={summary.added > 0 ? 'party' : 'import'}
            title={summary.added > 0 ? `${summary.added.toLocaleString()} ${kindLabel?.what} moved in` : 'Nothing new to add'}
            line={<>
              {summary.duplicates.toLocaleString()} skipped because they were already here
              {summary.failed.length > 0 ? `, ${summary.failed.length.toLocaleString()} not imported. Download those rows with the reason for each, fix them and import that file again.` : '.'}
            </>}
            action={{ label: `Open ${kindLabel?.label.toLowerCase()}`, href: LINKS[kind] }}
            secondary={{ label: 'Import another file', onClick: reset }}
          >
            <span data-celebrate aria-hidden="true" />
            <div className={s.progress} style={{ width: 'min(320px, 100%)', marginTop: 8 }}><span className={s.done} style={{ width: '100%' }} /></div>
            {summary.failed.length > 0 && (
              <button type="button" className="small always" style={{ marginTop: 8 }} onClick={downloadFailed}>Download rows not imported</button>
            )}
            {summary.added > 0 && (
              <p className="small" style={{ marginTop: 12 }}>
                Your AI staff can check what you just brought in. <Link href="/dashboard/brain/audit?run=1">Get your free AI staff audit →</Link>
              </p>
            )}
          </EmptyState>
        </div>
      )}
    </div>
  );
}

const STEPS = ['Choose a file', 'Match columns', 'Check and import', 'Done'];

const LINKS: Record<Kind, string> = {
  leads: '/dashboard/crm/leads',
  contacts: '/dashboard/crm/contacts',
  companies: '/dashboard/crm/companies',
  customers: '/dashboard/accounting/customers',
  vendors: '/dashboard/accounting/vendors',
  accounts: '/dashboard/accounting/accounts',
  items: '/dashboard/inventory',
  expenses: '/dashboard/accounting?tab=expenses'
};
