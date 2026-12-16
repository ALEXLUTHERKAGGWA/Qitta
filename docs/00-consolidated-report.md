# Qitta Team — Consolidated Report (Agent 1, Product & UX Lead)
2026-12-15. Deliverables: 01-product-brief.md, 02-mobile-plan.md, 03-backend-plan.md, 04-qa-release-plan.md.

## Verdict
Team aligned on one milestone and one architecture: React Native + Expo mobile, Supabase backend
(Postgres + Auth + Storage + RLS), guest browsing, auth at Apply, UAE phone OTP as step-up before
first submission, server-enforced idempotency, full EN/AR parity. Current Muse Space = clickable
prototype; QA verdict: preview PASS as demo, production NOT READY by design (demo identity).

## Conflicts resolved by Agent 1
1. Listing publication: Backend proposed admin approves every listing in v1; Product brief said verified
   rescuers publish. **Resolution: v1 pilot = verified rescuer + admin approval per listing** (trust first,
   small volume); revisit to publish-then-moderate once rescuer base is proven.
2. Auth: email/password + magic link primary; phone OTP is verification step-up, not login. Apple/Google v1.1.
3. Cat reserved only on approval, never on submit; multiple applications per cat; 14-day expiry.
4. One conversation per application; no open DMs v1.
5. Standalone `qitta-mobile` repo (web repo unconfirmed); shared types from Supabase schema.

## Milestone pass criteria
Arabic deep link → correct cat RTL, no English leakage · sign-in + OTP to real UAE number, localized
errors · submit incl. double-tap → exactly one application to correct rescuer · rescuer updates status →
adopter reopens, sees it in Arabic, notified · cross-user permission tests deny access. Both platforms,
staging backend. QA owns evidence; Mobile+Backend build in parallel.

## Critical path / blockers
1. **SMS sender ID**: legal entity + UAE trade licence, registration with e& and du (TDRA), lead time
   days-to-weeks — start now; staging test numbers unblock development.
2. **Supabase + repo access** — nothing real buildable without.
3. **Apple ($99/yr) + Google Play ($25) accounts** — verification days; personal Play accounts face
   12-testers/14-days closed testing; org account needs D-U-N-S. Decide individual vs company.
4. Legal entity/address, privacy/support contact (hello@qitta.ae real?), named verifier/moderator EN+AR.
5. Real verified rescuers + cats for pilot; test devices + UAE numbers (du + e&).

## QA top defects in current preview (must not ship)
S1: claimed-name identity/no ownership checks; no idempotency (duplicates); no deep links.
S2: contact form discards messages; no admin surface; reserved-cat apply lacks waitlist framing;
no photo upload + new listings default vetVerified true (asserts checks that never happened).
13 defects logged D-01–D-13 in 04-qa-release-plan.md.

## Decisions needed from Alex
Legal entity/licence · rescuer verification bar · adoption fee policy · developer accounts individual vs
company · Supabase/repo/SMS access · framework confirmation (RN+Expo; flips if he knows Flutter) ·
app name/bundle ID (ae.qitta.app proposed, permanent) · Dubai pilot vs UAE-wide · admin/support staffing ·
Arabic copy owner · analytics/PDPL posture.
