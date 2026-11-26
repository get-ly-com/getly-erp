import type { GatewaySpec } from '@/lib/gatewaySpecs/types';

// Shop settings form entries for the Middle East and Africa gateways in lib/payExtra/mea.ts (client safe).
export const SPECS: GatewaySpec[] = [
  {
    code: 'myfatoorah', name: 'MyFatoorah', where: 'Kuwait, Saudi Arabia, UAE, Qatar, Bahrain, Oman, Jordan, Egypt',
    fields: [
      { key: 'country', label: 'Account country (live portal)', options: [
        { value: 'kw', label: 'Kuwait, Bahrain, Jordan, Oman (api.myfatoorah.com)' },
        { value: 'sa', label: 'Saudi Arabia (api-sa.myfatoorah.com)' },
        { value: 'ae', label: 'UAE (api-ae.myfatoorah.com)' },
        { value: 'qa', label: 'Qatar (api-qa.myfatoorah.com)' },
        { value: 'eg', label: 'Egypt (api-eg.myfatoorah.com)' }
      ] }
    ],
    secretLabel: 'API token',
    secretHelp: 'MyFatoorah portal → Integration Settings → API Key. Use the token from the portal of the country your account is in.',
    testNote: 'Test mode uses apitest.myfatoorah.com with a demo-account token; live uses your country’s portal.'
  },
  {
    code: 'telr', name: 'Telr', where: 'UAE, Saudi Arabia, Gulf',
    fields: [{ key: 'store_id', label: 'Store ID', placeholder: '12345', pattern: '^\\d+$' }],
    secretLabel: 'Authentication key',
    secretHelp: 'Telr merchant admin → Integrations → Hosted payment page: the store ID and its authentication key.',
    testNote: 'Test mode sends test orders (test = 1) to the same store; no money moves. Use Telr’s test cards.'
  },
  {
    code: 'ngenius', name: 'N-Genius (Network International)', where: 'UAE, Saudi Arabia, Middle East and Africa',
    fields: [
      { key: 'outlet_ref', label: 'Outlet reference', placeholder: '5edab6d7-5946-43f4-b8c7-06b29c272bdd', pattern: '^[A-Za-z0-9-]{8,64}$', help: 'N-Genius portal → Settings → Organisational hierarchy' },
      { key: 'region', label: 'Region (live)', options: [
        { value: 'uae', label: 'UAE (api-gateway.ngenius-payments.com)' },
        { value: 'ksa', label: 'Saudi Arabia (api-gateway.ksa.ngenius-payments.com)' }
      ] },
      { key: 'api_host', label: 'API host (other regions)', placeholder: 'api-gateway.<region>.ngenius-payments.com', pattern: '^api-gateway[a-z0-9.-]*\\.ngenius-payments\\.com$', optional: true, help: 'Only if Network International gave you a different API host. It overrides the region (in test mode too).' },
      { key: 'realm', label: 'Identity realm', placeholder: 'NIARABIA', optional: true, help: 'Leave blank unless Network International told you to send a realm name.' }
    ],
    secretLabel: 'Service account API key',
    secretHelp: 'N-Genius portal → Settings → Integrations → Service accounts → New: copy the API key.',
    testNote: 'Test mode uses api-gateway.sandbox.ngenius-payments.com with a sandbox-portal API key and outlet.'
  },
  {
    code: 'thawani', name: 'Thawani', where: 'Oman',
    fields: [{ key: 'publishable_key', label: 'Publishable key', help: 'Shown to the customer’s browser in the checkout link; it is not secret.' }],
    secretLabel: 'Secret key',
    secretHelp: 'Thawani merchant portal → Developers / API keys: the secret key (the publishable key goes in the field above).',
    testNote: 'Test mode uses uatcheckout.thawani.om with your UAT keys. Takes OMR only.'
  },
  {
    code: 'ziina', name: 'Ziina', where: 'UAE',
    fields: [],
    secretLabel: 'API key',
    secretHelp: 'Ziina business app or dashboard → Developers → API keys, with write_payment_intents access.',
    testNote: 'Test mode creates test payment intents (no money is charged) with your normal key; use Ziina’s test cards.'
  },
  {
    code: 'geidea', name: 'Geidea', where: 'Saudi Arabia, Egypt, UAE',
    fields: [
      { key: 'public_key', label: 'Merchant public key', pattern: '^[0-9a-fA-F-]{36}$', placeholder: 'xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx' },
      { key: 'region', label: 'Region', options: [
        { value: 'sa', label: 'Saudi Arabia' },
        { value: 'eg', label: 'Egypt' },
        { value: 'ae', label: 'UAE' }
      ] }
    ],
    secretLabel: 'API password',
    secretHelp: 'Geidea merchant portal → Payment gateway → Gateway settings: merchant public key and API password.',
    testNote: 'Geidea has no separate sandbox host: test or live follows the keys. Use the test public key and password from the portal for test mode.'
  },
  {
    code: 'yoco', name: 'Yoco', where: 'South Africa',
    fields: [],
    secretLabel: 'Secret key',
    secretHelp: 'Yoco portal → Sales → Payment gateway (or Selling online → Payment gateway): the secret key.',
    keyPrefix: { test: '^sk_test_', live: '^sk_live_' },
    testNote: 'Test mode needs the sk_test_ key; no money moves. ZAR only.'
  },
  {
    code: 'paydunya', name: 'PayDunya', where: "Senegal, Côte d'Ivoire, Benin, Togo, Mali, Burkina Faso",
    fields: [],
    secretLabel: 'API keys (JSON)',
    secretHelp: 'PayDunya → Integrate our APIs → your application. Paste {"master_key":"…","private_key":"…","token":"…"} using the test or live private key and token.',
    testNote: 'Test mode uses PayDunya’s sandbox API (sandbox-api) with the test private key and token.'
  },
  {
    code: 'cinetpay', name: 'CinetPay', where: 'West and Central Africa',
    fields: [{ key: 'lang', label: 'Payment page language', options: [{ value: 'fr', label: 'French' }, { value: 'en', label: 'English' }], optional: true }],
    secretLabel: 'API key and password (JSON)',
    secretHelp: 'CinetPay merchant dashboard → Integration: paste {"api_key":"…","api_password":"…"}. Turn off the IP whitelist for this key.',
    testNote: 'Test mode uses CinetPay’s sandbox (api.cinetpay.net) with sandbox credentials; live uses api.cinetpay.co.'
  },
  {
    code: 'fedapay', name: 'FedaPay', where: "Benin, Togo, Côte d'Ivoire, Senegal, Niger, Guinea",
    fields: [],
    secretLabel: 'Secret key',
    secretHelp: 'FedaPay dashboard → Developers → API keys: the secret key (sandbox or live).',
    keyPrefix: { test: '^sk_sandbox_', live: '^sk_live_' },
    testNote: 'Test mode uses sandbox-api.fedapay.com with the sk_sandbox_ key.'
  },
  {
    code: 'chapa', name: 'Chapa', where: 'Ethiopia',
    fields: [],
    secretLabel: 'Secret key',
    secretHelp: 'Chapa dashboard → Settings → API: the secret key.',
    keyPrefix: { test: '^CHASECK_TEST-', live: '^CHASECK-' },
    testNote: 'Test mode needs the CHASECK_TEST- key; the API host is the same. ETB or USD.'
  },
  {
    code: 'korapay', name: 'Korapay', where: 'Nigeria, Kenya, Ghana',
    fields: [],
    secretLabel: 'Secret key',
    secretHelp: 'Korapay dashboard → Settings → API configuration: the secret key.',
    keyPrefix: { test: '^sk_test_', live: '^sk_live_' },
    testNote: 'Test mode needs the sk_test_ key on the same API host. The customer’s email is required.'
  }
];
