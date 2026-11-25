'use client';

import React, { useEffect, useState } from 'react';
import styles from '@/styles/storeChrome.module.css';

interface CookieConsent {
  ga: boolean;
  gtm: boolean;
  meta: boolean;
  tiktok: boolean;
}

interface StoredConsent extends CookieConsent {
  timestamp: number;
}

export function CookieConsent() {
  const [showBanner, setShowBanner] = useState(false);
  const [showCustomize, setShowCustomize] = useState(false);
  const [consent, setConsent] = useState<CookieConsent>({
    ga: false,
    gtm: false,
    meta: false,
    tiktok: false,
  });
  const [sessionId] = useState(() => `session_${Date.now()}_${Math.random().toString(36).substr(2, 9)}`);

  // Load consent from localStorage on mount
  useEffect(() => {
    const checkConsent = () => {
      const storedConsent = localStorage.getItem('cookie_consent');

      if (!storedConsent) {
        setShowBanner(true);
        return;
      }

      try {
        const parsed: StoredConsent = JSON.parse(storedConsent);
        // Check if consent has expired (1 year = 31536000000 ms)
        const oneYearInMs = 31536000000;
        const isExpired = Date.now() - parsed.timestamp > oneYearInMs;

        if (isExpired) {
          localStorage.removeItem('cookie_consent');
          setShowBanner(true);
        } else {
          setConsent(parsed);
          loadTagsBasedOnConsent(parsed);
        }
      } catch (error) {
        console.error('Error parsing stored consent:', error);
        localStorage.removeItem('cookie_consent');
        setShowBanner(true);
      }
    };

    checkConsent();
  }, []);

  // Load tags based on consent
  const loadTagsBasedOnConsent = (consentState: CookieConsent) => {
    if (consentState.ga) loadGA4();
    if (consentState.gtm) loadGTM();
    if (consentState.meta) loadMetaPixel();
    if (consentState.tiktok) loadTikTokPixel();
  };

  // GA4 loader
  const loadGA4 = () => {
    if (window.gtag) return; // Already loaded

    const script1 = document.createElement('script');
    script1.async = true;
    script1.src = 'https://www.googletagmanager.com/gtag/js?id=G-XXXXXXXXXX';
    document.head.appendChild(script1);

    window.dataLayer = window.dataLayer || [];
    (window as any).gtag = function () {
      window.dataLayer.push(arguments);
    };
    (window as any).gtag('js', new Date());
    (window as any).gtag('config', 'G-XXXXXXXXXX');
  };

  // GTM loader
  const loadGTM = () => {
    if (document.querySelector('script[src*="googletagmanager.com/gtm.js"]')) return;

    const script = document.createElement('script');
    script.async = true;
    script.src = 'https://www.googletagmanager.com/gtm.js?id=GTM-XXXXXXXXX';
    document.head.appendChild(script);

    const noscript = document.createElement('noscript');
    noscript.innerHTML = `<iframe src="https://www.googletagmanager.com/ns.html?id=GTM-XXXXXXXXX" height="0" width="0" style="display:none;visibility:hidden"></iframe>`;
    document.body.insertBefore(noscript, document.body.firstChild);
  };

  // Meta Pixel loader
  const loadMetaPixel = () => {
    if ((window as any).fbq) return; // Already loaded

    (window as any).fbq = function () {
      (window as any).fbq.callMethod ? (window as any).fbq.callMethod.apply((window as any).fbq, arguments) : (window as any).fbq.queue.push(arguments);
    };
    (window as any).fbq.push = (window as any).fbq;
    (window as any).fbq.loaded = !0;
    (window as any).fbq.version = '2.0';
    (window as any).fbq.queue = [];

    const script = document.createElement('script');
    script.async = true;
    script.src = 'https://connect.facebook.net/en_US/fbevents.js';
    document.head.appendChild(script);

    (window as any).fbq('init', 'XXXXXXXXXXXXXXXXX');
    (window as any).fbq('track', 'PageView');
  };

  // TikTok Pixel loader
  const loadTikTokPixel = () => {
    if ((window as any).ttq) return; // Already loaded

    (window as any).ttq = (window as any).ttq || [];
    (window as any).ttq.track('PageView');

    const script = document.createElement('script');
    script.async = true;
    script.src = 'https://analytics.tiktok.com/i18n/pixel/config/XXXXXXXXXXXXXXXXX.js';
    document.head.appendChild(script);
  };

  // Save consent to database and localStorage
  const saveConsent = async (consentState: CookieConsent) => {
    // Save to localStorage
    const storedConsent: StoredConsent = {
      ...consentState,
      timestamp: Date.now(),
    };
    localStorage.setItem('cookie_consent', JSON.stringify(storedConsent));

    // Try to save to database
    try {
      const response = await fetch('/api/consent', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          session_id: sessionId,
          ...consentState,
          ip_address: 'client',
          user_agent: navigator.userAgent,
        }),
      });

      if (!response.ok) {
        console.error('Failed to save consent to database:', response.statusText);
      }
    } catch (error) {
      console.error('Error saving consent to database:', error);
      // Continue even if database save fails - localStorage is enough
    }

    setConsent(consentState);
    loadTagsBasedOnConsent(consentState);
    setShowBanner(false);
  };

  const handleAcceptAll = () => {
    const allConsent: CookieConsent = {
      ga: true,
      gtm: true,
      meta: true,
      tiktok: true,
    };
    saveConsent(allConsent);
  };

  const handleRejectAll = () => {
    const noConsent: CookieConsent = {
      ga: false,
      gtm: false,
      meta: false,
      tiktok: false,
    };
    saveConsent(noConsent);
  };

  const handleCustomize = (updatedConsent: CookieConsent) => {
    saveConsent(updatedConsent);
    setShowCustomize(false);
  };

  if (!showBanner) return null;

  return (
    <>
      {/* Banner */}
      <div className={styles.bannerContainer}>
        <div className={styles.bannerContent}>
          <p className={styles.message}>
            We use <strong>analytics to improve your experience</strong>. By clicking Accept, you consent to GA4, Google Tag Manager, Meta Pixel and TikTok Pixel.
          </p>
          <div className={styles.buttonsContainer}>
            <button
              className={`${styles.button} ${styles.rejectBtn}`}
              onClick={handleRejectAll}
              aria-label="Reject all cookies"
            >
              Reject All
            </button>
            <button
              className={`${styles.button} ${styles.customizeBtn}`}
              onClick={() => setShowCustomize(true)}
              aria-label="Customize cookie preferences"
            >
              Customize
            </button>
            <button
              className={`${styles.button} ${styles.acceptBtn}`}
              onClick={handleAcceptAll}
              aria-label="Accept all cookies"
            >
              Accept All
            </button>
          </div>
        </div>
      </div>

      {/* Customize Modal */}
      {showCustomize && (
        <CustomizeModal
          consent={consent}
          onSave={handleCustomize}
          onCancel={() => setShowCustomize(false)}
        />
      )}
    </>
  );
}

interface CustomizeModalProps {
  consent: CookieConsent;
  onSave: (consent: CookieConsent) => void;
  onCancel: () => void;
}

function CustomizeModal({ consent, onSave, onCancel }: CustomizeModalProps) {
  const [localConsent, setLocalConsent] = useState(consent);

  const toggleConsent = (key: keyof CookieConsent) => {
    setLocalConsent((prev) => ({
      ...prev,
      [key]: !prev[key],
    }));
  };

  const consentOptions: Array<{
    key: keyof CookieConsent;
    label: string;
    description: string;
  }> = [
    {
      key: 'ga',
      label: 'Google Analytics 4 (GA4)',
      description: 'Tracks page views, user behavior, and site performance',
    },
    {
      key: 'gtm',
      label: 'Google Tag Manager (GTM)',
      description: 'Manages tracking tags and marketing data',
    },
    {
      key: 'meta',
      label: 'Meta Pixel',
      description: 'Tracks conversions and user interactions for Facebook ads',
    },
    {
      key: 'tiktok',
      label: 'TikTok Pixel',
      description: 'Tracks user behavior for TikTok advertising',
    },
  ];

  return (
    <div className={styles.modalOverlay} onClick={onCancel}>
      <div className={styles.modalContent} onClick={(e) => e.stopPropagation()}>
        <h2 className={styles.modalTitle}>Customize Cookie Preferences</h2>

        <div className={styles.togglesContainer}>
          {consentOptions.map(({ key, label, description }) => (
            <div key={key} className={styles.toggleItem}>
              <label className={styles.toggleLabel}>
                <span className={styles.toggleName}>{label}</span>
                <span className={styles.toggleDescription}>{description}</span>
              </label>
              <input
                type="checkbox"
                className={styles.checkbox}
                checked={localConsent[key]}
                onChange={() => toggleConsent(key)}
                aria-label={`${label} cookie consent`}
              />
            </div>
          ))}
        </div>

        <div className={styles.modalButtons}>
          <button
            className={`${styles.modalButton} ${styles.modalCancelBtn}`}
            onClick={onCancel}
            aria-label="Cancel customization"
          >
            Cancel
          </button>
          <button
            className={`${styles.modalButton} ${styles.modalSaveBtn}`}
            onClick={() => onSave(localConsent)}
            aria-label="Save customized preferences"
          >
            Save Preferences
          </button>
        </div>
      </div>
    </div>
  );
}

// Extend Window interface for gtag
declare global {
  interface Window {
    dataLayer?: any[];
    gtag?: any;
  }
}
