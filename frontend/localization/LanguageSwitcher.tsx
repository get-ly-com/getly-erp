import { useRef, useState } from 'react';
import Icon from '@/components/Icon';
import { useDismiss } from '@/lib/ui';
import { useLanguage } from './useLanguage';

export function LanguageSwitcher() {
  const { language, setLanguage } = useLanguage();
  const [open, setOpen] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  useDismiss(open, box, () => setOpen(false));

  return (
    <div className="popover-wrap" ref={box}>
      <button
        type="button"
        className="icon-button always"
        aria-label={`Language: ${language === 'ar' ? 'العربية' : 'English'}`}
        aria-expanded={open}
        title="Language"
        onClick={() => setOpen(!open)}
      >
        {language === 'ar' ? '🇸🇦' : '🇬🇧'}
      </button>
      {open && (
        <div className="popover menu" role="group" aria-label="Language">
          <button
            type="button"
            className={`menu-item ${language === 'ar' ? 'is-active' : ''}`}
            onClick={() => {
              setLanguage('ar');
              setOpen(false);
            }}
          >
            <span className="menu-label">🇸🇦 العربية</span>
          </button>
          <button
            type="button"
            className={`menu-item ${language === 'en' ? 'is-active' : ''}`}
            onClick={() => {
              setLanguage('en');
              setOpen(false);
            }}
          >
            <span className="menu-label">🇬🇧 English</span>
          </button>
        </div>
      )}
    </div>
  );
}

export default LanguageSwitcher;
