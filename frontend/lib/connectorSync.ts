// Server only. OAuth and record fetching for the ready-made connectors. Each company uses its own
// app (client ID and secret it creates with the provider), kept in Supabase Vault and read back
// only by owners and admins through planning.connector_credentials. Records are mapped to the
// import wizard's rows; nothing is written here, the person reviews a dry run first.
import { SupabaseClient } from '@supabase/supabase-js';
import { ImportKind, Provider } from './connectors';
import { RouteError, call } from './serverDb';

export const XERO_SCOPES = () => process.env.XERO_SCOPES || 'openid profile email offline_access accounting.contacts.read accounting.transactions.read accounting.settings.read';
const QBO_SCOPE = 'com.intuit.quickbooks.accounting';
// Stock sync needs inventory write and locations; older connections are asked to reconnect for them
const SHOPIFY_SCOPES = 'read_products,read_orders,read_customers,read_inventory,write_inventory,read_locations';
const SHOPIFY_API = '2025-01';

export const redirectUri = (origin: string) => `${origin}/dashboard/integrations/callback`;

export function authorizeUrl(provider: Provider, app: { client_id: string; shop?: string | null }, state: string, origin: string) {
  const redirect = encodeURIComponent(redirectUri(origin));
  const s = encodeURIComponent(`${provider}.${state}`);
  if (provider === 'quickbooks') return `https://appcenter.intuit.com/connect/oauth2?client_id=${encodeURIComponent(app.client_id)}&response_type=code&scope=${encodeURIComponent(QBO_SCOPE)}&redirect_uri=${redirect}&state=${s}`;
  if (provider === 'xero') return `https://login.xero.com/identity/connect/authorize?response_type=code&client_id=${encodeURIComponent(app.client_id)}&redirect_uri=${redirect}&scope=${encodeURIComponent(XERO_SCOPES())}&state=${s}`;
  if (provider === 'shopify') {
    if (!app.shop) throw new RouteError('Add your shop address first');
    return `https://${app.shop}/admin/oauth/authorize?client_id=${encodeURIComponent(app.client_id)}&scope=${SHOPIFY_SCOPES}&redirect_uri=${redirect}&state=${s}`;
  }
  throw new RouteError('Stripe connects with a restricted key, not a sign-in');
}

const basic = (id: string, secret: string) => `Basic ${Buffer.from(`${id}:${secret}`).toString('base64')}`;

async function json(response: Response, what: string) {
  const body = await response.json().catch(() => null);
  if (!response.ok) {
    const reason = body?.error_description || body?.error?.message || body?.Fault?.Error?.[0]?.Message || body?.Detail || body?.errors || response.statusText;
    throw new RouteError(`${what} said no (${response.status}${reason ? `: ${String(typeof reason === 'string' ? reason : JSON.stringify(reason)).slice(0, 160)}` : ''})`, 502);
  }
  return body;
}

const form = (data: Record<string, string>) => Object.entries(data).map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`).join('&');

export async function exchangeCode(provider: Provider, app: { client_id: string; client_secret: string; shop?: string | null }, code: string, origin: string) {
  if (provider === 'quickbooks' || provider === 'xero') {
    const url = provider === 'quickbooks' ? 'https://oauth.platform.intuit.com/oauth2/v1/tokens/bearer' : 'https://identity.xero.com/connect/token';
    const tokens = await json(await fetch(url, {
      method: 'POST',
      headers: { Authorization: basic(app.client_id, app.client_secret), 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
      body: form({ grant_type: 'authorization_code', code, redirect_uri: redirectUri(origin) }),
      signal: AbortSignal.timeout(15000)
    }), provider === 'quickbooks' ? 'Intuit' : 'Xero');
    return tokens;
  }
  if (provider === 'shopify') {
    return json(await fetch(`https://${app.shop}/admin/oauth/access_token`, {
      method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify({ client_id: app.client_id, client_secret: app.client_secret, code }),
      signal: AbortSignal.timeout(15000)
    }), 'Shopify');
  }
  throw new RouteError('Not an OAuth connector');
}

async function refresh(provider: Provider, creds: any) {
  const url = provider === 'quickbooks' ? 'https://oauth.platform.intuit.com/oauth2/v1/tokens/bearer' : 'https://identity.xero.com/connect/token';
  return json(await fetch(url, {
    method: 'POST',
    headers: { Authorization: basic(creds.client_id, creds.client_secret), 'Content-Type': 'application/x-www-form-urlencoded', Accept: 'application/json' },
    body: form({ grant_type: 'refresh_token', refresh_token: creds.tokens?.refresh_token || '' }),
    signal: AbortSignal.timeout(15000)
  }), provider === 'quickbooks' ? 'Intuit' : 'Xero');
}

// A fresh access token, refreshed and saved when it is close to running out
async function accessToken(db: SupabaseClient, tenant: string, provider: Provider, creds: any) {
  if (provider === 'shopify' || provider === 'stripe') return creds.tokens?.access_token || creds.client_secret;
  const expires = creds.expires_at ? new Date(creds.expires_at).getTime() : 0;
  if (expires - Date.now() > 120000) return creds.tokens.access_token;
  const fresh = await refresh(provider, creds);
  const merged = { ...creds.tokens, ...fresh };
  await call(db, 'save_tokens', { p_tenant: tenant, p_provider: provider, p_tokens: merged, p_expires_at: new Date(Date.now() + Number(fresh.expires_in || 1800) * 1000).toISOString() });
  return merged.access_token;
}

// ---------------------------------------------------------------- QuickBooks
const QBO_HOSTS = ['https://quickbooks.api.intuit.com', 'https://sandbox-quickbooks.api.intuit.com'];
async function qboQuery(token: string, realm: string, query: string) {
  let last: any;
  for (const host of QBO_HOSTS) {
    const response = await fetch(`${host}/v3/company/${encodeURIComponent(realm)}/query?query=${encodeURIComponent(query)}&minorversion=73`, {
      headers: { Authorization: `Bearer ${token}`, Accept: 'application/json' }, signal: AbortSignal.timeout(20000)
    });
    // Apps with development keys only reach the sandbox
    if (response.status === 401 || response.status === 403) { last = response; continue; }
    return (await json(response, 'QuickBooks')).QueryResponse || {};
  }
  return json(last, 'QuickBooks');
}

export async function qboCompanyName(token: string, realm: string) {
  for (const host of QBO_HOSTS) {
    const response = await fetch(`${host}/v3/company/${encodeURIComponent(realm)}/companyinfo/${encodeURIComponent(realm)}?minorversion=73`, {
      headers: { Authorization: `Bearer ${token}`, Accept: 'application/json' }, signal: AbortSignal.timeout(15000)
    });
    if (response.ok) return (await response.json())?.CompanyInfo?.CompanyName || null;
  }
  return null;
}

const addr = (a: any) => (a ? [a.Line1, a.Line2, a.City, a.CountrySubDivisionCode, a.PostalCode, a.Country].filter(Boolean).join(', ') : '');

async function fromQbo(token: string, realm: string, kind: ImportKind) {
  if (kind === 'customers' || kind === 'vendors') {
    const entity = kind === 'customers' ? 'Customer' : 'Vendor';
    const r = await qboQuery(token, realm, `select * from ${entity} where Active = true maxresults 1000`);
    return (r[entity] || []).map((c: any) => ({
      external_ref: `qbo-${c.Id}`, name: c.DisplayName || c.CompanyName, email: c.PrimaryEmailAddr?.Address || '', phone: c.PrimaryPhone?.FreeFormNumber || '', address: addr(c.BillAddr)
    }));
  }
  if (kind === 'items') {
    const r = await qboQuery(token, realm, "select * from Item where Active = true and Type = 'Inventory' maxresults 1000");
    return (r.Item || []).map((i: any) => ({
      external_ref: `qbo-${i.Id}`, sku: i.Sku || `QB-${i.Id}`, name: i.Name, price: String(i.UnitPrice ?? ''), quantity: String(Math.max(0, Math.round(Number(i.QtyOnHand || 0)))),
      unit_cost: String(i.PurchaseCost ?? ''), reorder_level: String(Math.round(Number(i.ReorderPoint || 0)))
    }));
  }
  if (kind === 'invoices' || kind === 'bills') {
    const entity = kind === 'invoices' ? 'Invoice' : 'Bill';
    const r = await qboQuery(token, realm, `select * from ${entity} where Balance > '0' maxresults 1000`);
    return (r[entity] || []).map((x: any) => ({
      external_ref: `qbo-${x.Id}`, number: x.DocNumber || '', [kind === 'invoices' ? 'customer' : 'vendor']: (kind === 'invoices' ? x.CustomerRef?.name : x.VendorRef?.name) || '',
      date: x.TxnDate, due_date: x.DueDate || '', amount: String(x.Balance), currency: x.CurrencyRef?.value || '', description: x.PrivateNote || ''
    }));
  }
  throw new RouteError('QuickBooks can’t send that kind of record');
}

// ---------------------------------------------------------------- Xero
async function xero(token: string, tenantId: string, path: string) {
  return json(await fetch(`https://api.xero.com/api.xro/2.0/${path}`, {
    headers: { Authorization: `Bearer ${token}`, 'xero-tenant-id': tenantId, Accept: 'application/json' }, signal: AbortSignal.timeout(20000)
  }), 'Xero');
}

export async function xeroTenant(token: string) {
  const list = await json(await fetch('https://api.xero.com/connections', { headers: { Authorization: `Bearer ${token}`, Accept: 'application/json' }, signal: AbortSignal.timeout(15000) }), 'Xero');
  const first = Array.isArray(list) ? list.find((c: any) => c.tenantType === 'ORGANISATION') || list[0] : null;
  if (!first) throw new RouteError('Xero didn’t share an organisation. Connect again and choose one.', 502);
  return { id: first.tenantId as string, name: first.tenantName as string };
}

const xeroDate = (v: string) => (v ? String(v).slice(0, 10) : '');

async function fromXero(token: string, tenantId: string, kind: ImportKind) {
  if (kind === 'customers' || kind === 'vendors') {
    const out: any[] = [];
    for (let page = 1; page <= 10; page += 1) {
      const r = await xero(token, tenantId, `Contacts?page=${page}&where=${encodeURIComponent(kind === 'customers' ? 'IsCustomer==true' : 'IsSupplier==true')}`);
      const list = r.Contacts || [];
      out.push(...list.map((c: any) => ({
        external_ref: `xero-${c.ContactID}`, name: c.Name, email: c.EmailAddress || '',
        phone: (c.Phones || []).map((p: any) => [p.PhoneCountryCode, p.PhoneAreaCode, p.PhoneNumber].filter(Boolean).join(' ')).find(Boolean) || '',
        address: addr((c.Addresses || []).map((a: any) => ({ Line1: a.AddressLine1, City: a.City, CountrySubDivisionCode: a.Region, PostalCode: a.PostalCode, Country: a.Country })).find((a: any) => a.Line1))
      })));
      if (list.length < 100) break;
    }
    return out;
  }
  if (kind === 'items') {
    const r = await xero(token, tenantId, 'Items');
    return (r.Items || []).filter((i: any) => i.IsTrackedAsInventory).map((i: any) => ({
      external_ref: `xero-${i.ItemID}`, sku: i.Code, name: i.Name || i.Code, price: String(i.SalesDetails?.UnitPrice ?? ''),
      quantity: String(Math.max(0, Math.round(Number(i.QuantityOnHand || 0)))), unit_cost: String(i.PurchaseDetails?.UnitPrice ?? ''), reorder_level: ''
    }));
  }
  if (kind === 'invoices' || kind === 'bills') {
    const type = kind === 'invoices' ? 'ACCREC' : 'ACCPAY';
    const out: any[] = [];
    for (let page = 1; page <= 10; page += 1) {
      const r = await xero(token, tenantId, `Invoices?page=${page}&where=${encodeURIComponent(`Type=="${type}" AND Status=="AUTHORISED"`)}`);
      const list = r.Invoices || [];
      out.push(...list.filter((x: any) => Number(x.AmountDue) > 0).map((x: any) => ({
        external_ref: `xero-${x.InvoiceID}`, number: x.InvoiceNumber || '', [kind === 'invoices' ? 'customer' : 'vendor']: x.Contact?.Name || '',
        date: xeroDate(x.DateString || x.Date), due_date: xeroDate(x.DueDateString || x.DueDate), amount: String(x.AmountDue), currency: x.CurrencyCode || '', description: x.Reference || ''
      })));
      if (list.length < 100) break;
    }
    return out;
  }
  throw new RouteError('Xero can’t send that kind of record');
}

// ---------------------------------------------------------------- Shopify
export async function shopify(shop: string, token: string, path: string) {
  return json(await fetch(`https://${shop}/admin/api/${SHOPIFY_API}/${path}`, {
    headers: { 'X-Shopify-Access-Token': token, Accept: 'application/json' }, signal: AbortSignal.timeout(20000)
  }), 'Shopify');
}

export const shopifyProducts = (products: any[]) => products.flatMap((p: any) => (p.variants || []).map((v: any) => ({
  external_ref: `shopify-variant-${v.id}`, sku: v.sku || `SHOP-${v.id}`,
  name: (p.variants || []).length > 1 && v.title && v.title !== 'Default Title' ? `${p.title} (${v.title})` : p.title,
  price: String(v.price ?? ''), quantity: String(Math.max(0, Number(v.inventory_quantity || 0))), unit_cost: '', reorder_level: ''
})));

const UNPAID = ['pending', 'authorized', 'partially_paid'];
export const shopifyOrders = (orders: any[]) => orders.filter((o: any) => UNPAID.includes(o.financial_status) && !o.cancelled_at).map((o: any) => ({
  external_ref: `shopify-order-${o.id}`, number: String(o.name || o.order_number || ''),
  customer: [o.customer?.first_name, o.customer?.last_name].filter(Boolean).join(' ') || o.customer?.email || o.email || 'Shopify customer',
  email: o.customer?.email || o.email || '', date: String(o.created_at || '').slice(0, 10), due_date: '',
  amount: String(o.total_outstanding ?? o.total_price), currency: o.currency || '', description: `Shopify order ${o.name || ''}`.trim()
}));

async function fromShopify(shop: string, token: string, kind: ImportKind) {
  if (kind === 'items') return shopifyProducts((await shopify(shop, token, 'products.json?limit=250&status=active')).products || []);
  if (kind === 'customers') {
    return ((await shopify(shop, token, 'customers.json?limit=250')).customers || []).map((c: any) => ({
      external_ref: `shopify-customer-${c.id}`, name: [c.first_name, c.last_name].filter(Boolean).join(' ') || c.email, email: c.email || '', phone: c.phone || '',
      address: addr(c.default_address ? { Line1: c.default_address.address1, City: c.default_address.city, CountrySubDivisionCode: c.default_address.province, PostalCode: c.default_address.zip, Country: c.default_address.country } : null)
    }));
  }
  if (kind === 'invoices') return shopifyOrders((await shopify(shop, token, 'orders.json?limit=250&status=open&financial_status=unpaid')).orders || []);
  throw new RouteError('Shopify can’t send that kind of record');
}

// Webhooks: new orders and product changes come to our signed endpoint; new customers go to an
// incoming webhook in Integrations, which adds them as leads
export async function registerShopifyHooks(shop: string, token: string, ordersUrl: string, customersUrl: string | null) {
  const topics: [string, string][] = [['orders/create', ordersUrl], ['orders/paid', ordersUrl], ['orders/cancelled', ordersUrl], ['products/create', ordersUrl], ['products/update', ordersUrl], ['app/uninstalled', ordersUrl]];
  if (customersUrl) topics.push(['customers/create', customersUrl]);
  const done: string[] = [];
  for (const [topic, address] of topics) {
    const response = await fetch(`https://${shop}/admin/api/${SHOPIFY_API}/webhooks.json`, {
      method: 'POST', headers: { 'X-Shopify-Access-Token': token, 'Content-Type': 'application/json' },
      body: JSON.stringify({ webhook: { topic, address, format: 'json' } }), signal: AbortSignal.timeout(15000)
    });
    // 422 means it is already there
    if (response.ok || response.status === 422) done.push(topic);
  }
  return done;
}

// ---------------------------------------------------------------- Stripe
async function fromStripe(key: string) {
  const out: any[] = [];
  let after = '';
  for (let page = 0; page < 5; page += 1) {
    const r = await json(await fetch(`https://api.stripe.com/v1/payouts?limit=100${after ? `&starting_after=${after}` : ''}`, {
      headers: { Authorization: `Bearer ${key}` }, signal: AbortSignal.timeout(20000)
    }), 'Stripe');
    const list = r.data || [];
    out.push(...list.filter((p: any) => p.status === 'paid').map((p: any) => ({
      external_ref: `stripe-${p.id}`, date: new Date(Number(p.arrival_date) * 1000).toISOString().slice(0, 10),
      description: `Stripe payout ${p.id}${p.statement_descriptor ? ` ${p.statement_descriptor}` : ''}`,
      amount: String(Number(p.amount) / 100), currency: String(p.currency || '').toUpperCase()
    })));
    if (!r.has_more || !list.length) break;
    after = list[list.length - 1].id;
  }
  return out;
}

export async function fetchRecords(db: SupabaseClient, tenant: string, provider: Provider, kind: ImportKind) {
  const creds = await call<any>(db, 'connector_credentials', { p_tenant: tenant, p_provider: provider });
  const token = await accessToken(db, tenant, provider, creds);
  if (provider === 'quickbooks') return fromQbo(token, creds.external_id, kind);
  if (provider === 'xero') return fromXero(token, creds.external_id, kind);
  if (provider === 'shopify') return fromShopify(creds.shop, token, kind);
  if (provider === 'stripe') {
    if (kind !== 'bank_lines') throw new RouteError('Stripe sends payouts as bank lines');
    return fromStripe(creds.client_secret);
  }
  throw new RouteError('Connector not found');
}
