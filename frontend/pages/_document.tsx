import { DocumentProps, Head, Html, Main, NextScript } from 'next/document';
import { THEME_COLOURS, THEME_SCRIPT } from '@/lib/theme';

export default function Document(props: DocumentProps) {
  // kb-mobile: the phone knowledge base (/m/...) installs as its own app with its own start page
  const manifest = props.__NEXT_DATA__?.page?.startsWith('/m/') ? '/kb.webmanifest' : '/manifest.webmanifest';
  return (
    <Html lang="en">
      <Head>
        <link rel="manifest" href={manifest} />
        <link rel="icon" type="image/svg+xml" href="/icons/favicon.svg" />
        <link rel="icon" type="image/png" sizes="32x32" href="/icons/favicon-32.png" />
        <link rel="apple-touch-icon" href="/icons/apple-touch-icon.png" />
        <meta name="theme-color" media="(prefers-color-scheme: light)" content={THEME_COLOURS.light} />
        <meta name="theme-color" media="(prefers-color-scheme: dark)" content={THEME_COLOURS.dark} />
        <meta name="color-scheme" content="light dark" />
        <meta name="mobile-web-app-capable" content="yes" />
        <meta name="apple-mobile-web-app-capable" content="yes" />
        <meta name="apple-mobile-web-app-title" content="ErpJoy" />
        <meta name="apple-mobile-web-app-status-bar-style" content="default" />
        {/* Sets the light or dark theme before anything paints, so there is no flash */}
        <script dangerouslySetInnerHTML={{ __html: THEME_SCRIPT }} />
      </Head>
      <body>
        <Main />
        <NextScript />
      </body>
    </Html>
  );
}
