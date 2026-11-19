// The list of Discovery data sources. Safe for the browser: no keys, no network calls.
// The server adapters in ./adapters.ts implement each code. `verified: false` means the exact
// endpoint or response shape has not been checked against a live call or current docs yet.

export type SourceGroup = 'registries' | 'maps' | 'signals' | 'enrichment';
export type SourceCode =
  | 'companies_house' | 'opencorporates' | 'sec_edgar' | 'eu_vies'
  | 'google_places' | 'osm_overpass'
  | 'news_rss' | 'job_boards'
  | 'apollo' | 'snov' | 'dropcontact';

export type SourceField = { name: string; label: string; placeholder?: string; multiline?: boolean; help?: string };

export type SourceDef = {
  code: SourceCode;
  group: SourceGroup;
  name: string;
  finds: string;
  cost: 'free' | 'free_key' | 'your_key';
  costNote: string;
  needsKey: boolean;
  keyLabel?: string;
  keyHelp?: string;
  keyUrl?: string;
  docsUrl: string;
  verified: boolean;
  verifyNote?: string;
  fields: SourceField[]; // what one run asks for; saved values become the defaults
  settings?: SourceField[]; // saved only, never asked per run
  defaultCap: number;
};

export const GROUPS: { id: SourceGroup; title: string; line: string }[] = [
  { id: 'registries', title: 'Official registries', line: 'Company records straight from government registers.' },
  { id: 'maps', title: 'Maps and directories', line: 'Local businesses of a given type in a given place.' },
  { id: 'signals', title: 'Buying signals', line: 'News and hiring that suggest a company may need you now.' },
  { id: 'enrichment', title: 'Contact enrichment', line: 'People and work emails at a company you already know.' }
];

export const SOURCES: SourceDef[] = [
  {
    code: 'companies_house', group: 'registries', name: 'UK Companies House',
    finds: 'UK companies by name, or every active company incorporated in the last few months, with number, incorporation date and registered address.',
    cost: 'free_key', costNote: 'Free, with your own free API key', needsKey: true, keyLabel: 'Companies House API key',
    keyHelp: 'Register an application at the Companies House developer hub and create a REST key.',
    keyUrl: 'https://developer.company-information.service.gov.uk/', docsUrl: 'https://developer-specs.company-information.service.gov.uk/',
    verified: true, defaultCap: 100,
    fields: [
      { name: 'query', label: 'Company name or keyword (leave empty for new companies)', placeholder: 'bakery' },
      { name: 'months', label: 'New companies: opened in the last … months', placeholder: '7' },
      { name: 'sic_codes', label: 'New companies: industry (SIC) codes, optional', placeholder: '46900 41201 49410 56101 69201',
        help: 'Leave empty for every industry. For example 46900 wholesale, 41201 construction, 49410 road freight, 56101 restaurants, 69201 accounting.' },
      { name: 'location', label: 'New companies: town or postcode area, optional', placeholder: 'Manchester' }
    ]
  },
  {
    code: 'opencorporates', group: 'registries', name: 'OpenCorporates',
    finds: 'Companies from over 140 registers worldwide, with jurisdiction, number and status.',
    cost: 'your_key', costNote: 'Your key. Free for some uses, paid plans otherwise', needsKey: true, keyLabel: 'OpenCorporates API token',
    keyUrl: 'https://opencorporates.com/api_accounts/new', docsUrl: 'https://api.opencorporates.com/documentation/API-Reference',
    verified: true, defaultCap: 50,
    fields: [
      { name: 'query', label: 'Company name or keyword', placeholder: 'solar' },
      { name: 'jurisdiction', label: 'Jurisdiction code (optional)', placeholder: 'gb, us_de, ae_az' }
    ]
  },
  {
    code: 'sec_edgar', group: 'registries', name: 'SEC EDGAR (US)',
    finds: 'US companies that file with the SEC, with their CIK, tickers, industry and business address.',
    cost: 'free', costNote: 'Free, no key', needsKey: false, docsUrl: 'https://www.sec.gov/search-filings/edgar-application-programming-interfaces',
    verified: true, verifyNote: 'Company search uses EDGAR’s full-text company lookup; response shape checked with a live call.', defaultCap: 100,
    fields: [{ name: 'query', label: 'Company name', placeholder: 'acme' }],
    settings: [{ name: 'contact_email', label: 'Contact email for SEC', placeholder: 'you@yourcompany.com', help: 'SEC asks every caller to give a contact email. Leave empty to use yours.' }]
  },
  {
    code: 'eu_vies', group: 'registries', name: 'EU VAT check (VIES)',
    finds: 'Whether an EU VAT number is valid, and the registered name and address behind it.',
    cost: 'free', costNote: 'Free, no key', needsKey: false, docsUrl: 'https://ec.europa.eu/taxation_customs/vies/',
    verified: true, defaultCap: 100,
    fields: [{ name: 'vat', label: 'VAT number with country prefix', placeholder: 'IE6388047V' }]
  },
  {
    code: 'google_places', group: 'maps', name: 'Google Places',
    finds: 'Businesses that match a search like “dentists in Leeds”, with address, website, phone and map link.',
    cost: 'your_key', costNote: 'Your Google Cloud key, pay per search', needsKey: true, keyLabel: 'Google Maps Platform API key',
    keyHelp: 'Enable “Places API (New)” in Google Cloud and create a key restricted to it.',
    keyUrl: 'https://console.cloud.google.com/google/maps-apis/credentials', docsUrl: 'https://developers.google.com/maps/documentation/places/web-service/text-search',
    verified: true, defaultCap: 20,
    fields: [{ name: 'query', label: 'What and where', placeholder: 'accountants in Manchester' }]
  },
  {
    code: 'osm_overpass', group: 'maps', name: 'OpenStreetMap',
    finds: 'Named businesses of a type (cafe, dentist, hotel…) around a town or city, with any address and website mapped.',
    cost: 'free', costNote: 'Free, no key. Shared service, so keep it light', needsKey: false, docsUrl: 'https://wiki.openstreetmap.org/wiki/Overpass_API',
    verified: true, verifyNote: 'Place lookup through Nominatim (1 request a second), then one Overpass query. Both checked with live calls.', defaultCap: 20,
    fields: [
      { name: 'tag', label: 'Type of business (OpenStreetMap tag)', placeholder: 'amenity=dentist', help: 'For example amenity=cafe, shop=bakery, office=accountant, tourism=hotel.' },
      { name: 'city', label: 'Town or city', placeholder: 'Bath, UK' },
      { name: 'radius_km', label: 'Distance from the centre (km)', placeholder: '3' }
    ]
  },
  {
    code: 'news_rss', group: 'signals', name: 'News search feeds',
    finds: 'Recent news that mentions your search, like “raises Series A” or “opens new office”, from Google News or any RSS/Atom feed.',
    cost: 'free', costNote: 'Free, no key', needsKey: false, docsUrl: 'https://news.google.com/',
    verified: true, verifyNote: 'Google News RSS search checked with a live call.', defaultCap: 50,
    fields: [
      { name: 'query', label: 'News search', placeholder: '"raises Series A" fintech' },
      { name: 'feed_url', label: 'Or a feed address (optional)', placeholder: 'https://example.com/news.rss' },
      { name: 'region', label: 'Country (two letters)', placeholder: 'GB' }
    ]
  },
  {
    code: 'job_boards', group: 'signals', name: 'Company job boards',
    finds: 'Open roles on a company’s public Greenhouse, Lever or Ashby board. Hiring is a strong sign of growth and budget.',
    cost: 'free', costNote: 'Free, no key', needsKey: false, docsUrl: 'https://developers.greenhouse.io/job-board.html',
    verified: true, verifyNote: 'Greenhouse, Lever and Ashby public board APIs checked with live calls.', defaultCap: 100,
    fields: [{
      name: 'boards', label: 'Boards to watch, one per line', multiline: true, placeholder: 'greenhouse:stripe stripe.com\nlever:acme acme.com\nashby:ramp ramp.com',
      help: 'Write provider:board-name, then the company website. The board name is in the careers page address.'
    }]
  },
  {
    code: 'apollo', group: 'enrichment', name: 'Apollo.io',
    finds: 'People at a company website, with job title and work email where Apollo has one.',
    cost: 'your_key', costNote: 'Your key, uses your Apollo credits', needsKey: true, keyLabel: 'Apollo API key',
    keyUrl: 'https://app.apollo.io/#/settings/integrations/api', docsUrl: 'https://docs.apollo.io/reference/people-api-search',
    verified: false, verifyNote: 'Not checked against a live account. Apollo may hide emails in search results on some plans.', defaultCap: 20,
    fields: [{ name: 'domain', label: 'Company website', placeholder: 'acme.com' }]
  },
  {
    code: 'snov', group: 'enrichment', name: 'Snov.io',
    finds: 'Work emails found at a company website, with names and job titles.',
    cost: 'your_key', costNote: 'Your key, uses your Snov.io credits', needsKey: true, keyLabel: 'Client ID and secret, as id:secret',
    keyHelp: 'Copy the API user ID and secret from Snov.io and paste them joined by a colon.',
    keyUrl: 'https://app.snov.io/account/api', docsUrl: 'https://snov.io/api',
    verified: false, verifyNote: 'Not checked against a live account. Snov.io is moving domain search to a newer two-step API.', defaultCap: 20,
    fields: [{ name: 'domain', label: 'Company website', placeholder: 'acme.com' }]
  },
  {
    code: 'dropcontact', group: 'enrichment', name: 'Dropcontact',
    finds: 'The verified work email of one named person at a company. GDPR-friendly, no stored database.',
    cost: 'your_key', costNote: 'Your key, uses your Dropcontact credits', needsKey: true, keyLabel: 'Dropcontact API key',
    keyUrl: 'https://app.dropcontact.com/', docsUrl: 'https://developer.dropcontact.com/',
    verified: false, verifyNote: 'Not checked against a live account. Results arrive after a short wait.', defaultCap: 20,
    fields: [
      { name: 'first_name', label: 'First name', placeholder: 'Jane' },
      { name: 'last_name', label: 'Last name', placeholder: 'Doe' },
      { name: 'domain', label: 'Company website', placeholder: 'acme.com' }
    ]
  }
];

export const sourceByCode = (code: string) => SOURCES.find((s) => s.code === code);
