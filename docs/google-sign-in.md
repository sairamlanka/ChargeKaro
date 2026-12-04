# Continue with Google (customer app)

Customers can sign up or sign in with Google on every sign-in screen of the
customer app (Profile, My Bookings, Find my booking, Roadside assistance).
A Google account has no mobile number, so the first time such a customer
books a slot, a popup asks for their mobile:

* SMS / WhatsApp codes on (`OTP_CHANNELS` includes `sms` or `whatsapp`): they
  get a 6-digit code and the number is verified and linked to the account.
* Email-only mode (`OTP_CHANNELS=email`, today): the number is saved on the
  account unverified, exactly like email sign-in.

The button only shows when the app is built with `"GOOGLE_SIGN_IN": "true"`
in `env/development.json`.

## How it works

* The app calls Supabase Auth's Google provider (`signInWithOAuth`). Google's
  page opens in a Chrome tab, and Google sends the customer back to the app at
  `in.chargekaro.app://login-callback` (intent filter in `AndroidManifest.xml`).
* A new Google user becomes a new customer account. Name and email come from
  Google; the profile trigger fills them in.
* A Google email that already belongs to a ChargeKaro login (for example a
  customer who signed in with an email code) is linked to that same login by
  Supabase, so it stays one account.
* The customer app keeps only customer accounts. A business or admin login
  that tries Google here is signed out again with "No customer account found".
* Migration `20261121000100_google_sign_in.sql` marks the email as verified
  for Google users, so they are not asked to verify it again.

## Setup (one time)

You need the Google account that owns the ChargeKaro Firebase / Google Cloud
project (`ev-charging-platform-9af0c`).

### 1. Google Cloud: consent screen

1. Open https://console.cloud.google.com and pick the project
   `ev-charging-platform-9af0c` at the top.
2. Menu > **APIs & Services** > **OAuth consent screen** (newer consoles call
   it **Google Auth Platform** > **Branding**).
3. If asked, click **Get started**. Fill in:
   * App name: `ChargeKaro`
   * User support email: `chargekaroo@gmail.com`
   * Audience: **External**
   * Contact email: `chargekaroo@gmail.com`
4. **Branding**: upload the ChargeKaro logo, add the website and privacy page
   when they are live. Authorised domains: add `supabase.co`.
5. **Data access** (scopes): add `.../auth/userinfo.email`,
   `.../auth/userinfo.profile` and `openid`. Nothing else.
6. **Audience**: while testing, add the Gmail addresses that will test it
   under **Test users** (for example your own). Click **Publish app** later,
   before launch, so anyone can sign in.

### 2. Google Cloud: OAuth client (Web application)

1. **APIs & Services** > **Credentials** (or Google Auth Platform >
   **Clients**) > **Create credentials** > **OAuth client ID**.
2. Application type: **Web application**. Name: `ChargeKaro Supabase`.
3. **Authorised JavaScript origins**: `https://uonxnnqyeubepfmvwmaf.supabase.co`
4. **Authorised redirect URIs**:
   `https://uonxnnqyeubepfmvwmaf.supabase.co/auth/v1/callback`
5. Click **Create**. Copy the **Client ID** (ends in
   `.apps.googleusercontent.com`) and the **Client secret**. Keep the secret
   private: paste it only into Supabase, never into the app or chat.

No Android client or SHA-1 key is needed: sign-in happens in the browser, not
with the Android Google SDK.

### 3. Supabase: turn on Google

1. Open https://supabase.com/dashboard/project/uonxnnqyeubepfmvwmaf
2. **Authentication** > **Sign In / Providers** > **Google** > turn on
   **Enable Sign in with Google**.
3. **Client IDs**: paste the Web client ID. **Client Secret (for OAuth)**:
   paste the secret. Leave **Skip nonce checks** off. Click **Save**.
4. **Authentication** > **URL Configuration** > **Redirect URLs** > **Add URL**:
   `in.chargekaro.app://login-callback` > **Save URLs**.

### 4. Database

From the repo root (Command Prompt):

```
npx supabase db push --linked --yes
```

This applies `20261121000100_google_sign_in.sql` (and any other pending
migrations).

### 5. App

In `env\development.json` and `env\development.android.json` add (or change):

```
"GOOGLE_SIGN_IN": "true"
```

Then rebuild the customer app (a full restart, not hot reload).

## Test (about 10 minutes)

| # | Step | Expected |
|---|------|----------|
| 1 | Profile tab (signed out) | "Continue with Google" pill on top, then OR, then the email / mobile form |
| 2 | Tap **Continue with Google**, pick your Gmail | Chrome tab opens Google, then returns to the app signed in; Profile shows your Google name and email |
| 3 | Profile | No "Verify your email" sheet (Google already verified it) |
| 4 | Explore > pick a station > a time > Continue | Popup "Add your mobile number" |
| 5 | Type `98765 43210` > Continue | Popup closes, payment page opens (email-only mode: number saved unverified) |
| 6 | Book again | No popup: the number is on the account now |
| 7 | Sign out, Continue with Google again | Same account, same bookings |
| 8 | Sign out, sign in with an email code using the same Gmail address | Same account as step 2 |
| 9 | Continue with Google, then press Back in the Chrome tab without choosing | The button stops spinning; nothing else changes |
| 10 | Continue with Google with your admin (platform_admin) Gmail | "No customer account found", stays signed out |

If step 2 shows "Google sign-in isn't available right now", Google is not yet
turned on in Supabase (step 3) or the redirect URL is missing (step 3.4).
If Google shows "Access blocked: app not verified", add the Gmail as a test
user (step 1.6).

## Before launch

* Publish the consent screen (step 1.6). Google may ask to verify the app
  (logo, privacy policy URL, domain) because it shows a logo.
* Optional: a Supabase custom domain (paid add-on) so Google's page shows
  `auth.chargekaro.in` instead of `uonxnnqyeubepfmvwmaf.supabase.co`.
* iOS (when there is a Mac): add the `in.chargekaro.app` URL scheme to
  `ios/Runner/Info.plist` (CFBundleURLTypes).
