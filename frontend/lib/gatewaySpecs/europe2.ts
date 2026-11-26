import type { GatewaySpec } from '@/lib/gatewaySpecs/types';

// Shop settings form for the Europe (group 2) gateways in lib/payExtra/europe2.ts. Client safe: plain data only.
export const SPECS: GatewaySpec[] = [
  {
    code: 'payu', name: 'PayU', where: 'Poland, Czechia, Romania, Hungary',
    fields: [
      { key: 'client_id', label: 'OAuth client id (client_id)', placeholder: '300746', pattern: '^\\d+$', help: 'PayU panel → Online payments → My shops → POS → OAuth protocol keys' },
      { key: 'pos_id', label: 'POS id (pos_id)', placeholder: '300746', pattern: '^\\d+$', optional: true, help: 'Usually the same as the client id; leave empty to use it' }
    ],
    secretLabel: 'OAuth client secret (client_secret)',
    secretHelp: 'PayU panel → Online payments → My shops → your POS → "OAuth protocol" client_secret (not the second key / MD5).',
    testNote: 'Test mode uses the PayU sandbox (secure.snd.payu.com), which needs a separate sandbox account and its own POS keys.'
  },
  {
    code: 'swedbank_pay', name: 'Swedbank Pay', where: 'Sweden, Norway, Denmark, Finland, Baltics',
    fields: [
      { key: 'payee_id', label: 'Payee id (merchant id)', placeholder: '5cabf558-5283-482f-b252-4d58e06f6f3b', pattern: '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' },
      { key: 'payee_name', label: 'Shop name shown to payers', placeholder: 'My Shop', optional: true }
    ],
    secretLabel: 'Access token',
    secretHelp: 'Swedbank Pay Merchant Portal → Settings → Access tokens: create a token for Online Payments (Checkout v3).',
    testNote: 'Test mode calls the external integration environment (api.externalintegration.payex.com) with a test merchant account and token.'
  },
  {
    code: 'vipps_mobilepay', name: 'Vipps MobilePay', where: 'Norway, Denmark, Finland',
    fields: [
      { key: 'client_id', label: 'Client id', placeholder: 'fb492b5e-7907-4d83-ba20-c7fb60ca35de', pattern: '^[0-9a-fA-F-]{20,64}$' },
      { key: 'msn', label: 'Merchant serial number (MSN)', placeholder: '123456', pattern: '^\\d{5,7}$' }
    ],
    secretLabel: 'Client secret and subscription key (JSON)',
    secretHelp: 'portal.vippsmobilepay.com → Developer → API keys. Paste as {"client_secret":"...","subscription_key":"..."} (subscription key = Ocp-Apim-Subscription-Key).',
    testNote: 'Test mode uses apitest.vipps.no with your test sales unit keys and the Vipps MobilePay test app.'
  },
  {
    code: 'comgate', name: 'Comgate', where: 'Czechia, Slovakia',
    fields: [
      { key: 'merchant', label: 'Merchant (shop) id', placeholder: '123456', pattern: '^\\d+$', help: 'Comgate Client Portal → Integration → shop connection' }
    ],
    secretLabel: 'Shop secret (password)',
    secretHelp: 'Comgate Client Portal → Integration → your shop connection → secret. Allow the REST API and add our server IPs if Comgate asks.',
    testNote: 'Same host for test and live; in test mode payments are created with test=true and move no money.'
  },
  {
    code: 'paynl', name: 'Pay.nl', where: 'Netherlands, Belgium',
    fields: [
      { key: 'service_id', label: 'Sales location id (SL code)', placeholder: 'SL-1234-5678', pattern: '^SL-\\d{4}-\\d{4}$' },
      { key: 'token_code', label: 'Token code (AT code)', placeholder: 'AT-1234-5678', pattern: '^AT-\\d{4}-\\d{4}$', optional: true, help: 'Fill this to use the merchant API token; leave empty to use the sales location secret' }
    ],
    secretLabel: 'API token or sales location secret',
    secretHelp: 'PAY. admin → Merchant → Company information (API token, with the AT code) or Settings → Sales locations (secret, with the SL code).',
    testNote: 'Test mode marks orders as integration test orders; no money moves.'
  },
  {
    code: 'liqpay', name: 'LiqPay', where: 'Ukraine',
    fields: [
      { key: 'public_key', label: 'Public key', placeholder: 'i00000000000', pattern: '^(sandbox_)?i\\d+$' }
    ],
    secretLabel: 'Private key',
    secretHelp: 'LiqPay business cabinet → your shop → Settings → API keys. The customer receives a LiqPay invoice link (email or phone needed).',
    testNote: 'For test mode use the sandbox key pair LiqPay shows (keys starting with sandbox_).'
  },
  {
    code: 'wayforpay', name: 'WayForPay', where: 'Ukraine',
    fields: [
      { key: 'merchant_account', label: 'Merchant account (login)', placeholder: 'my_shop_com', pattern: '^[A-Za-z0-9_.-]+$' },
      { key: 'merchant_domain', label: 'Shop domain', placeholder: 'myshop.com', pattern: '^[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$', help: 'The domain registered for the shop in WayForPay' }
    ],
    secretLabel: 'Secret key (SecretKey)',
    secretHelp: 'WayForPay merchant cabinet → Store settings → Merchant details → SecretKey.',
    testNote: 'WayForPay has no separate sandbox host: use its public test merchant (test_merch_n1) or test mode in your merchant cabinet.'
  },
  {
    code: 'fondy', name: 'Fondy', where: 'Ukraine, Europe, UK',
    fields: [
      { key: 'merchant_id', label: 'Merchant id', placeholder: '1396424', pattern: '^\\d+$' },
      { key: 'host', label: 'API host', optional: true, options: [{ value: 'eu', label: 'pay.fondy.eu' }, { value: 'com', label: 'pay.fondy.com' }] }
    ],
    secretLabel: 'Payment key',
    secretHelp: 'Fondy merchant portal → Merchant settings → Technical settings → Payment key.',
    testNote: 'Fondy uses the same host for tests: use the test merchant 1396424 with payment key "test", or test mode on your merchant.'
  },
  {
    code: 'buckaroo', name: 'Buckaroo', where: 'Netherlands, Belgium, Germany',
    fields: [
      { key: 'website_key', label: 'Website key', placeholder: 'ABCD1234ef', pattern: '^[A-Za-z0-9]{6,32}$' },
      { key: 'services', label: 'Allowed payment methods', placeholder: 'ideal,bancontactmrcash,visa,mastercard', pattern: '^[a-z0-9_,]+$', optional: true, help: 'Comma-separated Buckaroo service codes; leave empty to offer every method on your account' }
    ],
    secretLabel: 'Secret key',
    secretHelp: 'Buckaroo Plaza → My Buckaroo → Websites → your website → Secret key (and the website key on the same page).',
    testNote: 'Test mode calls testcheckout.buckaroo.nl; the website must be enabled for test transactions in Plaza.'
  },
  {
    code: 'klarna', name: 'Klarna', where: 'Europe, US, Australia',
    fields: [
      { key: 'username', label: 'API username (UID)', placeholder: 'PK12345_abcdef123456', pattern: '^[A-Za-z0-9_-]+$' },
      { key: 'region', label: 'Region', options: [{ value: 'eu', label: 'Europe' }, { value: 'na', label: 'North America' }, { value: 'oc', label: 'Oceania' }] },
      { key: 'country', label: 'Purchase country', placeholder: 'SE', pattern: '^[A-Za-z]{2}$', help: 'Two-letter country your Klarna account sells in; must match the currency' },
      { key: 'locale', label: 'Locale', placeholder: 'en-SE', pattern: '^[a-z]{2}-[A-Z]{2}$', optional: true }
    ],
    secretLabel: 'API password',
    secretHelp: 'Klarna Merchant Portal → Settings → Klarna API keys → generate a key: the username (UID) and password are shown once.',
    testNote: 'Test mode uses the Klarna playground (api.playground.klarna.com and regional variants), which needs playground API keys.'
  },
  {
    code: 'helcim', name: 'Helcim', where: 'Canada, United States',
    fields: [
      { key: 'subdomain', label: 'Helcim subdomain', placeholder: 'my-business', pattern: '^[a-z0-9-]+$', help: 'The part before .myhelcim.com (Invoices → any invoice → Actions → View online)' }
    ],
    secretLabel: 'API token',
    secretHelp: 'Helcim → All Tools → Integrations → API Access Configuration → new API access with invoice read/write permissions.',
    testNote: 'Helcim has no sandbox host: ask Helcim for a developer test account and put its API token here. CAD and USD only; customers pay on the Helcim online invoice.'
  },
  {
    code: 'afterpay', name: 'Afterpay / Clearpay', where: 'Australia, New Zealand, US, Canada, UK',
    fields: [
      { key: 'merchant_id', label: 'Merchant id', placeholder: '100101382', pattern: '^\\d+$' }
    ],
    secretLabel: 'Secret key',
    secretHelp: 'Afterpay / Clearpay merchant portal → Account → API credentials (merchant id and secret key).',
    testNote: 'Test mode uses global-api-sandbox.afterpay.com with sandbox merchant credentials from Afterpay.'
  }
];
