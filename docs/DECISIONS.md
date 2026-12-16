# Qitta — Decisions

## 2026-12-16 — Email-only registration for v1 (no SMS)

Alex decided: registration by email only for now. No SMS / phone OTP.

- Email + password (or magic link) with email confirmation, via Supabase Auth
  (already enabled on the existing Qitta project).
- Phone number is an unverified contact field on the adoption application,
  so rescuers can reach adopters before approving a meeting.
- Trust gates instead of SMS: manual rescuer verification by admin before
  publishing, admin approval per listing (v1 pilot), reporting/moderation,
  adoption agreement.
- This removes the UAE SMS sender-ID registration (legal entity/trade
  licence, e&/du registration) from the launch critical path.
- Phone OTP may be added later as a step-up before applying once the
  legal-entity/SMS track is sorted. Email-only now does not block that.

## 2026-12-16 — Contact email

kevin@qitta.ae is a real, monitored mailbox (Alex confirmed).
- Kevin is Qitta's moderator/admin. kevin@qitta.ae is the public
  privacy/support contact and app email sender for now (Alex, 2026-12-16).

## 2026-12-16 — Public email hello@qitta.ae

Alex: public contact/sender changed from kevin@qitta.ae to hello@qitta.ae
(alias of Kevin's mailbox at Hostinger). Kevin remains moderator/admin at
kevin@qitta.ae. EMAIL_FROM, QITTA_PRIVACY_EMAIL and Supabase Auth SMTP
sender updated to hello@qitta.ae.

## 2026-12-16 — Cron scheduler live (Supabase pg_cron)

Supabase pg_cron + pg_net (not Vercel Cron; Hobby is daily-only and design
already specified Supabase). Jobs: qitta-notifications */5 -> GET
/api/notifications; qitta-nightly 22:00 UTC (02:00 Dubai) -> GET /api/cron.
Production CRON_SECRET rotated and mirrored in Vault qitta_cron_secret;
qitta_app_origin=https://qitta-steel.vercel.app until DNS cutover, then
update Vault origin to https://qitta.ae. Manual pg_net trigger returned
200 sent:0 (outbox empty).

## 2026-12-16 — Rescuer verification and adoption fees

Alex decided:
- Rescuer verification is manual review by Kevin (moderator/admin).
  Rescuers submit full name, emirate coverage, phone, cats in care, and
  proof: Emirates ID photo OR established rescue social account OR vet
  clinic reference. Unverified rescuers cannot publish; every listing is
  admin-approved in v1.
- Adoption fees are rescuer-set to recover vet costs, shown upfront on
  the cat profile before applying, paid directly adopter -> rescuer at
  handover. Qitta takes no cut in v1. No fee amount is stated in policy.

## 2026-12-16 — DNS cutover to Vercel
qitta.ae apex A -> 76.76.21.21, www CNAME -> cname.vercel-dns.com (308 to apex), TTL 300. Mail/Resend DNS preserved. Cron Vault origin updated to https://qitta.ae. Rollback: apex A 162.159.143.30 + 172.66.3.26, www CNAME qitta.ae.

## 2026-12-16 — Google sign-in OUT for v1

Alex decided: Google sign-in is out for v1; registration stays email-only.
Google button hidden in UI (flag GOOGLE_SIGN_IN_ENABLED=false in
components/auth-forms.tsx, easily re-enabled); Supabase Google provider
remains disabled. Revisit after launch if sign-up friction is a bottleneck.

## 2026-12-16 — Launch

Alex: "flip the switch." QITTA_LAUNCH_APPROVED=true in Vercel Production
(Preview remains false). qitta.ae live with real sign-in/applications.
Kevin admin set-password link sent to kevin@qitta.ae from hello@qitta.ae.
