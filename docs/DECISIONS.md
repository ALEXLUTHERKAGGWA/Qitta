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
