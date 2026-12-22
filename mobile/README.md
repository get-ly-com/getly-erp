# Get-ly phone app (Android and iOS)

A native shell, built with [Capacitor 8](https://capacitorjs.com), around the live Get-ly web app at
https://app.erpjoy.com. It is the same product, not a second app: every screen comes from the website,
so a website deploy updates the phone app too. The shell adds what a browser tab can't do well on a
phone: a home-screen app from the store or an APK, opening with no signal, the camera, the share
sheet for files, native notifications and links that open the right page.

| | |
|---|---|
| App id | `com.getly.app` |
| Name | Get-ly |
| Opens | `https://app.erpjoy.com/dashboard/today` |
| Link scheme | `getly://dashboard/...` (any page), and `https://app.erpjoy.com/dashboard/…`, `/portal/…`, `/pay/…` once the founder publishes the link files below. Old `/saas/…` links still open the matching `/dashboard/…` page |
| Android | 7.0 (API 24) and later, built against API 36 |
| iOS | 15 and later (Capacitor 8 minimum) |

Why Capacitor: it wraps the existing Next.js site with no rewrite, keeps its service worker, offline
queues and Web Push code working, gives one plugin set for Android and iOS, and builds on Windows for
Android. React Native or Flutter would mean rebuilding every screen. A Trusted Web Activity would be
Android-only with no camera/share/file plugins.

## How it starts with no signal

1. The app opens the live site. If the phone opened Get-ly before, the site's own service worker
   (`frontend/public/sw.js`) answers from the copy saved on the phone, so pages already visited and
   the offline queues (clock-in, field job status, till sales) work with no signal.
2. If the site can't be reached and nothing is saved yet (first start in a dead zone), the app shows
   the small start screen bundled inside it (`www/index.html`): "No signal right now", what still
   works, **Try again** and **Open saved pages**. It checks the real site every few seconds (not
   just the phone's "online" flag, which lies on a hotspot with no internet) and opens Get-ly by
   itself when the connection is back.

Service workers in the web view: Android's WebView runs them as Chrome does (Capacitor routes the
worker's requests through its bridge). On iOS they run only for "app-bound domains", which is why
`Info.plist` lists `app.erpjoy.com` under `WKAppBoundDomains` and the config sets
`limitsNavigationsToAppBoundDomains`.

## Phone features the website can use

`frontend/lib/native.ts` detects the shell and falls back to the browser everywhere else, so pages
can call it without checking where they run. It uses the bridge the shell injects
(`window.Capacitor`), so the website bundles no Capacitor code.

| Helper | In the app | In a browser |
|---|---|---|
| `isNativeApp()`, `nativePlatform()` | true, `android` / `ios` | false, `web` |
| `takePhoto('camera' \| 'library')` | native camera or photo picker, about 1600 px JPEG `File` | file picker with `capture="environment"` |
| `saveFile(blob, name)` | writes to the app cache, opens the share sheet (Files, WhatsApp, email, print) | normal download |
| `shareLink(url, title)` | share sheet | Web Share, else copy to clipboard |
| `networkStatus()`, `onNetworkChange(fn)` | the phone's own status, Wi-Fi / mobile data | `navigator.onLine` and online/offline events |
| `enableNativePush()` | asks permission, returns the Firebase (Android) or Apple (iOS) push token | `null` (use `lib/push.ts` Web Push) |
| `linkToPath(link)` | `getly://dashboard/x` and Get-ly https links to `/dashboard/x` (old `/saas/x` becomes `/dashboard/x`, so it opens offline too); anything else refused | same |
| `startNativeShell(navigate)` | links, Android back button, notification taps, and `<a download>` files go to the share sheet | does nothing |

`startNativeShell` is started from `pages/_app.tsx` only when `window.Capacitor` exists. Existing
`<input type="file">` uploads already work in the app (Capacitor opens the camera or file picker).
Tests: `cd frontend && node --import ./tests/_alias.mjs tests/native-shell.test.mts`.

## Location

Pages use the browser's own `navigator.geolocation`; no plugin is needed. On Android, Capacitor's web view turns it on and
shows the system prompt because the manifest has `ACCESS_COARSE_LOCATION` and `ACCESS_FINE_LOCATION`. On iOS the web view
asks because `Info.plist` has `NSLocationWhenInUseUsageDescription`; iOS may ask a second time for the website itself.
It works only while the app is open, and no background permission may be added. A website deploy can't add this permission:
phones need a new build from the store, with a higher `versionCode` (Android) and `CURRENT_PROJECT_VERSION` (iOS). Until
then `/dashboard/hr/scan` tells people on an older app to update it or use their phone's browser.

## Address

The app opened `https://api.get-ly.com` until December 2026. That address now answers 404, so builds made before the move can't
load ErpJoy at all and have to be replaced by a new build; a website deploy can't fix them. The address is set in
`capacitor.config.json`, `www/index.html`, `WKAppBoundDomains` in `Info.plist`, the https links in `AndroidManifest.xml` and
`LIVE_HOSTS` in `frontend/lib/native.ts`. Change them together. Any other site opens in the phone's browser, so company
single sign-on, which goes through another site, does not finish inside the app.

## Project layout

```
mobile/
  capacitor.config.json   app id, live URL, offline start page, plugins
  www/index.html          bundled start screen (no signal)
  assets/                 icon and splash sources (made from frontend/public/icons/favicon.svg)
  scripts/make-assets.mjs remakes assets/ and every Android/iOS icon and splash size
  android/                Android Studio / Gradle project (generated, then edited: permissions, links)
  ios/                    Xcode project (Swift Package Manager, no CocoaPods)
  store/                  link-verification file templates for the founder
```

After changing `capacitor.config.json`, `www/` or plugins: `npx cap sync`. After changing the logo:
`npm run assets`.

## Build the Android APK (Windows)

This computer has the tools in `C:\Users\usman\android-build` (Temurin JDK 21 and the Android SDK
with platform 36, build-tools 36, platform-tools). They are outside the repo.

```powershell
$env:JAVA_HOME = 'C:\Users\usman\android-build\jdk21'
$env:ANDROID_HOME = 'C:\Users\usman\android-build\sdk'
cd D:\multi-saas-production\mobile
npm install
npx cap sync android
cd android
.\gradlew.bat assembleDebug
```

The debug APK lands in `mobile/android/app/build/outputs/apk/debug/app-debug.apk`. Install it on a
phone with USB debugging on: `C:\Users\usman\android-build\sdk\platform-tools\adb.exe install -r app-debug.apk`,
or copy the file to the phone and open it (allow "install unknown apps" for the file manager).
A debug APK is signed with a throwaway debug key: fine for testing, not for the Play Store.

`android/local.properties` (git-ignored) points Gradle at the SDK. On another machine, create it
with `sdk.dir=<path to Android SDK>` or set `ANDROID_HOME`.

### Release build (founder, after making the upload key)

```powershell
cd mobile\android
.\gradlew.bat bundleRelease     # .aab for Google Play
```

Signing: the founder creates the upload keystore (see the store list below), keeps it out of git
(`*.jks`, `*.keystore`, `keystore.properties` are ignored), and either adds a `signingConfigs`
block reading `keystore.properties` to `android/app/build.gradle`, or uses
`npx cap build android --keystorepath ... --keystorealias ...`. With Play App Signing, Google holds
the real app key and the upload key can be reset if lost.

## Build the iOS app (needs a Mac)

iOS apps can only be built with Xcode on macOS. The Xcode project is ready in `mobile/ios/App`. On a
Mac (or a cloud Mac such as MacStadium, MacinCloud, GitHub Actions `macos-latest`, Codemagic or
Ionic Appflow):

1. Install Xcode 26 or later from the App Store, open it once to accept its licence, and install
   Node 22 or later (`brew install node`).
2. Copy the repo's `mobile/` folder to the Mac (or clone the repo), then:
   ```sh
   cd mobile
   npm install
   npx cap sync ios
   npx cap open ios        # opens ios/App/App.xcodeproj in Xcode
   ```
   Dependencies come through Swift Package Manager; Xcode fetches them on first open. No CocoaPods.
3. In Xcode select the **App** target, then **Signing & Capabilities**:
   - Team: the founder's Apple Developer team. Bundle identifier: `com.getly.app`.
   - **+ Capability → Push Notifications**.
   - **+ Capability → Background Modes**, tick **Remote notifications** (already in `Info.plist`).
   - **+ Capability → Associated Domains**, add `applinks:app.erpjoy.com` (for https links).
4. Pick a simulator or a plugged-in iPhone and press **Run** to test.
5. For the App Store: **Product → Archive**, then **Distribute App → App Store Connect → Upload**.
   Then finish the listing in App Store Connect and send it to TestFlight or review.

Camera, photo and location permission wording is already in `Info.plist`, as is "no non-exempt encryption"
(standard HTTPS only), which skips the export-compliance question.

## Notifications: what is done and what is left

Done in the app: the push plugin, permission prompt, token (`enableNativePush()`), and tapping a
notification opens its `link` (same `{ title, body, link }` payload `sw.js` uses for Web Push).

Web Push does not run inside an app web view, so phones using the app need the server to send
native pushes too. Left to do, once the founder has the accounts below:

1. Firebase: create a Firebase project, add the Android app `com.getly.app`, download
   `google-services.json` into `mobile/android/app/` (git-ignored). For iOS, upload the APNs key
   (.p8) from the Apple Developer account to the same Firebase project and add the iOS app.
2. Server: store each phone's token (a table like `marketing.native_push_tokens` with user, company,
   platform, token; migration numbers 1010-1012 are reserved for this work) and extend
   `pages/api/push/dispatch.ts` to send queued notifications to those tokens through the Firebase
   Cloud Messaging HTTP v1 API, signed with a Firebase service-account key kept in Vercel env vars.
3. Website: where `lib/push.ts` turns notifications on, call `enableNativePush()` instead when
   `isNativeApp()` is true and save the token.

Until then the app works fully; it just doesn't receive notifications while closed.

## What the founder must do for the stores

Claude did not and must not create any of these accounts or keys.

### Both stores
- [ ] **Privacy policy page** at a public URL. https://erpjoy.com/privacy currently returns 404. It
      must name the data collected (account, business records, photos you upload, device push
      token, crash data if added) and how to delete an account.
- [ ] **Account deletion**: both stores require a way to ask for account deletion inside the app and
      on a web page. Get-ly has a DSAR flow (migration 132); link a "Delete my account" page from
      Settings and from the privacy policy.
- [ ] **Support URL and contact email.**
- [ ] **Screenshots**: phone (and tablet if you list for tablets) of Today, an invoice, a field job,
      the till. Feature graphic 1024x500 for Play.
- [ ] **Demo sign-in for reviewers**: a test company login so Apple and Google can sign in. Use the QA
      test company, not a real customer.

### Google Play
- [ ] Google Play Console developer account (one-off USD 25, identity verification; organisation
      accounts need a D-U-N-S number).
- [ ] Upload key: `keytool -genkeypair -v -keystore getly-upload.jks -alias getly -keyalg RSA -keysize 2048 -validity 10000`
      using the JDK in `C:\Users\usman\android-build\jdk21\bin`. Back it up and keep it out of git.
      Turn on Play App Signing.
- [ ] App links: copy the **app signing key SHA-256** from Play Console (Setup → App signing) into
      `store/assetlinks.json.template`, and publish it as
      `https://app.erpjoy.com/.well-known/assetlinks.json`. Then https Get-ly links open the app.
- [ ] **Data safety form** answers (from what the app actually does):
      - Data collected: name, email, phone (account); business data the user types (financial info:
        invoices, payments, payroll); photos (receipts and job photos the user chooses to upload);
        device or other IDs (push token); approximate and precise location. Exact location answers for
        both stores: [store/PRIVACY-FORMS.md](store/PRIVACY-FORMS.md).
      - Data shared with third parties: no selling; processors only (Supabase hosting, Vercel, email
        and payment providers each company connects itself).
      - Encrypted in transit: yes (HTTPS only, no cleartext).
      - Users can ask for deletion: yes (once the deletion page above is live).
- [ ] Content rating questionnaire (business app, no user-to-public content), target audience 18+,
      ads: none.
- [ ] Closed testing: new personal developer accounts must run a closed test with at least 12
      testers for 14 days before production access.

### Apple App Store
- [ ] Apple Developer Program membership (USD 99 per year; organisation enrolment needs a D-U-N-S
      number).
- [ ] App record in App Store Connect with bundle id `com.getly.app`.
- [ ] APNs key (.p8) for push (Certificates, Identifiers & Profiles → Keys).
- [ ] Universal links: put the Team ID into `store/apple-app-site-association.template` and publish it
      (no file extension, `application/json`) at
      `https://app.erpjoy.com/.well-known/apple-app-site-association`.
- [ ] **App Privacy "nutrition label"**: same data as the Play data-safety list; "Data linked to you":
      contact info, financial info, photos, identifiers, location; "Used to track you": none.
- [ ] Review risk: Apple guideline 4.2 rejects apps that are "just a website". Point reviewers to
      what the app adds: works with no signal, camera receipts and job photos, native share for
      PDFs and payment files, notifications. Having native push live before submitting helps.
- [ ] If Get-ly ever sells its own subscription inside the app, Apple's in-app purchase rules apply;
      the current custom-quote, invoiced pricing with no purchase in the app avoids that.
