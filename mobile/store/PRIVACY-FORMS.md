# Location: what to change in the store privacy forms

The app asks for location **only while it is open** (Android `ACCESS_COARSE_LOCATION` and `ACCESS_FINE_LOCATION`, iOS
`NSLocationWhenInUseUsageDescription`). There is no background location. Submit these answers together with the first
build that has the permission, not before it.

## What the app does with location

| Where | When | What is kept |
|---|---|---|
| Scan in or out (`/dashboard/hr/scan`) | While that page is open, if the company has a screen that checks location | Distance from the screen in metres and the accuracy. The coordinates are sent with the scan, compared and not saved (`hr.qr_scans`) |
| Guard check-in and check-out (`/dashboard/hr/security`) | When the guard taps the button | **Exact coordinates**, on the guard's shift (`hr.sg_shifts`) |
| Proof of delivery (`/dashboard/field/deliver`) | When the delivery page opens; saved with the delivery | **Exact coordinates**, with who recorded it (`field.proofs_of_delivery`) |
| Setting up a screen or site | When a manager taps to use their own position | Coordinates of the workplace |
| Sign-in security | Every password sign-in, including failed ones | Rough position worked out from the internet address (`security.login_events`). Not from the phone's location |

Because guard check-ins and deliveries save exact coordinates against a person, the forms must say precise location is
collected and linked to the user, even though scanning in keeps only a distance.

The school bus page (`/bus/...`) also sends positions, but it opens in the driver's browser, not in the app. If it is ever
opened inside the app, add "every 20 seconds while the driver keeps the page open" to the text below.

## Google Play Console

**Policy and programs > App content > Data safety > Manage**

1. *Data collection and security*: "Does your app collect or share any of the required user data types?" **Yes**.
   Encrypted in transit: **Yes**.
2. *Data types > Location*: tick **Approximate location** and **Precise location**.
3. *Data usage and handling*, the same answers for both types:

   | Question | Approximate location | Precise location |
   |---|---|---|
   | Collected, shared, or both | **Collected** only | **Collected** only |
   | Processed ephemerally | **No** | **No** |
   | Required, or can users choose | **Required** (it can't be switched off for password sign-ins) | **Users can choose** (they can refuse the permission) |
   | Why collected | **App functionality** and **Fraud prevention, security, and compliance** | **App functionality** and **Fraud prevention, security, and compliance** |

   "Shared" stays unticked while location only goes to our own hosting providers. The employer sees it because the employer
   is the customer whose account it is.
4. *App content > Sensitive app permissions*: the **background location** declaration (with its video) is **not** needed. If
   the Console asks for it, the uploaded build has `ACCESS_BACKGROUND_LOCATION` in it: stop, that is a mistake.

## App Store Connect

**App Privacy > Edit** (Data Types)

1. *Location*: tick **Precise Location** and **Coarse Location**.
2. For each one:
   - Used for: **App Functionality** only (Apple counts preventing fraud and security under this).
   - Linked to the user's identity: **Yes**.
   - Used for tracking: **No**.
3. **App Review Information > Notes**, paste:

   > The app asks for location only while it is in use. Staff scan a QR code on a screen at their workplace to clock in, and
   > the screen can be set to accept scans only from people who are there. Guards' site check-ins and proof of delivery also
   > record where they were made. The app never uses location in the background. If location is refused, scanning in
   > at a screen that checks location, and guard check-in at a site that checks it, are refused with a message saying why.
   > Everything else still works, including deliveries.

   Say where to try it with the review sign-in: HR > Scan in or out. The prompt only appears if that company has a screen
   with the location check on, so switch one on in the review company first.

## Privacy policy (both stores check it)

Both stores need a public privacy policy. On 22 December 2026 `https://erpjoy.com/privacy` and
`https://get-ly.com/privacy` both returned 404, so **neither store will accept the forms until one is live**. Add this:

> **Location.** If you allow it, the app uses your phone's location while the app is open. When you scan in or out at work,
> we check how far you are from the screen and keep that distance, not where you were. When you check in or out at a site as
> a guard, or record a delivery, we save the location with that record, and your employer can see it. We also work out a
> rough location from your internet address when you sign in, to spot sign-ins that aren't you. We never track your location
> in the background, sell it or use it for advertising. You can switch location off for the app at any time in your phone's
> settings.

Also state how long these records are kept. That is a business decision that nobody has written down yet.

## Sources

- [Google Play: Data safety section](https://support.google.com/googleplay/android-developer/answer/10787469)
- [Apple: App privacy details](https://developer.apple.com/app-store/app-privacy-details/)

The Console menu names were written from memory and may have moved; the answers are what matter.
