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
