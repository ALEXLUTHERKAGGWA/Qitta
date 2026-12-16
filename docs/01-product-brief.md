# Qitta — First-Release Product Brief
**Owner:** Agent 1, Product & UX Lead · **Date:** 2026-12-15 · **Status:** v1 for team build

## 1. What Qitta is
Rescue-only cat adoption for the UAE. "No sales. No breeders. Just second chances."
Tagline: *Small paws. Safe homes. Second chances.* Bilingual English/Arabic (full RTL), mobile-first.
Existing assets: qitta.ae (Next.js public shell, listings/filters/profiles/guides, Supabase planned not connected),
a working Muse app preview (Space slug `qitta`: demo sign-in, favorites, applications, messaging, rescuer
dashboard, interactive logo, full Arabic), interactive logo file `Qitta_Interactive_Logo_2.html`.

**Problem:** UAE rescue cats are rehomed through scattered Instagram/WhatsApp/Facebook posts. Adopters can't
verify rescuers or vet records; rescuers drown in unstructured DMs and can't track applications. Trust and
follow-through are the gap — not listings volume.

**Users**
- **Visitor** — browsing, possibly from a shared link; no account needed to look.
- **Adopter** — UAE resident, wants a rescue cat, needs confidence (verified rescuer, vet records, clear process).
- **Rescuer** — independent rescuer or rescue group; lists cats, reviews applications, manages adoptions.
- **Administrator** (Alex initially) — verifies rescuers, moderates listings/reports, resolves disputes.

## 2. First release: smallest complete service
The loop must close on both sides: **adopter finds a cat and applies → responsible rescuer receives exactly
one application and acts → adopter sees the outcome.** Anything not serving that loop, trust, or launch
compliance is out of v1.

**In v1**
1. Browse/search/filter cats (emirate, age, sex, good-with, indoor, special needs, personality, breed; tabs:
   all / longer-waiting / bonded pairs; sort newest/longest-waiting; name search).
2. Cat profile: gallery, story, health record summary, rescuer card, share (deep link), report concern.
3. Adopter account: sign-in, UAE phone verification at application time, favorites, application form +
   Qitta Promise agreement, application status tracking, messaging with rescuer.
4. Rescuer account: verification before publishing, cat listing CRUD with photos + vet records,
   application inbox, approve/decline (approval reserves cat), messaging.
5. Admin: rescuer verification queue, listing moderation, reports, basic user/cat/application oversight.
6. Content: how it works, adoption checklist, cat-proofing, Promise, FAQ, About, Terms, Privacy, Contact.
7. Full EN + AR parity incl. forms, errors, notifications, emails/SMS.
8. Notifications: application received/status changed/message (push + email; SMS for OTP only in v1).

**Out of v1** (explicit): payments/fees in-app, breeder/seller anything, dogs/other species, in-app video calls,
public comments, ratings/reviews, paid promotion, multi-country. Adoption fee, if any, is rescuer-set,
displayed on profile, settled offline — decision needed (§8).

## 3. Journeys & key decisions
**Visitor:** lands (often shared cat link) → browses/profiles freely → sign-in only when saving, applying,
or messaging. Language toggle persistent; Arabic deep links open in Arabic RTL.
**Adopter:** profile → "I'd love to meet" → sign in → verify UAE mobile (OTP) → application (home, household,
experience, message) + Promise → confirmation with next steps → status tracker → messaging → meeting arranged
in chat → rescuer approves → cat Reserved → agreement signed (in-app acknowledgement v1) → Adopted.
- *Cat becomes unavailable mid-application:* on submit, server re-checks availability. If reserved/adopted:
  application is **not** silently lost — adopter sees clear Arabic/English message, draft preserved, offered
  similar cats + option to message rescuer / join waitlist interest. If already submitted and cat is reserved
  for someone else: status becomes "Cat reserved for another adopter" with empathetic copy + similar cats.
- *Double-tap / retry:* idempotency key per application draft; exactly one application reaches rescuer.
**Rescuer:** sign up → verification (identity + rescue evidence; admin approves) → create listing (draft →
submit → published; eligibility checks: photos, vet basics, location, Promise) → application inbox →
review → approve/decline with message → reserve → mark adopted / return to available.
- *Who can publish:* verified rescuers only. Unverified accounts can draft, cannot publish.
**Admin:** verification queue, report handling, listing takedown, audit trail on status changes.

**Sign-in & verification timing:** browse free; account required to save/message; **phone verification required
before first application submission** (not at signup — reduces abandonment, verifies at moment of trust).
Rescuers verify phone + identity before publishing.

## 4. Prototype assessment
The Muse Space (`qitta`) is the clickable prototype: it already demonstrates listings/filters, profiles,
favorites, application + Promise, messaging, rescuer dashboard, Arabic RTL, interactive-logo hero.
Use it for usability testing and as the visual/UX reference for native build. Known gaps vs v1: demo
identity (no real auth/OTP), sample cats, no admin UI, no push, no deep-link-to-app behavior.
**Usability test script (5 users, mix EN/AR):** "Find a cat in Dubai and start an application";
"Save two cats and find them again"; "As a rescuer, approve an application"; Arabic: same tasks in AR.
Pass: completes without help; note hesitations, revise before native build locks screens.

## 5. First end-to-end milestone — pass criteria
> Adopter opens a shared cat profile **in Arabic**, signs in, verifies a UAE number, submits an application.
> The correct rescuer sees **exactly one** application and updates its status. Adopter closes and reopens
> the app and sees the updated status **in Arabic**.

Pass = all true, on iOS and Android, against staging backend:
1. Deep link opens correct cat, Arabic RTL, no English leakage.
2. Sign-in + OTP to real UAE number succeeds; wrong/expired code errors in Arabic.
3. Submit once (incl. double-tap test) → exactly one application in rescuer inbox, correct cat/rescuer.
4. Rescuer status update → adopter sees it after reopen, in Arabic; notification received.
5. No other adopter/rescuer can see the application (permission test).
Owners: Product defines pass; Mobile + Backend build in parallel; QA runs + records evidence.

## 6. Acceptance criteria (essential workflows)
| Workflow | Pass condition | Owner |
|---|---|---|
| Browse/filter | Filters narrow correctly; counts match; AR labels complete | Mobile |
| Shared profile | Deep link → correct cat, correct language, app-or-web fallback | Mobile/Backend |
| Sign-in/OTP | Valid UAE number verifies; expired/wrong code fails safely, rate-limited | Backend |
| Apply | One application per submit intent (idempotent); availability re-checked server-side | Backend/Mobile |
| Cat unavailable | Clear localized message, draft kept, similar cats offered | Product/Mobile |
| Rescuer inbox | Only own cats' applications visible; approve reserves cat atomically | Backend |
| Messaging | Only application parties can read/write; AR/EN preserved | Backend |
| Permissions | Cross-user access denied at API/RLS level, not just UI | Backend/QA |
| Language | Switch mid-flow keeps data + screen; zero untranslated strings in audit | Mobile/QA |
| Offline/retry | Draft/input preserved; success/failure unambiguous | Mobile |
| Listing publish | Unverified rescuer cannot publish; eligibility checks enforced | Backend |
| Report concern | Report reaches admin queue with context | Backend/Admin |

## 7. Prioritized task list
**P0 — milestone:** API contract + schema/RLS (Backend) · auth/OTP (Backend) · deep link + profile + apply
flow (Mobile) · rescuer inbox/status (Mobile+Backend) · milestone test script (QA) · staging env (Backend).
**P1 — v1 complete:** browse/filters/favorites, listing CRUD + photos, messaging, notifications, admin
verification/moderation, content pages, full AR audit, accessibility pass.
**P2 — launch:** beta (TestFlight/Play), store listings/privacy labels, support channel, monitoring,
backup-restore rehearsal, launch verification on production.
**Post-launch:** prioritize from support reports + funnel abandonment (view→save→apply→approved).

## 8. Decisions needed from Alex
1. Legal entity name/address + privacy/support contact (blocks Terms/Privacy/store).
2. Rescuer verification bar: what evidence (Emirates ID? trade licence? rescue history? references?).
3. Adoption fee policy: displayed? capped? settled offline confirmed?
4. Apple Developer + Google Play accounts (individual vs company — affects store name/trust).
5. Supabase project + code repo access; SMS provider choice/budget; domain email for notifications.
6. Framework preference if any (Mobile agent recommends); app name/bundle ID confirmation.
7. Launch scope: Dubai-only pilot with seeded verified rescuers vs UAE-wide day one (recommend pilot).
8. Admin: Alex solo at launch? Support response-time promise?

## 9. Release blockers (tracked)
Real auth/OTP + RLS (demo identity must not ship) · developer accounts · legal entity/contact ·
rescuer verification process staffed · at least a small set of real verified rescuers + cats ·
privacy/data-safety accuracy · Arabic audit sign-off · backup restore rehearsed.
