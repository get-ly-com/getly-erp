import { useEffect, useState } from 'react';
import translations from './ar/translations.json';

type Language = 'en' | 'ar';

const LANGUAGE_KEY = 'getly:language';

export const useLanguage = () => {
  const [language, setLanguageState] = useState<Language>(() => {
    if (typeof window === 'undefined') return 'en';
    try {
      const saved = localStorage.getItem(LANGUAGE_KEY) as Language | null;
      return saved || 'en';
    } catch {
      return 'en';
    }
  });

  const setLanguage = (lang: Language) => {
    setLanguageState(lang);
    if (typeof window !== 'undefined') {
      try {
        localStorage.setItem(LANGUAGE_KEY, lang);
      } catch { }
    }
  };

  useEffect(() => {
    if (typeof window === 'undefined') return;
    const dir = language === 'ar' ? 'rtl' : 'ltr';
    document.documentElement.dir = dir;
    document.documentElement.lang = language;
    document.body.dir = dir;
    document.body.setAttribute('data-language', language);
    document.body.style.direction = dir;
    document.body.style.textAlign = language === 'ar' ? 'right' : 'left';
  }, [language]);

  const t = (key: string, defaultText: string = key): string => {
    if (language === 'en') {
      return defaultText;
    }

    // Navigate through nested object to find translation
    const keys = key.split('.');
    let value: any = translations;

    for (const k of keys) {
      if (value?.[k]) {
        value = value[k];
      } else {
        return defaultText;
      }
    }

    return typeof value === 'string' ? value : defaultText;
  };

  return {
    language,
    setLanguage,
    t,
    isArabic: language === 'ar',
    isEnglish: language === 'en',
  };
};

export default useLanguage;
