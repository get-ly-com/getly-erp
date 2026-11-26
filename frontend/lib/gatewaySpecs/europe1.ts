import type { GatewaySpec } from '@/lib/gatewaySpecs/types';

// Shop settings form for the Europe group 1 gateways (client safe: plain data only).
export const SPECS: GatewaySpec[] = [
  {
    code: 'rapyd', name: 'Rapyd', where: 'Europe and worldwide',
    fields: [
      { key: 'access_key', label: 'Access key', placeholder: 'rak_…', help: 'Rapyd Client Portal → Developers → API access control' },
      { key: 'country', label: 'Country (two letters)', placeholder: 'GB', pattern: '^[A-Za-z]{2}$', help: 'The buyer country the checkout page offers payment methods for' }
    ],
    secretLabel: 'Secret key',
    secretHelp: 'Rapyd Client Portal → Developers → API access control → Secret key (use the sandbox keys in test mode)',
    testNote: 'Test mode uses sandboxapi.rapyd.net with the sandbox access and secret keys from the Client Portal (toggle "Sandbox" on).'
  },
  {
    code: 'airwallex', name: 'Airwallex', where: 'Europe, UK, Asia-Pacific, US',
    fields: [
      { key: 'client_id', label: 'Client ID', help: 'Airwallex web app → Developer → API keys' }
    ],
    secretLabel: 'API key',
    secretHelp: 'Airwallex web app → Developer → API keys → API key (the one that goes with the client ID)',
    testNote: 'Test mode uses api.sandbox.airwallex.com with keys from your Airwallex sandbox account. Customers pay on a one-time Airwallex payment link and stay on Airwallex’s result page afterwards.'
  },
  {
    code: 'revolut_pay', name: 'Revolut Pay', where: 'UK and Europe',
    fields: [],
    secretLabel: 'Secret API key',
    secretHelp: 'Revolut Business → Merchant → APIs → Merchant API → Secret API key',
    testNote: 'Test mode uses sandbox-merchant.revolut.com with the secret key from your Revolut Business sandbox account.'
  },
  {
    code: 'viva_wallet', name: 'Viva', where: 'Europe',
    fields: [
      { key: 'merchant_id', label: 'Merchant ID', placeholder: 'xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx', pattern: '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$', help: 'Viva banking app → Settings → API Access' },
      { key: 'source_code', label: 'Payment source code', placeholder: '1234', pattern: '^\\d{4}$', help: 'Viva → Sales → Online payments → Websites / apps. Set its success and failure URLs to your site’s /pay/done page.' }
    ],
    secretLabel: 'API key',
    secretHelp: 'Viva banking app → Settings → API Access → API Key (Basic auth key, not the Smart Checkout client secret)',
    testNote: 'Test mode uses demo.vivapayments.com: create a demo account and use its Merchant ID, API key and payment source. Supports EUR, GBP, RON, PLN, CZK, HUF, SEK and DKK.'
  },
  {
    code: 'multisafepay', name: 'MultiSafepay', where: 'Netherlands and Europe',
    fields: [],
    secretLabel: 'Website API key',
    secretHelp: 'MultiSafepay dashboard → Sites → your site → API key',
    testNote: 'Test mode uses testapi.multisafepay.com: use the API key of a site in your MultiSafepay TEST account (testmerchant.multisafepay.com).'
  },
  {
    code: 'payplug', name: 'Payplug', where: 'France',
    fields: [],
    secretLabel: 'Secret key',
    secretHelp: 'Payplug portal → Developers (Développeurs) → API keys. Use the TEST key in test mode and the LIVE key in live mode.',
    testNote: 'One address for both modes: a TEST key puts payments in test mode, where Payplug test cards work. EUR only.'
  },
  {
    code: 'stancer', name: 'Stancer', where: 'France and Europe',
    fields: [],
    secretLabel: 'Secret key',
    secretHelp: 'Stancer dashboard → Developers → API keys → secret key (stest_… for test, sprod_… for live)',
    keyPrefix: { test: 'stest_', live: 'sprod_' },
    testNote: 'One address for both modes: a stest_ key runs test payments with Stancer test cards.'
  },
  {
    code: 'unzer', name: 'Unzer', where: 'Germany, Austria and Europe',
    fields: [],
    secretLabel: 'Private key',
    secretHelp: 'Unzer Insights → Administration → API keys → private key (s-priv-… for sandbox, p-priv-… for production)',
    keyPrefix: { test: 's-priv-', live: 'p-priv-' },
    testNote: 'Test mode uses sbx-api.unzer.com with your sandbox private key (s-priv-…).'
  },
  {
    code: 'przelewy24', name: 'Przelewy24', where: 'Poland',
    fields: [
      { key: 'merchant_id', label: 'Merchant ID', placeholder: '123456', pattern: '^\\d{4,10}$', help: 'Przelewy24 panel → My data' },
      { key: 'pos_id', label: 'POS ID', placeholder: 'Same as merchant ID', pattern: '^\\d{4,10}$', optional: true, help: 'Leave empty if it is the same as the merchant ID' },
      { key: 'country', label: 'Country', placeholder: 'PL', pattern: '^[A-Za-z]{2}$', optional: true },
      { key: 'language', label: 'Payment page language', placeholder: 'pl', pattern: '^[a-z]{2}$', optional: true, help: 'e.g. pl, en, de, cs' }
    ],
    secretLabel: 'API key and CRC key (JSON)',
    secretHelp: 'Przelewy24 panel → My data → API configuration. Paste as {"api_key":"<API key / reports key>","crc":"<CRC key>"}',
    testNote: 'Test mode uses sandbox.przelewy24.pl with the merchant ID, API key and CRC from your sandbox account. The customer’s email is required.'
  },
  {
    code: 'tpay', name: 'Tpay', where: 'Poland',
    fields: [
      { key: 'client_id', label: 'Client ID', help: 'Tpay merchant panel → Integration → API → Open API keys' }
    ],
    secretLabel: 'Client secret',
    secretHelp: 'Tpay merchant panel → Integration → API → Open API keys → Secret',
    testNote: 'Test mode uses openapi.sandbox.tpay.com with keys from a Tpay sandbox account (register.sandbox.tpay.com). The customer’s email is required.'
  },
  {
    code: 'barion', name: 'Barion', where: 'Hungary and Central Europe',
    fields: [
      { key: 'payee_email', label: 'Barion wallet email (payee)', placeholder: 'shop@example.com', pattern: '^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$', help: 'The email of the Barion wallet that receives the money' },
      { key: 'locale', label: 'Payment page language', placeholder: 'en-US', pattern: '^[a-z]{2}-[A-Z]{2}$', optional: true, help: 'e.g. hu-HU, en-US, de-DE, cs-CZ, sk-SK' }
    ],
    secretLabel: 'POSKey',
    secretHelp: 'Barion → My shops → your shop → Details → Secret key (POSKey)',
    testNote: 'Test mode uses api.test.barion.com with the POSKey of a shop in your Barion test account (secure.test.barion.com). Supports HUF, EUR, USD and CZK.'
  },
  {
    code: 'gopay', name: 'GoPay', where: 'Czech Republic, Slovakia and Europe',
    fields: [
      { key: 'goid', label: 'GoID', placeholder: '8123456789', pattern: '^\\d{10}$', help: 'GoPay account → Integration → payment gateway settings' },
      { key: 'client_id', label: 'Client ID', pattern: '^\\d+$', help: 'GoPay account → Integration → API access' },
      { key: 'lang', label: 'Payment page language', placeholder: 'EN', pattern: '^[A-Za-z]{2}$', optional: true, help: 'e.g. CS, SK, EN, DE, PL' }
    ],
    secretLabel: 'Client secret',
    secretHelp: 'GoPay account → Integration → API access → Client secret',
    testNote: 'Test mode uses gw.sandbox.gopay.com with the GoID, client ID and secret of your GoPay sandbox (test) account.'
  },
  {
    code: 'nets_easy', name: 'Nexi Nets Easy', where: 'Nordics and Europe',
    fields: [
      { key: 'terms_url', label: 'Terms and conditions page', placeholder: 'https://yourshop.com/terms', pattern: '^https://.+', help: 'Nets Easy shows this link on its payment page (required)' }
    ],
    secretLabel: 'Secret key',
    secretHelp: 'Nets Easy portal → Company → Integration → Secret key (test-secret-key-… or live-secret-key-…)',
    keyPrefix: { test: 'test-secret-key-', live: 'live-secret-key-' },
    testNote: 'Test mode uses test.api.dibspayment.eu with the test secret key from your Nets Easy test portal.'
  }
];
