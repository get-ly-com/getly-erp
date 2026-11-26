// What the Shop settings form shows for an extra gateway (client safe: plain data, no server code).
// config fields are saved in commerce.card_connectors.config (not secret); the one secret goes to Vault.
export type SpecField = { key: string; label: string; placeholder?: string; pattern?: string; help?: string; options?: { value: string; label: string }[]; optional?: boolean };
export type GatewaySpec = {
  code: string;                 // adapter code = core.payment_partners.code, lower_snake
  name: string;                 // shown to shoppers ("Pay with <name>")
  where: string;                // countries in the dropdown label, e.g. "Europe" or "Mexico"
  fields: SpecField[];          // non-secret config, e.g. merchant id, store id, region
  secretLabel: string;          // e.g. "Secret key", "API key", "Private key"
  secretHelp?: string;          // where to find it in the gateway's dashboard
  keyPrefix?: { test: string; live: string };   // regex prefixes the secret must start with, if the gateway has them
  testNote?: string;            // how test/sandbox mode works for this gateway
};
