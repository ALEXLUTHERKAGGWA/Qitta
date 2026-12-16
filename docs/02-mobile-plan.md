# Qitta — Mobile App Engineering Plan (Agent 2)

**Owner:** Agent 2, Mobile App Engineer → reports to Agent 1 (Product & UX Lead)
**Status:** Plan for approval. No code, repo, or store account exists yet (as of 2026-12-15).
**Context:** qitta.ae is a pre-launch, rescue-only UAE cat-adoption platform. Website is Next.js, EN/AR, Supabase planned but not connected. The Muse preview (artifact slug `qitta`) proves flows with demo identity only — it is a UX reference, not a codebase to port. Interactive logo: `~/workspace/user/files/Qitta_Interactive_Logo_2.html` (canvas cat, Instrument Sans + Readex Pro, charcoal `#2e3032` / amber `#c8862c`).

**First end-to-end milestone (the definition of "mobile works"):**
> An adopter opens a shared cat profile **in Arabic** from a deep link → taps Apply → signs in → verifies a UAE (+971) phone number → submits an application → the **correct rescuer** sees **exactly one** application and updates its status → the adopter reopens the app and sees the updated status **in Arabic**.

Everything in this plan is sequenced to make that journey real on physical iOS + Android phones as early as possible, then harden around it. Features not on that path (full messaging polish, rescuer cat-creation wizard, payments — none planned) come after the milestone passes on a staging backend.

---

## 1. Framework decision

### Recommendation: React Native + Expo (managed workflow with EAS Build, custom dev client)

| Criterion | React Native + Expo ✅ | Flutter | Native Swift + Kotlin | Capacitor (wrap Next.js) |
|---|---|---|---|---|
| Team fit | Same language as qitta.ae (TypeScript/React). One dev ships both platforms; web knowledge transfers. | New language (Dart) + new UI paradigm for a solo/small team. | 2 codebases, 2 skill sets — unrealistic solo. | Reuses web code, but… |
| Supabase | First-class: `@supabase/supabase-js` runs natively; auth session persistence, Realtime, Storage all supported. Shared types with web. | Official `supabase_flutter`, good but types/queries diverge from web. | Community SDKs, most manual work. | Works, but auth deep links / secure storage are bolt-ons. |
| Bilingual RTL | Mature: `I18nManager` RTL mirroring, logical layout props (`start`/`end`), per-locale fonts. Known quirks (see §7) but well-trodden. | Good RTL support, arguably cleaner. | Best-in-class, at 2× cost. | Browser RTL is fine; native chrome (back gestures, keyboards) is not. |
| Build without a Mac | **EAS Build** compiles iOS in the cloud; signing managed. Critical if no Mac is available (unconfirmed — see §11). | Needs Mac or a CI service anyway; no first-party equivalent as turnkey. | Needs Mac + Android tooling. | Still needs native shells + signing. |
| Store review risk | Standard native binary; no issue. | Standard. | Standard. | Apple Guideline 4.2 (minimum functionality) risk for a wrapped website — real rejection risk for a listing/profile app. |
| Phone-OTP, push, deep links, photo picker | Expo modules cover all: `expo-notifications`, `expo-linking`, `expo-image-picker`, secure store, SMS autofill via `textContentType="oneTimeCode"` / Android SMS Retriever. | Equivalent plugins exist. | Native APIs directly. | Plugin quality varies; OTP autofill and background behavior are weakest here. |
| OTA updates | EAS Update for JS-only fixes (copy, layout) without store review — valuable pre-launch. Native changes still need a build. | Shorebird (third-party). | None. | Trivially "OTA", but that's the 4.2 problem again. |

**Known Expo trade-offs, accepted:** (1) Some native modules require a **custom dev client** instead of Expo Go — we use a dev client from day one, so this is a non-issue. (2) App binary is larger than hand-written native (~30–50 MB) — acceptable. (3) RTL direction flip requires an app reload (`Updates.reloadAsync()`) — handled in the language-switch flow (§7). (4) We depend on Expo/EAS pricing beyond free tier (see §11).

**Decision needed from Alex:** confirm React Native + Expo, or state a preference (e.g. existing Flutter experience, an existing Mac + native preference). If Alex already knows Flutter well, that flips the calculus — solo-dev velocity beats theoretical fit. Default proceeds with Expo if no preference is stated.

### Stack (pinned at scaffold time, recorded in repo README)

- **Expo SDK:** latest stable at scaffold; React Native New Architecture (default), Hermes engine.
- **Language:** TypeScript strict mode throughout. No `any` in API layer.
- **Navigation:** Expo Router (file-based, typed routes, deep-link handling built in) — mirrors Next.js mental model.
- **Server state:** TanStack Query (caching, retry, offline queue semantics) over Supabase client.
- **Client state:** Zustand for small UI/session stores; no Redux.
- **Forms:** React Hook Form + Zod schemas (schemas shared in shape with web validation where possible).
- **i18n:** `i18next` + `react-i18next`, locale files in-repo; `expo-localization` for device locale on first launch.
- **Storage:** `expo-secure-store` for auth tokens (Keychain/Keystore); MMKV for drafts/preferences/cache (fast, synchronous, survives process death).
- **Images:** `expo-image` (caching, placeholders, RTL-safe).
- **Lists:** FlashList for cat feeds.
- **Crash/error reporting:** Sentry (React Native SDK) from the first internal build — not added "later".
- **Analytics:** PostHog or none for v1 (Product decision, §12); no analytics SDK ships without a privacy-label update.

---

## 2. Repo structure

**Recommendation:** one new private GitHub repo, `qitta-mobile`, standalone. Rationale: the qitta.ae web repo location/hosting is unconfirmed, and the mobile milestone must not block on migrating the website into a monorepo. Shared contracts are handled by generating TypeScript types from Supabase (`supabase gen types typescript`) into both repos — same source of truth, no monorepo tooling tax for a solo dev. Revisit a Turborepo monorepo only if web + mobile start changing the same logic weekly.

```
qitta-mobile/
├── app/                        # Expo Router routes (file = screen)
│   ├── _layout.tsx             # Root: providers, auth gate, RTL init, splash hold
│   ├── (tabs)/
│   │   ├── index.tsx           # Discover (cat list)
│   │   ├── favorites.tsx
│   │   ├── applications.tsx    # Adopter: my applications + status
│   │   └── profile.tsx         # Account, language, rescuer-mode entry
│   ├── cat/[id].tsx            # Cat profile — deep-link target
│   ├── apply/[catId].tsx       # Application form (auth-gated)
│   ├── auth/
│   │   ├── sign-in.tsx         # Email/password + "continue" entry
│   │   └── verify-phone.tsx    # +971 OTP entry
│   ├── application/[id].tsx    # Application detail + status timeline
│   ├── messages/[threadId].tsx # (post-milestone)
│   └── rescuer/
│       ├── index.tsx           # Rescuer dashboard: incoming applications
│       └── application/[id].tsx# Review + status update
├── src/
│   ├── api/                    # Supabase queries/mutations, one file per entity
│   │   ├── client.ts           # Supabase client factory (per-flavor env)
│   │   ├── cats.ts  applications.ts  auth.ts  profiles.ts
│   │   └── types.gen.ts        # Generated from Supabase schema — do not hand-edit
│   ├── components/             # Design-system primitives (Button, TextField, CatCard…)
│   ├── features/               # Feature logic/hooks (apply-flow, phone-verify…)
│   ├── i18n/                   # en.json, ar.json, i18n init, RTL helpers
│   ├── lib/                    # idempotency, draft persistence, error mapping, dates/numbers
│   ├── stores/                 # Zustand stores (session, language, drafts)
│   └── theme/                  # Tokens from logo: charcoal, amber, fonts, spacing
├── assets/                     # Icon, splash, fonts (Instrument Sans, Readex Pro)
├── app.config.ts               # Dynamic config: flavor → name, bundle ID, scheme, env
├── eas.json                    # Build profiles: development / preview / production
├── .env.example                # Documented vars; real .env* never committed
└── __tests__/ + e2e/           # Jest/RNTL unit+component; Maestro flows
```

**Conventions:** feature code never imports another feature's internals (shared code goes to `src/lib` or `src/components`); every user-visible string goes through i18n keys (lint rule blocks hard-coded JSX text); every API mutation that creates a record carries a client-generated idempotency key (§6).

---

## 3. Build flavors & environments

Three flavors, driven by `APP_VARIANT` in `app.config.ts`, each installable side-by-side on one phone (different bundle IDs + names) so QA never has to uninstall prod to test staging:

| Flavor | App name | Bundle ID / package | Backend | Distribution |
|---|---|---|---|---|
| `development` | Qitta Dev | `ae.qitta.app.dev` | Supabase **staging** project | Dev client via EAS internal distribution (QR/link) |
| `preview` | Qitta (Staging) | `ae.qitta.app.staging` | Supabase **staging** project | TestFlight (internal) + Play internal testing |
| `production` | Qitta | `ae.qitta.app` | Supabase **prod** project | TestFlight (external) → App Store; Play closed → production |

- Bundle IDs above are **proposed** — Alex confirms (§11). They are permanent once a store listing exists; changing later = new listing.
- Env vars per flavor via EAS environment variables: `EXPO_PUBLIC_SUPABASE_URL`, `EXPO_PUBLIC_SUPABASE_ANON_KEY` (anon key is safe to ship; security is RLS), `EXPO_PUBLIC_SENTRY_DSN`, `EXPO_PUBLIC_APP_VARIANT`. **Service-role key never enters the app or repo.**
- URL schemes: `qitta://` (prod), `qitta-dev://`, `qitta-staging://` so deep links route to the right flavor during testing. Universal Links / App Links on `qitta.ae` point to prod only (§5).
- Versioning: `version` (semver, user-visible) in `app.config.ts`; build number auto-incremented by EAS (`autoIncrement: true` for preview/production). Every QA handoff names both (§10).

---

## 4. Screen & navigation map (v1)

Bottom tabs (4): **Discover · Favorites · Applications · Profile**. Rescuer tools live behind a mode entry in Profile (and a persistent badge when a rescuer has pending applications) rather than a 5th tab — most users are adopters; rescuers are few and known.

| Screen | Route | Auth | Notes |
|---|---|---|---|
| Discover | `(tabs)/index` | Guest OK | Cat list, filters (emirate, age, sex — final set = Product decision). Pull-to-refresh, skeleton loading, empty state EN/AR. |
| Cat profile | `cat/[id]` | Guest OK | **Deep-link landing.** Photo gallery, story, traits, rescuer name, Share button, sticky Apply CTA. Works logged-out; auth is demanded only at Apply. |
| Sign in | `auth/sign-in` | — | Email + password; "create account" inline. Return-to intent preserved (back to the cat you were applying for). |
| Verify phone | `auth/verify-phone` | Signed-in, unverified | +971 number entry → 6-digit OTP. Required before first application submit (Product to confirm: before submit vs before account creation — plan assumes before submit, so browsing friction stays zero). |
| Apply | `apply/[catId]` | Signed-in + phone-verified | Multi-field form (home type, other pets, experience, message to rescuer — final fields = Product/Backend). Draft autosaved locally. |
| My applications | `(tabs)/applications` | Signed-in | List with status chips; tap → detail. This is where the milestone's "sees updated status" lands. |
| Application detail | `application/[id]` | Owner or rescuer | Status timeline (submitted → under review → approved/declined → …), cat summary, message rescuer entry (post-milestone). |
| Favorites | `(tabs)/favorites` | Guest OK (local), syncs on sign-in | Local-first so guests can favorite from a shared link. |
| Profile | `(tabs)/profile` | Mixed | Account, language switch (EN/عربي), phone verification status, rescuer mode entry, sign out, delete account (store requirement — must exist before public launch). |
| Rescuer dashboard | `rescuer/index` | Rescuer role | Incoming applications for *my* cats only (RLS-enforced), filter by status. |
| Rescuer review | `rescuer/application/[id]` | Rescuer role | Adopter details, application answers, status update control with confirm step. |
| Messages | `messages/[threadId]` | Signed-in | Post-milestone; scaffold route only. |

**Navigation rules:** Android hardware back always does the expected thing (form → confirm-discard only if dirty *and* no draft saved; since drafts autosave, back is silent and lossless). Modals are used only for confirmations, never for forms. The Apply flow is a stack push, not a modal, so back/swipe-back behave natively on both platforms.

---

## 5. Milestone journey — implementation steps

Sequenced so each step is testable on a real phone before the next begins. Backend dependencies marked **[BE]**, Product decisions **[PD]**.

1. **Scaffold + first installable build (before any feature).** `create-expo-app`, dev client, EAS project, `development` flavor building for both platforms, installed on a physical Android + iPhone via internal distribution. App icon/splash from logo assets (static cat mark; the interactive canvas logo is a web asset — mobile gets a simplified static mark + optional Lottie recreation later, **[PD]**). *Exit: blank app with EN/AR toggle installs and launches on both platforms.*
2. **Design tokens + i18n/RTL skeleton.** Theme from logo (charcoal/amber, Instrument Sans EN, Readex Pro AR), i18next with `en.json`/`ar.json`, language persisted, RTL flip + reload working. Every later screen is born bilingual — no retrofit. **[PD]** Arabic copy ownership: who writes/reviews AR strings (Alex? translator?) — machine translation alone is not acceptable for adoption/legal-adjacent copy.
3. **Supabase staging connection + generated types.** Client factory, session persistence in SecureStore, auth state listener. **[BE]** Staging project exists with schema for `profiles`, `cats`, `applications`, RLS policies (§9), and seed data: ≥3 cats (one with full Arabic fields), ≥1 rescuer account, ≥1 adopter test account.
4. **Cat profile screen + deep links.** `cat/[id]` renders from staging data, guest-accessible. Deep-link plumbing:
   - Custom scheme: `qitta://cat/{id}` (works immediately, all flavors with their schemes).
   - Universal Links (iOS) / App Links (Android): `https://qitta.ae/cat/{id}` opens the app if installed, website otherwise. Requires `apple-app-site-association` + `assetlinks.json` hosted on qitta.ae and Associated Domains entitlement — needs Alex's DNS/hosting access (§11). **[BE/web]** The website must serve those two files and a real `/cat/{id}` page (or smart redirect) for non-installed users.
   - **Deferred intent:** if the app isn't installed, v1 does *not* promise "install then land on the cat" (requires a deferred-deep-link service). The web cat page carries App Store/Play badges; in-app, the cat is findable via Discover/search. Revisit post-launch if share traffic justifies it.
   - Cold start from link, warm start from link, and link-tapped-while-mid-form all tested; a link never destroys an in-progress draft.
5. **Auth at Apply.** Tapping Apply while logged out → sign-in (email/password; Apple/Google social sign-in is post-milestone, but note: **if any third-party social login ships on iOS, Sign in with Apple becomes mandatory**). On success, navigation returns to the same cat's Apply screen — the return-to intent is stored before redirecting and survives process death (persisted, not in-memory).
6. **UAE phone verification.** Number entry prefilled `+971`, UAE mobile validation (9 digits starting 5x), OTP via Supabase Auth phone provider **[BE: SMS provider configured — see §9/§11, this has real cost + UAE sender-ID lead time]**. OTP screen: 6 boxes, auto-advance, paste support, iOS `oneTimeCode` autofill, Android SMS Retriever autofill, resend with 60s cooldown + attempt cap, clear EN/AR errors for wrong/expired code. State survives switching to Messages and back (§6).
7. **Application form + submit.** Fields per **[PD]**; Zod validation with localized errors; draft autosave on every change; submit generates idempotency key once per draft (§6), disables button + spinner on tap, success screen with application reference and "view my applications" CTA, failure keeps all input with a retry that reuses the same key.
8. **Adopter status view.** Applications tab + detail with localized status labels/timeline. Data refetched on focus and on app foreground (no reliance on push for correctness; push is a nicety layered later).
9. **Rescuer view + status update.** Rescuer signs in (same app, role from `profiles`), sees incoming applications scoped to their cats, opens the milestone application, updates status with confirmation. Optimistic UI with rollback on failure; server is source of truth.
10. **Milestone acceptance run.** Scripted pass (§13) on physical devices, Arabic-first, staging backend, both platforms, recorded (screen capture + build numbers) for Agent 1 / QA handoff.

**Deliberately after the milestone:** messaging UI, push notifications, rescuer cat creation/editing + photo upload, favorites sync polish, social sign-in, in-app account deletion flow (required before *public* launch, not before internal milestone), store listing assets.

---

## 6. Real-phone behavior: offline, retry, idempotency, interruption

These are acceptance-tested behaviors, not aspirations:

- **Idempotent submit.** When a draft is created, the client generates a UUID `client_request_id`, stored with the draft. Every submit attempt for that draft sends the same key; the backend enforces uniqueness (`unique(adopter_id, client_request_id)` or an `Idempotency-Key` check **[BE]**) and returns the existing application on replay instead of creating a second one. Double-tap, retry-after-timeout, and kill-app-mid-submit-then-retry all result in **exactly one** application. The button also disables on first tap — but the server constraint is the real guarantee, the disabled button is just UX.
- **Draft preservation.** Application form state is written to MMKV on every change (debounced 300 ms), keyed by cat + user. Process death, OS killing the app while the user is in Messages copying an OTP, or an incoming call mid-form → reopening restores every field. Draft clears only on confirmed submit success or explicit discard.
- **Connection drop during submit/upload.** TanStack Query mutation with bounded retry (exponential backoff, max 3, only on network/5xx — never retry 4xx validation errors). If all retries fail, the user sees a localized "couldn't send — your answers are saved" state with a manual Retry button; nothing is lost. Photo upload (post-milestone rescuer flow) uses resumable/chunked upload to Supabase Storage with per-file progress and retry; a failed photo never blocks saving the rest of the form.
- **Keyboard covering the form.** `KeyboardAvoidingView` (iOS padding / Android resize) + scroll-to-focused-field on every form screen; sticky CTA sits above the keyboard, not behind it. Tested with the longest form (Apply) in both languages — Arabic keyboard is taller; that's the binding constraint.
- **Android back.** Hardware back = navigation back everywhere; on a dirty form it leaves silently (draft saved) rather than trapping the user in a confirm dialog; on OTP screen it returns to number entry without invalidating the sent code; double-back on a tab root exits the app (standard behavior, no "press again to exit" hacks).
- **Switching apps for the OTP.** OTP screen state (number, timer, partial code) persists across backgrounding; returning via app switcher or notification lands exactly where the user left. Autofill (iOS one-time-code suggestion above keyboard; Android SMS Retriever) is the primary path — manual typing is the fallback.
- **Denied photo access (rescuer flow, post-milestone but designed now).** Permission request explains why before the system prompt; denial shows a localized explanation + "Open Settings" deep link, and the flow remains completable later — never a dead end or crash. Limited-photo-access (iOS) is handled as a valid selection source.
- **Clear success/failure.** Every mutation ends in one of: success confirmation screen/toast with next step, or inline localized error with retry. No silent failures, no raw Supabase/Postgres error strings shown to users — an error-mapping layer (`src/lib/errors.ts`) translates known codes (duplicate application, cat no longer available, OTP expired, rate-limited) into EN/AR user copy, with a generic fallback + Sentry capture for the unknown.
- **Already-applied / cat-adopted races.** If the adopter already applied to this cat, Apply shows their existing application status instead of a fresh form. If the cat's status changed to adopted while the form was open, submit returns a specific localized message, not a generic failure. **[BE]** Both need distinct error codes (§9).

---

## 7. i18n, RTL & accessibility

**Languages:** English + Arabic (UAE dialect-neutral Modern Standard Arabic for UI copy; cat stories are rescuer-authored content, shown as written). Language choice: device locale on first launch (Arabic device → Arabic app), switchable anytime in Profile, persisted, and applied **everywhere** — tab labels, forms, validation errors, confirmations, status labels, empty states, and push notification text (server sends per-user locale **[BE]**).

**RTL mechanics:**
- `I18nManager.forceRTL(true/false)` + `Updates.reloadAsync()` on language switch (React Native requires reload to flip layout direction). The switch flow warns nothing — it's instant enough — but it must preserve navigation state and drafts across the reload (both are persisted, so they do).
- Layout uses logical properties only: `marginStart/End`, `paddingStart/End`, `start/end` positioning, `textAlign: 'auto'`. Lint/review rule: no `left/right` in styles except genuinely physical things (e.g. a photo carousel's scroll direction is handled by the platform).
- Icons that imply direction (back chevron, forward arrow, send) mirror in RTL; icons that don't (heart, phone, checkmark) don't. Maintained as an explicit list in the design system.
- **Numbers, dates, phone:** `Intl.NumberFormat`/`DateTimeFormat` with `ar-AE` / `en-AE`. Phone numbers and OTP codes are always rendered LTR-isolated (bidi control marks) even inside Arabic sentences — `+971 5x xxx xxxx` must never visually reorder. Prices/fees (if any) show AED with locale-correct placement.
- **Fonts:** Instrument Sans (EN) + Readex Pro (AR), matching the logo/website. Arabic line-height set generously (Readex Pro needs ~1.6× to avoid diacritic clipping); no letter-spacing on Arabic text (breaks letter joining — enforced in theme).
- **Cat content fields:** cats have `name_en/name_ar`, `description_en/description_ar` **[BE]**; app shows the active language with graceful fallback to the other if one is missing (never a blank profile).

**Accessibility (tested, §13):**
- Touch targets ≥ 44×44 pt (iOS) / 48×48 dp (Android), including icon-only buttons (hitSlop where visual size is smaller).
- Dynamic Type / font scaling: layouts tested at 200% text size on both platforms; no clipped labels, no overlapping CTAs; cat cards reflow rather than truncate names.
- Screen readers: VoiceOver + TalkBack pass on the milestone journey; every interactive element has a localized `accessibilityLabel`/`accessibilityRole`; status chips announce as text ("Status: Under review"), not color alone; form errors are announced and associated with their fields; OTP boxes announce position ("digit 3 of 6").
- Color: amber `#c8862c` on white is **not** sufficient contrast for small text — amber is for accents/large elements; body text stays charcoal. Status colors always paired with icon + label.
- Reduce-motion respected for any animation (the interactive logo's mobile recreation, if built, must honor it and never block content).

---

## 8. Testing

| Layer | Tool | What it covers | Gate |
|---|---|---|---|
| Unit | Jest | Validation schemas, error mapping, phone formatting/validation, idempotency-key lifecycle, date/number formatting EN+AR | CI on every PR |
| Component | React Native Testing Library | Apply form (errors in both languages), OTP input behavior, status chip rendering, RTL snapshot for key screens | CI on every PR |
| E2E | Maestro (YAML flows, runs on both platforms) | The milestone journey scripted: deep link → apply → sign in → OTP (staging test number / fixed OTP **[BE]**) → submit → status visible; double-tap submit → one application; kill-and-reopen mid-form → draft intact | Before every preview build |
| Manual device pass | Physical iPhone + physical Android (one mid-range, e.g. Galaxy A-series — not only flagships) | Keyboard behavior, OTP autofill with real SMS, back button, permission denial, airplane-mode submit, 200% text, VoiceOver/TalkBack spot check | Before every QA handoff |
| CI | GitHub Actions (lint, typecheck, unit/component) + EAS Build on merge to `main` for preview flavor | Catches breakage before it reaches a phone | Always |

Emulators/simulators are for development speed; **no milestone or release claim is made from an emulator alone** — OTP autofill, keyboards, and permission flows only count on hardware.

---

## 9. Dependencies on Backend (Agent: Backend/Supabase) — API contract needs

Mobile is blocked on these; requested in this order:

1. **Supabase staging project** (separate from prod) with URL + anon key, and a prod project created before first production build. Region: closest to UAE (e.g. `eu-central` / Bahrain if available) — Backend confirms.
2. **Schema:** `profiles` (id, role: adopter/rescuer/admin, display_name, phone, phone_verified_at, locale), `cats` (id, rescuer_id, name_en/ar, description_en/ar, status, emirate, age, sex, photos[], …), `applications` (id, cat_id, adopter_id, answers, status, client_request_id, created_at, updated_at), `favorites`. Generated TS types published for both web + mobile.
3. **RLS policies** (the actual security boundary — anon key ships in the app): guests read available cats; adopters read/write only their own applications/favorites/profile; rescuers read applications only for their own cats and update only those statuses; nobody client-side can change their own role. Mobile will test the negative cases (adopter A cannot read adopter B's application) as part of acceptance.
4. **Auth config:** email/password enabled; **phone OTP provider configured** (Twilio / Vonage / MessageBird — Backend + Alex choose; UAE sending needs an approved sender ID or alphanumeric ID registration with lead time, plus per-SMS cost). Staging needs **test phone numbers with fixed OTP** (Supabase supports this) so E2E/manual testing doesn't burn SMS credit or depend on carrier delivery. Rate limits + OTP expiry (suggest 10 min) + max attempts agreed.
5. **Idempotency enforcement:** unique constraint on `(adopter_id, client_request_id)` for applications; replay returns the existing row (200/409-with-body contract agreed in writing — mobile needs the existing application ID back, not just an error).
6. **Distinct error codes** mobile can localize: `already_applied`, `cat_not_available`, `phone_not_verified`, `otp_expired`, `otp_invalid`, `rate_limited`. Raw Postgres messages are not a contract.
7. **Application status enum** agreed with Product (proposed: `submitted → under_review → approved / declined → adopted / withdrawn`) — mobile localizes labels; enum values are forever, labels can change.
8. **Storage buckets** (post-milestone): cat photos (public read, rescuer write-own), with image size/format limits mobile can validate against before upload.
9. **Push (post-milestone):** device-token table + a send path (Supabase Edge Function → Expo Push) keyed to user locale for status-change notifications. Correctness never depends on push (§5 step 8).
10. **Seed data on staging:** Arabic-complete cat, English-only cat (fallback test), adopted cat (race test), rescuer + adopter accounts with known credentials shared via the team channel (never committed).

## 10. Build & distribution; QA/Release handoff

**Builds (EAS):**
```bash
eas build --profile development --platform all   # dev client, internal distribution link/QR
eas build --profile preview --platform all       # staging flavor → TestFlight internal + Play internal
eas build --profile production --platform all    # store builds
eas submit --profile production --platform ios   # → App Store Connect / TestFlight
eas submit --profile production --platform android # → Play Console
eas update --branch preview --message "..."      # JS-only OTA fix to preview testers
```
- Signing: EAS-managed credentials initially (fastest path); export/backup of Android keystore + iOS certificates documented in the repo runbook — losing the Android upload key is recoverable via Play support, losing it *without* knowing is the risk. Alex owns the store accounts; EAS is granted access, never the reverse (§11).
- OTA (EAS Update) policy: copy/layout/bugfix JS changes only; anything touching native modules, permissions, or entitlements = new build. OTA never changes behavior in ways that would have altered store review (Apple rule).

**Distribution path:** internal distribution (dev) → TestFlight internal + Play internal testing (team + Alex) → TestFlight external / Play closed testing (first real rescuers) → public release. Note Play policy: **new personal developer accounts must run closed testing with ≥12 testers for ≥14 days before production access** — if Alex registers as an individual, this is on the critical path and closed testing should start as soon as a preview build exists. An organization account (needs D-U-N-S number) avoids that rule but takes longer to verify. **[Alex decision, §11.]**

**Known-issues handoff format** (every build handed to QA/Release, posted in the team channel + `CHANGELOG.md` in repo):

```markdown
## Build handoff — Qitta {flavor} {version} ({buildNumber}) — {date}
- Platforms: iOS build {n} (TestFlight) · Android versionCode {n} (Play internal)
- Backend: staging / prod · Supabase project ref {ref} · schema migration {id}
- What's new / changed since last handoff: …
- Milestone journey status: PASS / FAIL per platform (device models + OS versions)
- Known issues:
  | # | Severity (blocker/major/minor) | Platform | Screen | Description | Workaround | Owner |
- Fixed since last build: …
- Test accounts & seed data pointers: …
- OTA updates applied on top of this build: {update IDs or "none"}
```

No build is "handed off" without this note; "latest build" is never a version identifier.

---

## 11. Access & decisions needed from Alex ⚠️

Nothing below is assumed; each item blocks the step noted.

| # | Item | Cost / lead time | Blocks |
|---|---|---|---|
| 1 | **Framework confirmation** — React Native + Expo (recommended) or state existing expertise/preference | Free | Scaffold (step 1) |
| 2 | **Repo hosting** — GitHub account/org to own `qitta-mobile` (private), who gets access | Free tier OK | Scaffold |
| 3 | **Apple Developer Program** enrollment — individual vs organization (org needs D-U-N-S + legal entity). Account holder = Alex (or his entity), team invited with least-privilege roles | **$99/year**; enrollment can take days (identity verification) | Any TestFlight build; start immediately, parallel to coding |
| 4 | **Google Play Developer** account — individual (triggers 12-tester/14-day closed-testing rule) vs organization (D-U-N-S) | **$25 one-time**; verification can take days | Any Play internal/closed build; same urgency |
| 5 | **App name + bundle IDs** — confirm "Qitta" (check store name availability in EN + Arabic listing name قطة) and `ae.qitta.app` (+ `.dev`/`.staging`) | Free; permanent once listed | First store build; ideally before scaffold config |
| 6 | **SMS provider for phone OTP** — provider choice, account, UAE sender-ID registration, budget for per-SMS cost (UAE OTP SMS ≈ a few fils–~AED 0.10+/msg depending on provider; Backend confirms). Sender-ID approval can take days–weeks | Per-message; lead time is the risk | Milestone step 6 on real numbers (staging test numbers work without it) |
| 7 | **qitta.ae DNS/hosting access** — to serve `apple-app-site-association` + `assetlinks.json` and `/cat/{id}` web pages | Free | Universal/App Links (custom-scheme links work without it) |
| 8 | **Test devices** — confirm a physical iPhone + Android are available for testing (models/OS), or budget to obtain a mid-range Android | — | Manual device pass; milestone sign-off |
| 9 | **Expo/EAS account** — free tier covers early builds (limited build minutes/queue); paid plan (~$19/mo+) if queue times hurt | Free → ~$19/mo | Nothing initially; upgrade when painful |
| 10 | **Arabic copy owner** — who writes/reviews AR UI strings and store listing | Translator cost if external | Step 2 onward (placeholder AR acceptable only for internal builds) |
| 11 | **Signing custody** — EAS-managed credentials under Alex's Expo account (recommended) vs self-managed | Free | First store build |
| 12 | **Privacy policy + support URL** on qitta.ae (both stores require; also data-deletion instructions for Play) | — | Store submission (not internal testing) |

## 12. Dependencies on Product (Agent 1) decisions

1. Application form fields + which are required; whether phone verification gates *submit* (assumed) or *account creation*.
2. Application status enum + who can transition to what (rescuer only? adopter withdraw?).
3. Discover filters for v1; guest browsing confirmed (assumed yes — shared links must work logged-out).
4. Rescuer onboarding: invite-only (assumed for launch) vs self-serve signup + approval.
5. One application per adopter per cat (assumed, enforced) — and can an adopter apply to multiple cats simultaneously?
6. Messaging in v1 or post-launch; if in v1, does it unlock only after application approval (recommended, anti-spam)?
7. Static logo mark for icon/splash approval; whether the interactive cat gets a Lottie recreation in-app.
8. Analytics choice (PostHog/none) + consent posture for UAE PDPL.
9. Minimum OS versions: proposed iOS 15.1+ / Android 8 (API 26)+ — covers effectively all UAE devices in use while keeping the library ecosystem sane.

---

## 13. Acceptance criteria (Mobile) — pass/fail

**Milestone journey (both platforms, physical devices, staging, Arabic UI):**
- [ ] Tapping `https://qitta.ae/cat/{id}` (or `qitta://cat/{id}` pre-DNS) cold-starts the app on that cat's profile, in Arabic if device/app language is Arabic.
- [ ] Apply while logged out → sign in → returns to the same cat's Apply flow without re-navigation.
- [ ] +971 number entry validates UAE format; OTP arrives (or fixed staging OTP works); wrong/expired code shows localized Arabic error; resend respects cooldown.
- [ ] Switching to Messages and back during OTP entry loses nothing; autofill offered where the platform supports it.
- [ ] Submit succeeds once; double-tap + retry-after-airplane-mode produce **exactly one** application server-side (verified in staging data, not just UI).
- [ ] Correct rescuer sees the application; a different rescuer and a different adopter cannot see it (RLS negative test).
- [ ] Rescuer updates status; adopter force-quits, reopens, and sees the new status label in Arabic.
- [ ] Entire journey completable with VoiceOver (iOS) and TalkBack (Android) and at 200% text size, with no clipped/overlapping controls.

**Robustness:**
- [ ] Kill app mid-form → draft fully restored. Kill mid-submit → retry yields one application.
- [ ] Airplane mode during submit → localized saved-and-retry state; reconnect + retry succeeds with same idempotency key.
- [ ] Keyboard never covers the focused field or the primary CTA on any form, EN or AR keyboard.
- [ ] Android back behaves per §6 on every screen in the journey.
- [ ] Language switch EN↔AR flips layout direction, persists across restart, and applies to errors/confirmations/status labels — zero hard-coded strings found in a string audit.
- [ ] Photo-permission denial (rescuer flow when built) shows explanation + Settings link, no dead end.

**Builds & handoff:**
- [ ] Dev, staging, prod flavors install side-by-side; each points at its correct backend (verified by seed-data check).
- [ ] Preview build delivered via TestFlight internal + Play internal with a completed §10 handoff note including known issues.
- [ ] Sentry receives a forced test crash from each platform, tagged with flavor + build number.
- [ ] CI green: lint, typecheck, unit + component tests; Maestro milestone flow passes on both platforms.

Any unchecked box = milestone not claimed. Partial credit is reported as partial, with the failing step named.

---

## 14. Sequencing summary

1. **Now (parallel):** Alex decisions §11 #1–#5; Apple/Google enrollment started; Backend staging project + schema/RLS; Product decisions §12 #1–#3.
2. **Scaffold → installable dev build** on both platforms (step 1–2).
3. **Profile + deep link → auth → phone verify → apply → status → rescuer update** (steps 3–9), each on staging, each on hardware.
4. **Milestone acceptance run** (§13) → handoff to QA/Release with known-issues note.
5. **Then:** messaging, push, rescuer cat management, social sign-in, account deletion, store assets, closed/external testing.
