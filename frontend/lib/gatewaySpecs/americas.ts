import type { GatewaySpec } from '@/lib/gatewaySpecs/types';

// Shop settings form for the Latin America / Australia / New Zealand gateways (lib/payExtra/americas.ts).
// Client safe: plain data only.
export const SPECS: GatewaySpec[] = [
  {
    code: 'ebanx', name: 'EBANX', where: 'Latin America',
    fields: [
      { key: 'country', label: 'Country', optional: true, help: 'Where your customers pay. Left empty, it follows the shop currency.', options: [
        { value: 'br', label: 'Brazil' }, { value: 'mx', label: 'Mexico' }, { value: 'co', label: 'Colombia' }, { value: 'cl', label: 'Chile' },
        { value: 'pe', label: 'Peru' }, { value: 'ar', label: 'Argentina' }, { value: 'ec', label: 'Ecuador' }, { value: 'bo', label: 'Bolivia' },
        { value: 'uy', label: 'Uruguay' }, { value: 'py', label: 'Paraguay' }, { value: 'gt', label: 'Guatemala' }, { value: 'cr', label: 'Costa Rica' },
        { value: 'do', label: 'Dominican Republic' }, { value: 'pa', label: 'Panama' }, { value: 'sv', label: 'El Salvador' }
      ] },
      { key: 'payment_type_code', label: 'Payment methods', optional: true, placeholder: '_all', pattern: '^[a-z_,]+$', help: '_all shows every method enabled on your EBANX account' }
    ],
    secretLabel: 'Integration key',
    secretHelp: 'EBANX Dashboard → Integration → Integration key (use the sandbox key in test mode).',
    testNote: 'Test mode uses sandbox.ebanxpay.com with your sandbox integration key; live uses api.ebanxpay.com.'
  },
  {
    code: 'conekta', name: 'Conekta', where: 'Mexico',
    fields: [
      { key: 'methods', label: 'Payment methods', optional: true, options: [
        { value: 'card,cash,bank_transfer', label: 'Card, cash (OXXO) and SPEI transfer' },
        { value: 'card', label: 'Card only' },
        { value: 'card,bank_transfer', label: 'Card and SPEI transfer' },
        { value: 'cash,bank_transfer', label: 'Cash and SPEI transfer' }
      ] }
    ],
    secretLabel: 'Private API key',
    secretHelp: 'Conekta panel → Developers → API keys → private key (starts with key_). Never the public key.',
    keyPrefix: { test: 'key_', live: 'key_' },
    testNote: 'Conekta decides test or live by the key: paste the test private key to test. Customers need an email and phone.'
  },
  {
    code: 'wompi', name: 'Wompi', where: 'Colombia',
    fields: [],
    secretLabel: 'Private key',
    secretHelp: 'Wompi dashboard → Developers → Keys → private key (prv_test_… or prv_prod_…).',
    keyPrefix: { test: 'prv_test_', live: 'prv_prod_' },
    testNote: 'Test mode uses sandbox.wompi.co with your prv_test_ key. Payments are in COP.'
  },
  {
    code: 'pagseguro', name: 'PagBank (PagSeguro)', where: 'Brazil',
    fields: [],
    secretLabel: 'API token',
    secretHelp: 'PagBank account → Integrações → Gerar token (sandbox token from the PagBank developer portal for test mode).',
    testNote: 'Test mode uses sandbox.api.pagseguro.com with a sandbox token. PagBank may need to enable the Checkout API on your live account before live links work. Payments are in BRL.'
  },
  {
    code: 'asaas', name: 'Asaas', where: 'Brazil',
    fields: [
      { key: 'customer_id', label: 'Asaas customer for these sales', placeholder: 'cus_000005219613', pattern: '^cus_[A-Za-z0-9]+$',
        help: 'Asaas charges need a customer with CPF/CNPJ. Create one in Asaas (e.g. "Consumidor") and paste its id.' },
      { key: 'due_days', label: 'Days until due', optional: true, placeholder: '1', pattern: '^\\d{1,2}$' }
    ],
    secretLabel: 'API key',
    secretHelp: 'Asaas → Integrações → Chave de API (starts with $aact_). Sandbox keys come from sandbox.asaas.com.',
    keyPrefix: { test: '\\$aact_', live: '\\$aact_' },
    testNote: 'Test mode uses api-sandbox.asaas.com with a key from a sandbox.asaas.com account. Payments are in BRL.'
  },
  {
    code: 'pagarme', name: 'Pagar.me', where: 'Brazil',
    fields: [
      { key: 'methods', label: 'Payment methods', optional: true, options: [
        { value: 'credit_card,pix', label: 'Card and Pix' }, { value: 'credit_card', label: 'Card only' }, { value: 'pix', label: 'Pix only' }
      ] }
    ],
    secretLabel: 'Secret key',
    secretHelp: 'Pagar.me dashboard → Configurações → Chaves → secret key (sk_test_… or sk_…).',
    keyPrefix: { test: 'sk_test_', live: 'sk_' },
    testNote: 'Pagar.me decides test or live by the key: use sk_test_ to test. Customers need an email. Payments are in BRL.'
  },
  {
    code: 'transbank', name: 'Webpay Plus (Transbank)', where: 'Chile',
    fields: [
      { key: 'commerce_code', label: 'Commerce code (Código de comercio)', optional: true, placeholder: '5970xxxxxxxx', pattern: '^\\d{12}$',
        help: 'Needed for live. Leave empty in test mode to use Transbank’s public integration store.' }
    ],
    secretLabel: 'Secret key (Llave secreta)',
    secretHelp: 'Sent by Transbank when your store passes validation. In test mode it can be left blank.',
    testNote: 'Test mode uses webpay3gint.transbank.cl with Transbank’s published integration commerce code 597055555532 and key, unless you enter your own. Payments are in CLP.'
  },
  {
    code: 'flow_cl', name: 'Flow', where: 'Chile',
    fields: [
      { key: 'api_key', label: 'API key', placeholder: '1F90971E-8276-4715-97FF-2BLG5030EE3B', help: 'Flow → Mis datos → Integración → API key' }
    ],
    secretLabel: 'Secret key',
    secretHelp: 'Flow → Mis datos → Integración → Secret key. Used only to sign requests on our server.',
    testNote: 'Test mode uses sandbox.flow.cl: create a sandbox account there and use its API key and secret key. Customers need an email. Payments are in CLP.'
  },
  {
    code: 'khipu', name: 'Khipu', where: 'Chile',
    fields: [],
    secretLabel: 'API key',
    secretHelp: 'Khipu → Opciones de la cuenta → Para integrar Khipu a tu sitio web → API key (v3).',
    testNote: 'Khipu has no separate sandbox host: create a developer collection account (cuenta de cobro de desarrollo, DemoBank) and paste its API key to test.'
  },
  {
    code: 'placetopay', name: 'Placetopay', where: 'Colombia, Ecuador',
    fields: [
      { key: 'login', label: 'Login', placeholder: 'e.g. 6dd490faf9cb87a9862245da41170ff2', help: 'Site login sent by Placetopay with your credentials' },
      { key: 'region', label: 'Live environment', optional: true, options: [
        { value: 'co', label: 'Colombia (checkout.placetopay.com)' }, { value: 'ec', label: 'Ecuador (checkout.placetopay.ec)' }
      ] },
      { key: 'locale', label: 'Page language', optional: true, options: [
        { value: 'es_CO', label: 'Spanish (Colombia)' }, { value: 'es_EC', label: 'Spanish (Ecuador)' }, { value: 'en_US', label: 'English' }
      ] }
    ],
    secretLabel: 'Secret key (tranKey)',
    secretHelp: 'The secret key Placetopay sent with your login. Used only to build the request signature on our server.',
    testNote: 'Test mode uses checkout-test.placetopay.com with your test login and secret key.'
  },
  {
    code: 'mobbex', name: 'Mobbex', where: 'Argentina',
    fields: [
      { key: 'default_identification', label: 'Default customer DNI', placeholder: '12123123', pattern: '^\\d{7,11}$',
        help: 'Mobbex asks for a DNI/CUIT on every checkout; this one is sent when the shopper’s is not known.' }
    ],
    secretLabel: 'API key and access token (JSON)',
    secretHelp: 'Paste {"api_key":"…","access_token":"…"} from Mobbex Dev Portal (your app’s API key) and your store’s access token.',
    testNote: 'Test mode marks each checkout as a test (test cards only). Use Mobbex’s test credentials or your own. Payments are in ARS.'
  },
  {
    code: 'windcave', name: 'Windcave', where: 'New Zealand, Australia',
    fields: [
      { key: 'username', label: 'REST API username', placeholder: 'MyCompany_Rest', help: 'Issued by Windcave with your REST API key' }
    ],
    secretLabel: 'REST API key',
    secretHelp: 'From Windcave support / onboarding (separate keys for UAT and production).',
    testNote: 'Test mode uses uat.windcave.com with your UAT REST username and key; live uses sec.windcave.com.'
  },
  {
    code: 'eway', name: 'Eway', where: 'Australia, New Zealand',
    fields: [
      { key: 'api_key', label: 'Rapid API key', help: 'MYeWAY → My Account → API Key' }
    ],
    secretLabel: 'Rapid API password',
    secretHelp: 'MYeWAY → My Account → API Key → API password (set it there). Sandbox has its own key and password.',
    testNote: 'Test mode uses api.sandbox.ewaypayments.com with a sandbox account’s API key and password.'
  }
];
