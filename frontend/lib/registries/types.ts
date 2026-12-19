// A new company as a registry lists it: plain public facts, no AI involved.
export type Candidate = {
  source: string;           // the RegistrySource code that found it
  external_id: string;
  company: string;
  country: string;          // ISO 3166 alpha-2
  registered_on: string;    // YYYY-MM-DD
  website: string;          // '' when the registry has none
  registry_url: string;
  industry_code: string;    // 'NACE 56.101', 'SIC 47110', or '' when the registry gives none
  facts: string;            // one line of registry facts for the model and the evidence
};

export type FetchArgs = {
  countries: string[];      // the run's countries (ISO codes) that this source covers
  since: string;            // YYYY-MM-DD
  max: number;              // most companies to return
  key?: string;             // the source's key, when it needs one
};

// One public company register. To add a country: write a file in ./sources and list it in ./index.ts.
export type RegistrySource = {
  code: string;             // stable id, also Candidate.source
  name: string;             // shown to people, e.g. 'Finland register'
  countries: string[] | 'all';
  keyEnv?: string;          // env var holding a key; the source is skipped (with a note) when unset
  listsWebsites: boolean;   // gives websites, so each company costs about a tenth as much to check
  industryCodes: string;    // what industry code it gives ('NACE', 'UK SIC', 'none')
  fetch: (args: FetchArgs) => Promise<Candidate[]>;
};
