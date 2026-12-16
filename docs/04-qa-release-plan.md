# Qitta — QA, Release & Operations Plan

**Owner:** Agent 4, QA / Release / Operations Lead · **Reports to:** Agent 1, Product & UX Lead
**Date:** 2026-12-15 · **Status:** First test evidence recorded; production test plan ready to execute against real builds
**Scope:** Visitor / adopter / rescuer / admin journeys on iOS + Android, English + Arabic (RTL), store release, launch verification, incident response.

---

## 1. Current-build review — first test evidence

### 1.1 What was inspected, and how (evidence limits, stated plainly)

The brief asked for `artifact.inspect` / `artifact.status`. **Those tools are not available to this agent** — the artifact namespace exposed here contains only restore / share / unshare. I did not edit the build. Instead I used stronger primary evidence that was available read-only:

| Evidence | Source | What it proves |
|---|---|---|
| Latest build audit, 2026-12-15 19:26:53 UTC (23:26 Dubai) | `~/workspace/ts-spaces/qitta/audits/latest/` — `report.json`, `document-text.txt`, desktop / mobile / full-page screenshots, 12 action screenshots, 9 observe screenshots | Rendered layout at 1440×900 and 390×844, console errors, overflow, clipped/unreachable controls, broken images, and an Arabic apply-flow capture |
| Client source | `client/src/App.tsx` (1,984 lines), `client/src/content.ts` (700 lines), `client/src/QittaLogo.tsx`, `client/src/theme.css` | Every screen, string, validation rule, RTL handling, accessibility attributes |
| Server source | `server/src/actions.ts`, `server/src/schema.ts` | What is actually enforced server-side vs. only in the UI (authorization, duplicates, status transitions) |
| Build notes | `DATA-PLAN.md` redo section | What the Arabic/logo/layout redo claims to have changed |

**Could verify:** Arabic string completeness (by type system + reading), logo composition (screenshots + component), grid organization, flow logic, server enforcement, audit pass/fail signals.
**Could not verify:** live interaction feel (yarn physics, petting, mood transitions), real-device rendering, screen-reader speech output, performance on low-end hardware, or any behaviour requiring real auth/OTP/push — none exists yet. Anything below marked *(code)* is read from source, not observed live; anything marked *(audit)* was observed in the rendered build.

### 1.2 Verdict

**Preview: PASS as a demo. Production: NOT READY — and not close, by design.** The Arabic redo and logo recomposition genuinely fixed the three complaints Alex raised (Arabic ~90% English, logo dropped in the middle, cats misorganized) *for the seeded demo content*. The core loop — sign in (demo) → save → apply → message → rescuer reviews/approves → cat reserved — is wired end-to-end with persisted state. But identity is a claimed name, there is no admin, no deep link to a shared cat, no duplicate-application protection, no photo upload, and the contact form silently discards messages. None of that blocks showing Alex the preview; all of it blocks a store submission. The milestone test in §4 cannot pass on this build (no UAE number verification exists); it is written for the first real build.

Audit signals (latest build): `ok: true`, mobile layout pass (390px viewport, 0px overflow), no clipped elements, no unreachable controls, no broken images (20 images), no console errors, no text issues. Two warnings only: software-WebGL fallback (logo canvas) and Google Fonts fetch failure in the audit sandbox — see D-11.

### 1.3 Arabic completeness, screen by screen

Method: `content.ts` defines `const ar: Str = {...}` where `Str = typeof en` — **TypeScript enforces that every English UI key has an Arabic counterpart**; a missing translation is a compile error, not a runtime surprise. Long-form content (Promise, FAQ, 3 guides, Happy Tails, Terms, rescuer features) is `Record<Lang, …>` with both locales present. Seeded cats/rescuers have Arabic name/story/special-needs/bio maps; emirate/area/breed/tag/home-type label maps cover all seeded values. RTL is real: `document.dir` flips, Readex Pro replaces the display serif, letter-spacing is killed (it disconnects Arabic script), line-height loosens, arrows mirror via `rtl:` variants, email/phone inputs stay `dir="ltr"`, dates use `ar-AE-u-nu-latn`. Age and waiting-days have proper Arabic plural forms (شهر واحد / شهران / أيام / يوماً). Name search matches Arabic names too. The audit's Arabic apply-form capture (act-012) is fully Arabic, correctly mirrored, with the prefilled message in Arabic. **The "~90% English" complaint is fixed for everything the demo ships.**

Residual Arabic gaps (all minor, all in §1.6): user/rescuer-entered content falls back to English (new cat story, area, breed, special needs — expected for UGC, but the *form defaults* seed English values like breed "Domestic Shorthair"); server status messages embed the cat's English name inside Arabic sentences; a handful of strings are inline ternaries in `App.tsx` instead of the typed dictionary, so the compile-time guarantee doesn't cover them.

### 1.4 Logo integration quality

Fixed, and done well *(audit)*. Desktop: interactive canvas multiply-blended over a cream arch in the hero's right column — no white stage box, no control bar; mood + hints read as a quiet caption line ("● Watching · Flick the yarn · Stroke the cat · Tug the tail") with two pill controls (Close-up / Drop the yarn). Nav uses a static composite of the same artwork multiply-blended on cream, with قطة beside it; footer logo sits on a cream badge. Logo labels/moods/hints/canvas aria-label are fully Arabic in Arabic mode; the stage itself is pinned `dir="ltr"` so the artwork doesn't mirror. Reduced-motion is respected in CSS; a still-fallback path exists (`onStill` hides mood/controls).

Watch-items: on mobile the logo block pushes the primary CTA ("Find your companion") below the fold and the mood caption crowds the arch edge *(audit mobile screenshot)*; the canvas depends on WebGL with a software fallback warning — low-end Android behaviour is untested; touch-drag on the yarn competes with page scroll (`touch-pan-y` mitigates, unverified live).

### 1.5 Layout & cat-grid organization

Fixed *(audit + code)*. Order is now: hero → trust strip → featured (bonded pair Nala+Finn, longest-waiting Olive at 249 days) → browse (tabs All 12 / A little longer waiting / Better together, emirate/age/sex filters, More filters, name search, sort Newest/Longest waiting, active-filter chips, result count) → how it works → Happy Tails → guides → rescuer CTA → footer. Grid is 2-col mobile / 3–4 desktop; cards carry status badge, favourite heart, age·sex·breed, emirate·area, personality tags, "Vet records verified". Adopted cats are excluded from browse; reserved/foster remain visible with badges. Sort is by `waitingSince` (newest = most recent waiting-since date) — reasonable, but note "Newest arrivals" is really "shortest waiting"; if a rescuer back-dates a listing it will never surface as new. Minor mobile issue: header nav wraps "Join as a rescuer" onto a second row, making the header two rows tall before any content.

### 1.6 Defects found, ranked by severity

Severity: **S1** task-blocking / data-or-trust-breaking · **S2** major flow broken or misleading · **S3** minor / cosmetic / edge. "Preview" = acceptable in the disclosed demo; "Prod" = must fix before store submission.

| ID | Sev | Defect | Evidence | Owner |
|---|---|---|---|---|
| D-01 | S1 Prod | **Identity is a claimed name.** Anyone can sign in as any adopter or any seeded rescuer. Applications are scoped by `adopterName === actor`, so two adopters with the same name see each other's applications and threads. `reviewApplication`, `upsertCat`, `deleteCat`, `sendMessage` perform **no ownership check at all** — any caller can approve/decline any application, edit/delete any rescuer's cat, or message as either party. Disclosed as demo-only; in production this is a privacy and trust failure. | `actions.ts` getState/review/upsert/delete/send *(code)* | Backend |
| D-02 | S1 Prod | **No duplicate-application protection.** `submitApplication` has no idempotency key and no unique constraint; the only guard is the button disabling while pending. Double-tap on a slow network, retry after timeout, or simply applying twice creates two applications + two threads for the same adopter/cat. Directly fails the milestone's "exactly one application". | `actions.ts`, schema (no unique index on applications) *(code)* | Backend |
| D-03 | S1 Prod | **No deep link to a cat.** Navigation is in-memory view state; share copies text, not a URL. A shared cat profile cannot be opened — the first step of the milestone test is impossible. Also breaks back-button expectations, SEO, and rescuer sharing (their main acquisition channel). | `App.tsx` view state, share handler *(code)* | Mobile / Product |
| D-04 | S2 | **Contact form discards messages.** Submit validates, shows "We've got it… we'll reply within two working days", and stores/sends nothing. A user reporting a welfare concern via Contact is silently ignored. (Listing reports do persist — but see D-05.) Either wire it up or label it demo like sign-in is labelled. | `ContactPage` *(code)* | Backend / Product |
| D-05 | S2 Prod | **No admin surface.** Reports are write-only (no review queue), rescuers are "verified" by seed flag with no verification workflow, no moderation, no way to remove a listing or ban a user. Admin journey (§3.4) is entirely unbuilt. | schema + no admin view *(code)* | Product / Backend |
| D-06 | S2 | **Cat unavailable mid-application is weakly handled.** Server blocks only `adopted`; applying to a `reserved` cat succeeds with no "you're joining a waitlist" framing (Cleo's story promises "register interest", the UI doesn't say so). If the cat is adopted/reserved while the form is open, submit either errors with a generic toast or succeeds silently — no specific, kind, Arabic-ready message. | `submitApplication` *(code)* | Backend / Product |
| D-07 | S2 Prod | **No photo upload.** Rescuers pick from the seeded stock photo set. Real listings need camera/gallery upload with compression, moderation, and failure/retry — a whole untested subsystem (§3.3, §3.5). New cats also get `vetVerified: 1`, vaccinated/microchipped/neutered = true by default — **the app asserts vet verification that never happened.** That badge is the trust core of the product; defaulting it on is a launch blocker. | `upsertCat` defaults, `CatFormModal` *(code)* | Backend / Product |
| D-08 | S3 | **Arabic fallbacks leak English:** rescuer-added cat story/area/breed/special-needs; server status messages embed English cat name in Arabic text (display-time translator covers old English messages but not this); inline ternary strings in `App.tsx` bypass the typed dictionary. | `content.ts` maps, `actions.ts` notes *(code)* | Mobile |
| D-09 | S3 | **Mobile hero:** primary CTA below the fold under the logo block; mood caption tight to arch edge; header wraps to two rows ("Join as a rescuer"). First screen sells brand, not cats — acceptable if intended, flagging for Product. | mobile screenshot *(audit)* | Product / Mobile |
| D-10 | S3 | **No live updates.** No polling/refetch interval, no push. Adopter/rescuer see new messages/status only after navigation or manual reload. Fine for demo; milestone step "reopens app, sees updated status" passes, but in-session chat will feel broken in production. | `useQuery` config *(code)* | Mobile / Backend |
| D-11 | S3 | **External font dependency.** Google Fonts (Fraunces/Instrument/Public/Readex Pro) loaded from CDN; audit sandbox fetch failed and the page fell back. Production apps must bundle fonts — Arabic in a fallback font is a visible quality drop, and CDN fonts are an offline/privacy liability. | `theme.css`, audit warnings *(audit)* | Mobile |
| D-12 | S3 | **getState loads all applications + all messages, then filters in memory.** Correct output today, wrong shape for production (scale + privacy blast radius if the filter regresses). Replace with scoped queries + RLS. | `actions.ts` getState *(code)* | Backend |
| D-13 | S3 | Favourite toggle toasts success **before** the mutation resolves; on failure the toast has already lied and a generic error follows. Optimistic UI needs rollback messaging. | `toggleFav` *(code)* | Mobile |

**What passed review:** Arabic completeness for seeded content (type-enforced), RTL mirroring, logo composition, grid/filter/sort organization, apply validation (email format, message ≥10 chars, Promise agreement required, server re-validates via zod incl. `promiseAgreed: literal(true)`), approval reserves cat **and bonded partner**, decline/approve require confirmation, contact details (email/phone/household) are never returned to clients, aria labels/pressed/expanded states are consistently present, focus-visible styling, 44px-ish touch targets (`min-h-11`), reduced-motion support, audit clean on overflow/clipping/console.

---

## 2. Test strategy

**Principle:** Qitta's product is trust between strangers about a living animal. A bug that loses an application, shows it to the wrong rescuer, duplicates it, or asserts a vet check that didn't happen is worse than a crash. Test priority follows that: (1) application integrity & privacy scoping, (2) identity/OTP, (3) status truthfulness in both languages, (4) listing/photo pipeline, (5) browse/discovery, (6) polish.

**Coverage rule:** every P0/P1 case runs in **EN and AR**, on **iOS and Android**, unless marked otherwise. Arabic is not a translation pass at the end; a case that passes in English and fails in Arabic is a failed case. RTL checks are part of the case, not a separate sweep.

**Priorities:** P0 = milestone/blocking, run on every build · P1 = main journeys, run on every release candidate · P2 = edge/a11y/polish, run before submission and after relevant changes.

**Entry criteria for a test cycle:** signed build installed from TestFlight/Play internal track (never a dev build), backend environment identified (staging vs prod), test accounts + UAE test numbers provisioned (§8), known-defect list attached to the build.
**Exit criteria for release:** all P0+P1 pass in both languages on both platforms; zero open S1; S2s either fixed or explicitly waived in writing by Agent 1 with a workaround; milestone test (§4) passed end-to-end on production-equivalent data; privacy labels verified against actual collection (§6.3).

**Automation stance:** automate what's deterministic and server-side first — application idempotency, scoping/RLS (adopter A cannot read adopter B's thread; rescuer X cannot review rescuer Y's application), status-transition legality, OTP expiry/rate-limit, Arabic string-key parity (already type-enforced; add a snapshot of rendered AR screens). UI automation for the milestone journey once deep links exist. Manual testing owns: RTL visual quality, logo interaction, screen reader, large text, photo upload on real networks, store-review rehearsal.

## 3. Test plan — cases with expected results

### 3.1 Visitor (not signed in)

| ID | Pri | Case | Expected result |
|---|---|---|---|
| V-01 | P0 | Open shared cat-profile link (WhatsApp/Instagram in-app browser, app installed and not installed) | Correct cat opens in the link's language (or device language); install prompt never blocks viewing; after install + sign-in, user lands back on the same cat |
| V-02 | P1 | Browse grid; tabs All / Longer waiting / Bonded; each filter + combinations; sort both ways; search EN name, AR name, partial name | Counts match results; chips reflect active filters and clear correctly; adopted cats absent; reserved/foster badged; empty state is kind and offers clear-filters |
| V-03 | P1 | Cat profile: story, health record, good-with, rescuer card, bonded partner link, similar cats, share, report | All data matches backend; share produces a working deep link; report reaches admin queue with cat + reason |
| V-04 | P1 | Tap Save / Apply while signed out | Sign-in sheet appears; after sign-in the original action resumes on the same cat (no lost intent) |
| V-05 | P2 | Guides, Promise, FAQ, About, Terms, Contact in both languages | Complete, no English leakage in AR, no placeholder/stub text, contact details real |
| V-06 | P2 | Airplane mode first launch; slow 3G launch | Cached/last-known cats or a clear offline state with retry; never an infinite spinner or blank screen |

### 3.2 Adopter

| ID | Pri | Case | Expected result |
|---|---|---|---|
| A-01 | P0 | Sign in with UAE number (+971), correct OTP | Signed in; session persists across app kill/reopen; profile shows verified number |
| A-02 | P0 | Expired OTP; wrong OTP ×3; resend OTP; OTP to non-UAE / landline / malformed number | Specific Arabic+English errors; resend respects cooldown; lockout/rate-limit after abuse threshold; no account created on failure |
| A-03 | P0 | Submit application (valid, Promise agreed) | Exactly one application created; thread opened with correct rescuer; adopter sees it under My Applications as Submitted; rescuer notified |
| A-04 | P0 | **Double-tap submit**; submit on flaky network with retry; kill app mid-submit and reopen | Still exactly one application and one thread (idempotency); UI never shows success for an application the server doesn't have, nor failure for one it does |
| A-05 | P0 | Cat becomes reserved/adopted while application form is open, then submit | Clear, kind, localized outcome: waitlist framing for reserved, honest closure for adopted; no orphan thread; form content not lost without explanation |
| A-06 | P1 | Apply to bonded pair | One application covering both cats, stated in UI; approval reserves both |
| A-07 | P1 | Apply twice to same cat (second time after first is active / after decline) | Active duplicate prevented with link to existing application; re-apply after decline follows Product policy and is explained |
| A-08 | P1 | Save/unsave from card, profile, Saved tab; save while offline then reconnect | State consistent everywhere; offline action syncs or rolls back with honest messaging (cf. D-13) |
| A-09 | P1 | Message rescuer; receive reply (push + in-app); long message; emoji/AR text; message after decline/approval | Ordered thread, correct sender attribution, push opens correct thread, closed threads behave per policy |
| A-10 | P1 | Status journey Submitted → In review → Meeting → Approved / Declined | Each status localized, timestamped, explained ("what happens next"); approval shows agreement/next steps |
| A-11 | P2 | Edit profile, change number, sign out, delete account | Deletion actually deletes/anonymizes per privacy policy; applications/threads handled per policy; sign-out clears local data |
| A-12 | P2 | Validation: bad email, short message, Promise unchecked, oversized input, paste with RTL/LTR mix | Inline localized errors, nothing submitted, input preserved |

### 3.3 Rescuer

| ID | Pri | Case | Expected result |
|---|---|---|---|
| R-01 | P0 | Rescuer sign-in + verification (ID, vet reference) pending/approved/rejected | Unverified rescuer cannot publish or carry the verified badge; status and next steps clear in both languages |
| R-02 | P0 | See applications: only for own cats; correct adopter, cat, message, timestamp | Zero cross-rescuer visibility (also tested at API/RLS level, not just UI) |
| R-03 | P0 | Move application through review/meeting/approve/decline; approve with other applications pending on same cat | Adopter notified each time; approval reserves cat (+bonded partner); other applicants get kind closure per policy; illegal transitions (e.g. declined→approved) impossible |
| R-04 | P1 | Add cat: photos (camera + gallery, multiple, reorder, delete), all fields, AR + EN story | Listing publishes only when complete; photos compressed, upright (EXIF), moderated; **vet badge only after actual record check** (cf. D-07) |
| R-05 | P1 | **Interrupted photo upload:** kill app / lose network / background during upload; huge image; HEIC; corrupt file | Draft preserved, upload resumes or retries cleanly, no duplicate/orphan listing, specific error for bad files |
| R-06 | P1 | Edit listing (status, story, photos); mark adopted; remove listing with pending applications | Changes propagate to adopter views; pending applicants informed; adopted cat leaves browse but thread/history survives per policy |
| R-07 | P2 | Dashboard counts (cats, pending), empty states, share own cat link | Counts truthful; shared link opens correct profile (V-01) |

### 3.4 Admin (Qitta team)

| ID | Pri | Case | Expected result |
|---|---|---|---|
| AD-01 | P0 | Review rescuer verification queue; approve/reject with reason | Badge/listing rights follow decision immediately; rescuer informed in their language |
| AD-02 | P0 | Report queue: view, act (warn/remove listing/suspend), close with note | Reporter acknowledged; action auditable (who/when/why); removed content gone from all clients |
| AD-03 | P1 | Vet-record check workflow: mark verified only with evidence attached | No path to a verified badge without evidence (regression test for D-07) |
| AD-04 | P1 | User support lookup: find adopter/rescuer/application by ID; account deletion request | Minimum-necessary data exposure; deletions executed and logged |
| AD-05 | P2 | Content edits (guides/FAQ/terms) EN+AR | Both locales publish together; version/date shown |

### 3.5 Cross-cutting: language, RTL, accessibility, permissions, resilience

| ID | Pri | Case | Expected result |
|---|---|---|---|
| X-01 | P0 | **Language switch mid-flow:** halfway through application form, mid-thread, mid-listing-creation, switch EN↔AR | No data loss, no reset, layout mirrors, entered text untouched, validation errors re-localize |
| X-02 | P0 | Full Arabic pass of every screen incl. errors, toasts, push notifications, emails/SMS, store listing | Zero untranslated strings (UGC excepted); numerals/dates per locale decision; cat names consistent |
| X-03 | P1 | RTL layout audit: navigation, back behaviour, swipe gestures, progress stepper, charts/badges, logo stage | Mirrored where convention demands, unmirrored where it doesn't (logo, photos, phone numbers); no clipped/overlapping Arabic |
| X-04 | P1 | Large text (iOS Dynamic Type max, Android font scale 1.3×) + display zoom, both languages | No truncated CTAs, no overlap, forms still completable, grid reflows |
| X-05 | P1 | Screen reader (VoiceOver + TalkBack) through milestone journey | Every control labelled in the active language; status changes announced; logo canvas has text alternative and doesn't trap focus |
| X-06 | P1 | Denied permissions: notifications, camera, photo library — deny, then re-enable in Settings | Graceful fallback (in-app inbox still works; upload explains and deep-links to Settings); no crash, no nag loop |
| X-07 | P1 | Offline → online transitions during browse, save, message, apply, upload | Queued actions sync once, in order, or fail loudly with retry; no duplicates (A-04), no silent loss |
| X-08 | P2 | Low-end device, low storage, battery saver, dark mode (if supported), interrupted by call/notification | No crash/data loss; state restored; performance acceptable (cold start, scroll, logo canvas) |
| X-09 | P2 | Session expiry / token refresh; sign-in on second device; clock/timezone change | Clean re-auth without losing drafts; behaviour per security policy |

---

## 4. Milestone test script (the release gate)

**Scenario:** Adopter opens a shared cat profile in Arabic, signs in, verifies a UAE number, submits an application; the correct rescuer sees exactly one application and updates its status; the adopter reopens the app and sees the updated status in Arabic.
**Preconditions:** Production-equivalent build from TestFlight/Play track; one verified rescuer (R) with one available cat (C) and a shareable link; one fresh adopter device (A) with a UAE test number never used before; a second rescuer account (R2) for the negative check; Arabic set as device/app language on A. Record build number, device, OS, backend environment before starting. **Any step failing = milestone failed.** Do not "fix forward" mid-run; log the defect, restart from step 1 on a new build.

| # | Step | Pass criteria |
|---|---|---|
| 1 | On A (app not signed in), open C's shared link from a messaging app | C's profile opens directly, fully in Arabic, RTL correct, photos/story/health/rescuer correct. **Fail** if it lands on home, in English, or behind a sign-in wall |
| 2 | Tap Apply (تقديم طلب) | Sign-in sheet appears in Arabic; cat context preserved |
| 3 | Enter UAE test number; request OTP | OTP arrives within 60s; sender ID is recognizably Qitta; Arabic copy correct |
| 4 | Enter wrong OTP once, then the correct OTP | Wrong code rejected with specific Arabic error, no lockout; correct code signs in and returns to C's application form |
| 5 | Complete the form in Arabic (home type, household, experience, message), agree to the Qitta Promise, submit — **double-tapping submit** | One success confirmation in Arabic; button cannot create a second submission |
| 6 | Check My Applications on A | Exactly **one** application for C, status Submitted (تم الإرسال), thread contains the adopter's message |
| 7 | Sign in as R (correct rescuer); open dashboard | Exactly **one** new application, for C, from this adopter, with full details; push/email notification received |
| 8 | Sign in as R2 (different rescuer) | Application is **not visible** anywhere; direct API/ID access also denied |
| 9 | As R, move application to In review, then Meeting (or Approved) | Each transition succeeds once; adopter-facing system message is in Arabic with the cat's Arabic name |
| 10 | Kill the app on A; reopen | Session restored without re-OTP; My Applications shows the **updated status in Arabic**; thread shows R's message; push (if enabled) opens this thread |
| 11 | Switch A to English, then back to Arabic | Status/thread fully re-localize both ways; nothing resets or duplicates |
| 12 | Backend check | Database holds exactly one application row and one thread for this adopter/cat; audit trail shows R's status changes with timestamps |

**Result recording:** Pass/Fail per step, screenshots at steps 1, 5, 6, 7, 10, build/device/OS/language matrix, defect IDs for any failure. The milestone must pass on **iOS and Android**, and once more on the **public store build** after launch (§7).

## 5. Real devices, beta, defect management

### 5.1 Device matrix (real hardware, not only simulators)

Minimum: iPhone (current iOS), older iPhone (oldest supported iOS, small screen), Samsung Galaxy (current Android), low-end Android (2–3 GB RAM, common in UAE budget segment), one tablet if tablet layout is claimed. Simulators/emulators for layout sweeps and Arabic string checks; **real devices own** OTP, push, camera/upload, permissions, performance, and the logo canvas. Test on UAE carrier networks (du/e&/Virgin) and Wi-Fi; include one run on throttled 3G.

### 5.2 Beta distribution

- **iOS:** TestFlight — internal group (team) first, then external group (recruited rescuers + adopters, EN and AR speakers) once P0s pass internally. External beta requires Beta App Review: provide demo account + notes (§6.2) from day one.
- **Android:** Google Play internal testing → closed testing track with the same beta cohort. Note Play's production-access requirements for new personal developer accounts (closed-test tester/duration rules) — confirm account type early, it can add weeks (§8).
- Every beta build ships with: version/build number, what changed, known defects, what to test, how to report (in-app feedback + a monitored email/WhatsApp). Crash reporting (e.g. Sentry/Crashlytics) and analytics must be in **before** external beta, with privacy labels updated to match.
- Beta exit: milestone passed by at least one external Arabic-speaking adopter + one rescuer on each platform; no open S1; crash-free sessions ≥99.5% over the beta cohort.

### 5.3 Defect record format

Every defect, no exceptions: **ID · title · severity (S1/S2/S3) · priority · platform + OS · device · app version/build · language (EN/AR) · account/role · environment (staging/prod) · steps to reproduce · expected · actual · evidence (screenshot/video/log) · frequency (always/intermittent/once) · owner · status.** A defect without build + language + steps is returned to the reporter, not guessed at.

### 5.4 Routing & retest policy

- **Routing:** Mobile (client UI/RTL/a11y/permissions), Backend (auth/OTP, scoping/RLS, idempotency, status logic, notifications, storage), Product (copy, policy, missing journey, trust rules like D-04/D-07). QA (Agent 4) triages within one working day; S1s same day to Agent 1.
- **Retest:** fixer states root cause + what changed; QA retests on the **same device/language/build line** where it failed, plus the nearest regression cases (e.g. an idempotency fix re-runs A-03/A-04/A-07 and milestone steps 5–7). S1 fixes get a full P0 sweep before the build is promoted. A defect is closed by QA evidence, never by the fixer's say-so. Reopened defects keep their ID and history.

## 6. Store release checklist

### 6.1 Build & signing
- [ ] Apple Developer Program + Google Play Console accounts confirmed, owned by the correct legal entity (§8); roles/access least-privilege
- [ ] Bundle ID / package name final (e.g. `ae.qitta.app` — decision needed); signing certificates, provisioning, Play App Signing enrolled; keys backed up outside one person's laptop
- [ ] Release builds signed, versioned (marketing version + build number scheme agreed), dSYMs/mapping files uploaded for crash symbolication
- [ ] No demo identity, seed cats, test backdoors, or debug menus in release builds; staging/prod endpoints correctly separated

### 6.2 Listing & review readiness (EN + AR)
- [ ] App name, subtitle/short description, full description, keywords — written natively in Arabic, not machine-translated; rescue-only positioning, no sale/breeder language that could trip policy or mislead
- [ ] Screenshots for required device sizes, **in both languages**, showing real journeys (browse, profile, application, rescuer dashboard); preview video optional
- [ ] Support URL + support email monitored by a named human; privacy policy URL live on qitta.ae in EN + AR; terms live
- [ ] **Review instructions + demo accounts:** adopter and rescuer demo logins that work without UAE OTP (reviewers are outside the UAE — an OTP-only login with no demo path is a classic rejection), plus notes explaining verification, reporting/moderation, and that cats are never sold
- [ ] Age rating questionnaire, content declarations, export compliance, ads declaration (none, if true), target-audience/children declarations answered truthfully

### 6.3 Privacy accuracy (labels vs. reality)
- [ ] Data inventory first: account (name, phone, email), application contents (household, experience), messages, photos, device/push tokens, crash/analytics, approximate location if collected — each mapped to purpose, retention, deletion path
- [ ] Apple privacy labels + Google Data safety form filled **from the inventory**, cross-checked against actual SDKs (analytics/crash/push) — mismatch is both a rejection risk and a trust breach
- [ ] Account deletion in-app (Apple requirement) + data-deletion request path; UGC moderation/reporting/blocking per store policy; consent copy EN+AR
- [ ] UAE PDPL obligations reviewed with the legal entity's details (§8); data residency/processor list (Supabase region, OTP provider, storage) documented

### 6.4 Submission tracking (per platform, one log)
Track for iOS and Android separately: build submitted → review status → reviewer questions/rejection reasons verbatim → fix + resubmit → approval → phased/staged rollout % → full availability, with dates, build numbers, and owner. Use phased release (Apple) / staged rollout (Play) for v1.0; halt criteria agreed in advance (§7).

## 7. Launch verification & incident plan

**Launch day:** install the **public** store build on clean devices (both platforms, EN + AR), run the full milestone (§4) against production with a real rescuer + real cat, verify deep links from WhatsApp/Instagram, push delivery, OTP delivery on du + e&, support inbox receiving, crash/analytics dashboards live. Announce only after this passes.

**Monitoring (first 2 weeks daily, then weekly):** crash-free rate, failed sign-ins/OTP failure rate by carrier, application submission success rate, duplicate-application detector (same adopter+cat), photo-upload failure rate, push delivery, report-queue age, rescuer verification queue age, store reviews/ratings EN+AR. Alert thresholds set before launch; a named human owns each dashboard.

**Incident coordination:** severity ladder (S1: data loss/privacy leak/applications lost or misrouted/auth down · S2: core journey broken for a segment · S3: degraded). On S1/S2: QA/Agent 4 confirms + scopes impact, Agent 1 decides (halt rollout / rollback / hotfix / communicate), Backend/Mobile fix, QA retests per §5.4, corrective release via expedited review (Apple) / staged rollout halt + new build (Play). User communication in EN + AR via in-app notice + support email + store "what's new"; rescuers with pending applications contacted directly if their data was affected. Every incident gets a written post-mortem: timeline, root cause, user impact, fix, regression test added. **Privacy incidents (application seen by wrong person) are treated as S1 even if "only one" — that is the product's core promise.**

**Post-launch owners (roles; names to confirm with Alex):**
| Area | Owner role |
|---|---|
| Release decisions, store submissions, rollout halt | Agent 4 (QA/Release) with Agent 1 approval |
| Crash/OTP/submission monitoring, incident coordination | Agent 4 |
| Backend fixes, data integrity, backups | Backend Lead (Agent 3) |
| Client fixes, store listing assets | Mobile Lead (Agent 2) |
| Rescuer verification, report moderation, support inbox | Operations owner — **needs a named human, not only agents** |
| Product/policy/copy decisions, waivers | Agent 1 (Product & UX) |
| Legal entity, privacy, store accounts | Alex |

## 8. Outstanding issues & decisions/access needed from Alex

**Blockers before any store submission:**
1. **Apple Developer + Google Play accounts** — do they exist? Under what legal entity (personal vs. company)? This decides bundle ID, privacy-label entity, Play closed-testing obligations, and timeline. No accounts confirmed to date.
2. **Real auth decision** — UAE phone OTP (assumed in the milestone) via which provider? Cost per SMS, sender ID registration in the UAE, fallback for reviewers/demo accounts.
3. **Legal entity + privacy details** — who is the data controller, registered address, support email (hello@qitta.ae appears in the preview — is it real and monitored?), privacy policy/terms ownership, PDPL review.
4. **Admin/moderation owner** — who verifies rescuers, checks vet records, and clears reports, in Arabic and English, within what SLA? (D-05; the verified badge is meaningless without this human.)
5. **Trust-policy decisions:** adoption contribution handling (in-app payment or offline?), waitlist policy for reserved cats (D-06), re-apply after decline, thread closure after decline, account/data deletion retention.

**Needed for testing:**
6. **Test devices** — access to the §5.1 matrix or budget for it; at minimum one iPhone + one low-end Android in hand.
7. **UAE test numbers** — 3–4 SIMs/numbers (du + e&) dedicated to QA for OTP testing, plus rescuer/adopter beta recruits (Arabic speakers essential).
8. **Beta cohort** — 5–10 real rescuers willing to list real cats and 10–20 adopters for TestFlight/closed track.

**Known product gaps carried into production planning (from §1.6):** D-01 real identity + authorization, D-02 idempotent applications, D-03 deep links, D-04 working contact, D-05 admin surface, D-07 photo upload + honest vet verification, D-10 notifications/live updates, D-11 bundled fonts. Each needs an owner and a milestone-test update when built; QA will re-review the next build against this list and report defect-by-defect closure.

---

*Next QA action on receipt of the first real (auth + deep-link) build: execute §3 P0s + §4 milestone on both platforms in both languages, and issue a pass/fail report with defect IDs. Until then, the preview verdict stands: demo-ready, not store-ready.*
