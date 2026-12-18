// Languages a knowledge base page's CONTENT can be translated into (the app interface stays English).
// Keep in step with the check in supabase/migrations/8484_kb_translations.sql.
export type KbLang = { code: string; name: string; rtl: boolean };

export const KB_LANGS: readonly KbLang[] = [
  { code: 'ar', name: 'Arabic', rtl: true },
  { code: 'ur', name: 'Urdu', rtl: true },
  { code: 'fr', name: 'French', rtl: false },
  { code: 'es', name: 'Spanish', rtl: false },
  { code: 'de', name: 'German', rtl: false },
  { code: 'hi', name: 'Hindi', rtl: false },
  { code: 'zh', name: 'Chinese', rtl: false },
  { code: 'pt', name: 'Portuguese', rtl: false },
  { code: 'tr', name: 'Turkish', rtl: false },
  { code: 'ru', name: 'Russian', rtl: false }
];

export const langOf = (code: string): KbLang | undefined => KB_LANGS.find((l) => l.code === code);
