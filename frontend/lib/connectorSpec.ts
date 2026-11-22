// Data-driven connectors. Each outside system is described once (how it signs in, where each kind of
// record lives, how pages are walked, which field is which) and lib/connectorEngine.ts runs it.
// Records come back as import rows, so they go through the same dry run as a file import.
import type { ImportKind } from './connectors';

export type Category = 'erp' | 'accounting' | 'commerce' | 'crm' | 'payments' | 'pos' | 'hr';

// What the company types in on the connector's setup form. Secrets go to Vault, the rest to settings.
export type SettingField = { key: string; label: string; secret?: boolean; placeholder?: string; help?: string; pattern?: string };

export type Auth =
  // Authorization-code sign-in with the company's own app (client ID and secret in settings).
  | { type: 'oauth2'; authorize: string; token: string; scopes?: string; scopeSeparator?: string;
      tokenAuth?: 'basic' | 'body'; extraAuthorize?: Record<string, string>; pkce?: boolean;
      // where the account/organisation id comes from after sign-in, if the API needs one
      accountFrom?: { url: string; path: string; namePath?: string; headers?: Record<string, string> } }
  // A key or token in a header. {secret} is replaced with the stored secret.
  | { type: 'apikey'; header: string; value: string }
  // Username/password or key/secret as HTTP basic auth (settings.username + secret)
  | { type: 'basic'; userField: string }
  // Odoo: JSON-RPC with database, login and API key
  | { type: 'odoo' }
  // SAP Business One Service Layer: POST /Login with CompanyDB, UserName, Password; session cookie after
  | { type: 'sapb1' };

export type Paging =
  | { type: 'none' }
  | { type: 'page'; param: string; sizeParam?: string; size: number; start?: number; listEndWhenFewer?: boolean; hasMorePath?: string }
  | { type: 'offset'; param: string; sizeParam: string; size: number; totalPath?: string }
  | { type: 'cursor'; param: string; nextPath: string; sizeParam?: string; size?: number }
  | { type: 'link'; nextPath: string }            // full next URL in the body (OData @odata.nextLink, HAL links)
  | { type: 'linkHeader' }                        // RFC 5988 Link: <...>; rel="next" (Shopify-style, WooCommerce)
  | { type: 'odataSkip'; size: number };          // $top/$skip

// A value in a record: a dot path ("customer.name", "addresses.0.city"), a list of paths tried in
// order, or a template "{first_name} {last_name}". "=literal" is a fixed value.
export type Pick = string | string[];

export type KindSpec = {
  method?: 'GET' | 'POST';
  path: string;                      // appended to base; {settingKey} and {account} are filled in
  query?: Record<string, string>;    // fixed query params, same placeholders
  body?: any;                        // for POST (SuiteQL, GraphQL, JSON-RPC); same placeholders inside strings
  list: string;                      // dot path to the array in the response ("" = the body is the array)
  paging?: Paging;
  where?: { path: string; op: 'eq' | 'ne' | 'gt' | 'truthy' | 'in'; value?: any }[];  // keep matching records only
  id: Pick;                          // their record id, becomes external_ref "<code>-<id>"
  map: Record<string, Pick>;         // import field -> where it is (fields from lib/connectors FIELDS)
  money?: { divideBy?: number };     // amounts in cents etc.
  // Odoo only
  model?: string; domain?: any[]; fields?: string[];
};

export type ConnectorSpec = {
  code: string;                      // lower_snake, unique, stable (stored on the connection)
  name: string;
  badge: string;                     // 1-3 letters
  category: Category;
  line: string;                      // one plain sentence: what comes in
  docs: string;                      // official API docs URL the spec was checked against
  console: string;                   // where the company creates its app or key
  consoleName: string;
  needs: string;                     // "your own Zoho API console app (client ID and secret)"
  settings: SettingField[];          // what the setup form asks for
  base: string;                      // API base URL; may use {settingKey}, e.g. "https://{subdomain}.example.com/api/v1"
  auth: Auth;
  headers?: Record<string, string>;  // extra headers on every call ({settingKey}/{account} allowed)
  kinds: Partial<Record<ImportKind, KindSpec>>;
  limitations?: string;              // honest note shown on the card
};

// Fill {placeholders} from settings and the connected account id
export const fill = (text: string, vars: Record<string, string>) =>
  text.replace(/\{([a-zA-Z0-9_]+)\}/g, (_, k) => (vars[k] ?? ''));

export function get(obj: any, path: string): any {
  if (!path) return obj;
  return path.split('.').reduce((v, k) => (v == null ? undefined : v[k]), obj);
}

// Read one import field out of a record
export function pick(record: any, how: Pick | undefined): string {
  if (how == null) return '';
  const options = Array.isArray(how) ? how : [how];
  for (const option of options) {
    let value: any;
    if (option.startsWith('=')) value = option.slice(1);
    else if (option.includes('{')) {
      value = option.replace(/\{([^}]+)\}/g, (_, p) => {
        const v = get(record, p);
        return v == null ? '' : String(v);
      }).replace(/\s+/g, ' ').trim().replace(/^[,\s]+|[,\s]+$/g, '');
    } else value = get(record, option);
    if (value != null && value !== '' && !(Array.isArray(value) && !value.length)) {
      // Odoo many2one comes as [id, "Name"]: use the name; other lists: the first entry
      if (Array.isArray(value)) value = value.length === 2 && typeof value[1] === 'string' ? value[1] : value[0];
      if (value === false || value == null || value === '') continue;
      if (typeof value === 'object') continue;
      return String(value);
    }
  }
  return '';
}
