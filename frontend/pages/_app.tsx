import type { AppProps } from 'next/app';
import { Plus_Jakarta_Sans } from 'next/font/google';
import Head from 'next/head';
import Router, { useRouter } from 'next/router';
import { useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { watchInstallPrompt } from '@/components/InstallAppButton';
import { ConfirmProvider } from '@/components/ConfirmDialog';
import ErrorBoundary from '@/components/ErrorBoundary';
import OwnAddressGuard from '@/components/OwnAddressGuard';
import { ToastProvider } from '@/components/Toast';
import { watchErrors } from '@/lib/errorReport';
import { wantsOfflineCache } from '@/lib/offlineCache';
import { startOfflineSync } from '@/lib/offline';
import { watchSystemTheme } from '@/lib/theme';
import { savedCompanyId } from '@/lib/api';
import { enterPage, onWords, startWords, wordsVersion } from '@/lib/words/live';
import '@/styles/globals.css';
import '@/styles/rtl.css';

// Self-hosted by Next at build time, so no request goes to Google from the browser
const sans = Plus_Jakarta_Sans({ subsets: ['latin', 'latin-ext'], display: 'swap', variable: '--font-sans' });

// Before the first page draws, so it opens in the company's own words
if (typeof window !== 'undefined') {
  watchErrors();
  startWords(savedCompanyId(), window.location.pathname);
  Router.events.on('beforeHistoryChange', (url: string) => enterPage(url));
}

// A thin line at the top while a page takes more than a moment to arrive.
// Fast pages never show it, so moving around feels instant.
function RouteProgress() {
  const router = useRouter();
  const [state, setState] = useState<'idle' | 'loading' | 'done'>('idle');
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);

  useEffect(() => {
    const start = (url: string, { shallow }: { shallow: boolean }) => {
      if (shallow) return;
      clearTimeout(timer.current);
      timer.current = setTimeout(() => setState('loading'), 120);
    };
    const end = () => {
      clearTimeout(timer.current);
      setState((now) => (now === 'loading' ? 'done' : 'idle'));
      timer.current = setTimeout(() => setState('idle'), 260);
    };
    router.events.on('routeChangeStart', start);
    router.events.on('routeChangeComplete', end);
    router.events.on('routeChangeError', end);
    return () => {
      router.events.off('routeChangeStart', start);
      router.events.off('routeChangeComplete', end);
      router.events.off('routeChangeError', end);
    };
  }, []);

  return <div className={`route-progress is-${state}`} aria-hidden="true" />;
}

export default function App({ Component, pageProps, router }: AppProps) {
  // New wording was just published here, or arrived for the first time on this device: draw the page again
  // (drawn again, not started again: anything typed into a form stays)
  useSyncExternalStore(onWords, wordsVersion, () => 0);
  useEffect(() => {
    watchInstallPrompt();
    watchSystemTheme();
    // Clock-ins and field updates made with no signal are sent when the connection is back
    startOfflineSync();
    // Inside the ErpJoy phone app: links, back button, notification taps and file saving
    if ((window as any).Capacitor) import('@/lib/native').then((m) => m.startNativeShell((path) => { Router.push(path); }));
    // Only the live site gets the offline cache; in development it would hide code changes
    if (process.env.NODE_ENV === 'production' && 'serviceWorker' in navigator && wantsOfflineCache(window.location.hostname, window.location.pathname)) {
      navigator.serviceWorker.register('/sw.js', { scope: '/' }).catch(() => {});
    }
  }, []);

  return (
    <>
      <Head>
        <title>ErpJoy</title>
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover" />
      </Head>
      <style jsx global>{`
        :root { --font-sans: ${sans.style.fontFamily}; }
      `}</style>
      <RouteProgress />
      <OwnAddressGuard />
      <ErrorBoundary page={router.asPath}>
        <Component {...pageProps} />
      </ErrorBoundary>
      <ToastProvider />
      <ConfirmProvider />
    </>
  );
}
