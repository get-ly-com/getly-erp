import type { GatewaySpec } from '@/lib/gatewaySpecs/types';

// Shop settings form entries for the gateways in lib/payExtra/extra3.ts (client safe).
export const SPECS: GatewaySpec[] = [
  {
    code: 'peach', name: 'Peach Payments', where: 'South Africa, Kenya, Mauritius',
    fields: [
      { key: 'client_id', label: 'Client ID', help: 'Peach Dashboard → Checkout → API credentials' },
      { key: 'merchant_id', label: 'Merchant ID', help: 'Peach Dashboard → Checkout → API credentials' },
      { key: 'entity_id', label: 'Entity ID (channel)', placeholder: '8ac7a4ca94809723019482814def011f', pattern: '^[A-Za-z0-9]{1,32}$', help: 'The Checkout entity / channel ID from the Peach Dashboard' }
    ],
    secretLabel: 'Client secret',
    secretHelp: 'Peach Dashboard → Checkout → API credentials: the client secret. Also add this app’s domain under Dashboard → Checkout → Allowlisted domains, or Peach will refuse the checkout.',
    testNote: 'Test mode uses the Peach sandbox (sandbox-dashboard / testsecure.peachpayments.com) with your sandbox credentials. Takes ZAR, USD, KES, MUR, GBP or EUR.'
  },
  {
    code: 'opay', name: 'OPay', where: 'Nigeria, Egypt',
    fields: [
      { key: 'country', label: 'Account country', options: [
        { value: 'NG', label: 'Nigeria (NGN)' },
        { value: 'EG', label: 'Egypt (EGP)' }
      ] },
      { key: 'merchant_id', label: 'Merchant ID', pattern: '^\\d+$', placeholder: '256612345678901' },
      { key: 'public_key', label: 'Public key', help: 'Used to open the OPay cashier page; it is not the secret key.' }
    ],
    secretLabel: 'Secret key',
    secretHelp: 'OPay merchant dashboard → API keys: the secret (private) key. The public key and merchant ID go in the fields above.',
    testNote: 'Test mode uses OPay’s sandbox API with your sandbox merchant ID and keys; live uses the live API. Nigeria takes NGN, Egypt takes EGP.'
  },
  {
    code: 'ozow', name: 'Ozow', where: 'South Africa',
    fields: [
      { key: 'site_code', label: 'Site code', help: 'Ozow Dashboard (dash.ozow.com) → Site' },
      { key: 'client_id', label: 'Client ID', help: 'Ozow Dashboard → One API Clients' }
    ],
    secretLabel: 'Client secret',
    secretHelp: 'Ozow Dashboard (dash.ozow.com) → One API Clients: the client secret for the client ID above.',
    testNote: 'Test mode uses Ozow’s staging One API (stagingone.ozow.com) with staging credentials from your Ozow account manager. ZAR only.'
  }
];
