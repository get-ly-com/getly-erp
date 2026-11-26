import type { GatewaySpec } from '@/lib/gatewaySpecs/types';

// Asia gateways (adapters in lib/payExtra/asia.ts). Client safe: plain data only.
export const SPECS: GatewaySpec[] = [
  {
    code: 'cashfree', name: 'Cashfree', where: 'India',
    fields: [{ key: 'app_id', label: 'App ID (x-client-id)', placeholder: 'TEST10123456789abcdef', help: 'Cashfree dashboard → Developers → API Keys' }],
    secretLabel: 'Secret key',
    secretHelp: 'Cashfree dashboard → Developers → API Keys (Payment Gateway). Use the test keys in test mode.',
    testNote: 'Test mode uses sandbox.cashfree.com with your sandbox App ID and secret. The customer’s mobile number is required.'
  },
  {
    code: 'instamojo', name: 'Instamojo', where: 'India',
    fields: [{ key: 'client_id', label: 'Client ID', help: 'Instamojo dashboard → API & Plugins → Generate credentials' }],
    secretLabel: 'Client secret',
    secretHelp: 'Instamojo dashboard → API & Plugins (shown with the client ID).',
    testNote: 'Test mode uses test.instamojo.com and needs a separate test account’s client ID and secret. INR only, minimum ₹9.'
  },
  {
    code: 'phonepe', name: 'PhonePe', where: 'India',
    fields: [
      { key: 'client_id', label: 'Client ID', help: 'PhonePe Business dashboard → Developer Settings' },
      { key: 'client_version', label: 'Client version', placeholder: '1', pattern: '^\\d+$', help: 'Shown next to the client ID' }
    ],
    secretLabel: 'Client secret',
    secretHelp: 'PhonePe Business dashboard → Developer Settings (Standard Checkout v2 credentials).',
    testNote: 'Test mode uses PhonePe’s UAT sandbox (api-preprod.phonepe.com) with your sandbox client ID, version and secret. INR only.'
  },
  {
    code: 'opn', name: 'Opn Payments (Omise)', where: 'Thailand, Japan, Singapore, Malaysia',
    fields: [],
    secretLabel: 'Secret key',
    secretHelp: 'Opn dashboard → Keys. Paste the secret key (skey_…), not the public key.',
    keyPrefix: { test: '^skey_test_', live: '^skey_(?!test_)' },
    testNote: 'Opn has one API host; test mode just uses your test secret key (skey_test_…). Customers pay on an Opn payment link page.'
  },
  {
    code: 'dragonpay', name: 'Dragonpay', where: 'Philippines',
    fields: [
      { key: 'merchant_id', label: 'Merchant ID', help: 'Given by Dragonpay when your account is set up' },
      { key: 'email', label: 'Fallback email', placeholder: 'payments@yourcompany.com', pattern: '^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$', help: 'Dragonpay requires an email; used when the customer has none', optional: true }
    ],
    secretLabel: 'Collection API key',
    secretHelp: 'Dragonpay merchant dashboard, or ask Dragonpay support for your Payment Switch API key (password).',
    testNote: 'Test mode uses test.dragonpay.ph with your test merchant ID and key. The return page is the one registered with Dragonpay; Get-ly checks the status itself. PHP or USD.'
  },
  {
    code: 'maya', name: 'Maya', where: 'Philippines',
    fields: [{ key: 'public_key', label: 'Public key', placeholder: 'pk-…', pattern: '^pk-', help: 'Maya Business Manager → Developers → API keys' }],
    secretLabel: 'Secret key',
    secretHelp: 'Maya Business Manager → Developers → API keys (sk-…). Used only to check payment status.',
    keyPrefix: { test: '^sk-', live: '^sk-' },
    testNote: 'Test mode uses pg-sandbox.paymaya.com with your sandbox public and secret keys.'
  },
  {
    code: 'linepay', name: 'LINE Pay', where: 'Taiwan, Thailand',
    fields: [{ key: 'channel_id', label: 'Channel ID', pattern: '^\\d+$', help: 'LINE Pay Merchant Center → Manage Payment Integration → Manage Link Key' }],
    secretLabel: 'Channel secret key',
    secretHelp: 'LINE Pay Merchant Center → Manage Payment Integration → Manage Link Key.',
    testNote: 'Test mode uses sandbox-api-pay.line.me with a sandbox channel from the LINE Pay developers site. TWD, THB or USD. Get-ly confirms the payment once the customer approves it.'
  },
  {
    code: 'zalopay', name: 'ZaloPay', where: 'Vietnam',
    fields: [{ key: 'app_id', label: 'App ID', pattern: '^\\d+$', help: 'ZaloPay Merchant portal → Integration info' }],
    secretLabel: 'Key1',
    secretHelp: 'ZaloPay Merchant portal → Integration info. Paste Key1 (the request signing key), not Key2.',
    testNote: 'Test mode uses sb-openapi.zalopay.vn with ZaloPay’s sandbox app ID and Key1. VND only.'
  },
  {
    code: 'safepay', name: 'Safepay', where: 'Pakistan',
    fields: [{ key: 'api_key', label: 'API key', placeholder: 'sec_…', pattern: '^sec_', help: 'Safepay dashboard → Developers → API keys' }],
    secretLabel: 'Secret key',
    secretHelp: 'Safepay dashboard → Developers → API keys (the long secret key, not the sec_ API key).',
    testNote: 'Test mode uses sandbox.api.getsafepay.com with keys from your Safepay sandbox account. PKR or USD.'
  },
  {
    code: 'khalti', name: 'Khalti', where: 'Nepal',
    fields: [],
    secretLabel: 'Live secret key',
    secretHelp: 'Khalti merchant dashboard → Keys (admin.khalti.com). For test mode use the key from test-admin.khalti.com.',
    testNote: 'Test mode uses dev.khalti.com with a key from test-admin.khalti.com. NPR only, minimum Rs 10.'
  },
  {
    code: 'doku', name: 'DOKU', where: 'Indonesia',
    fields: [{ key: 'client_id', label: 'Client ID', placeholder: 'BRN-…', help: 'DOKU Back Office → Integration → API Keys' }],
    secretLabel: 'Secret key',
    secretHelp: 'DOKU Back Office → Integration → API Keys (Active Secret Key).',
    testNote: 'Test mode uses api-sandbox.doku.com with your sandbox Client ID and secret key. IDR only.'
  },
  {
    code: 'duitku', name: 'Duitku', where: 'Indonesia',
    fields: [
      { key: 'merchant_code', label: 'Merchant code', placeholder: 'D1234', help: 'Duitku dashboard → My Project' },
      { key: 'email', label: 'Fallback email', placeholder: 'payments@yourcompany.com', pattern: '^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$', help: 'Duitku requires an email; used when the customer has none', optional: true }
    ],
    secretLabel: 'API key',
    secretHelp: 'Duitku dashboard → My Project → API key (merchant key).',
    testNote: 'Test mode uses Duitku’s sandbox with a sandbox project’s merchant code and API key. IDR only, minimum Rp 10,000.'
  }
];
