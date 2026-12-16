# Changelog

## 0.5.1

- Keep the account's email language during sign-in. Apply an explicit device language to the UI and write an email preference only after a signed-in toggle.
- Load the catalogue and session together. Fetch agreement clauses when a reader opens an unsigned agreement or the public promise. Share the cat query between route metadata and rendering.
- Add neuter-exception reminders, deduplicate open chat auto-flags, and isolate listings with malformed bond data during maintenance.
- Validate shared contacts from three characters, default blank cancellation reasons, and label incoming and outgoing applications by ownership.

## 0.5.0

- Normalize Arabic-Indic digits before masking contact details. Stage and flag listing copy for admin review.
- Require a session-bound, expiring email code for new account-deletion requests.
- Require the owning rescuer to countersign new agreements before PDF delivery and handover.
- Prepare compatible MOV clips on the device and enforce host-specific upload caps.
- Page the catalogue and admin queues. Use indexed participant joins for workspaces and check-ins.
- Add a nonce-based Content Security Policy, HSTS, contact lookup quotas, and validated pagination cursors.
- Consolidate fresh installations into one baseline. Preserve the six historical migrations and the upgrade path from 0.4.2.
- Separate setup and operations documentation. Provide Vault-backed scheduler SQL and a live-adoption approval gate.

## 0.4.x

- Versioned bilingual terms, PDF font coverage, live health renewals, bounded moderation and maintenance, unread-chat notices, and privacy-safe account deletion retries.
- Hardened terms tables and rescuer permissions, verified document ownership, storage cleanup and upload limits.
- Fixed reminder pagination, post-handover chat, returned-agreement access, conversation reporting, and Arabic locale persistence.

## 0.3.0 and earlier

- Added agreement cancellation and returns, phone and photo compatibility, approval and notification fixes, and the public read-only preview.

The earlier SQL files are in `supabase/upgrade/history/`. See the repository history for earlier release details.
