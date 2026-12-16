# Operations

## Release checks

1. Confirm the legal entity that operates Qitta and its public privacy mailbox and address. Complete the English and Arabic controller disclosures with actual suppliers, processing locations, transfer safeguards, and retention periods. Review the application privacy notice and the agreement with the operator's lawyer. Have them check the exact stored clauses, the two typed names and timestamps, and a sample PDF in each language. Record that approval in the operator's records.
2. Configure a Supabase Auth SMS provider with a confirmed UAE transactional OTP route. Supabase supports Twilio Verify. Ask the provider to confirm service availability and registration for the account before enabling it. Twilio and Vonage both report holds on new UAE alphanumeric Sender ID registration. Test a full phone change and verified application with real e& and du numbers in staging. [Supabase phone Auth](https://supabase.com/docs/guides/auth/phone-login) · [Twilio registration status](https://help.twilio.com/articles/360046382293) · [Vonage UAE restrictions](https://api.support.vonage.com/hc/en-us/articles/204017363-UAE-SMS-Features-and-Restrictions)
3. Verify the Resend sending domain. Test a meeting email, unread chat after handover, the countersigned PDF, and a deletion-code email on staging accounts. Expired codes and codes from another session must fail. The deletion code lasts ten minutes, with five guesses per issue and three issues per hour.
4. Install the schedules below and observe successful HTTP responses. Verify that queued emails drain and the health, media, reminders and retention phases complete. Use the diagnostics below for failures.
5. Use a physical iPhone to test the video steps below. Verify a listing and an agreement in each language on mobile. Enable live adoption after these checks and the operator's sign-off.

The published site can serve its sample catalogue during preparation. Keep real sign-ups disabled in the Auth project until launch approval. Use test identities in a separate staging project.

## Scheduling

Supabase Cron can call the app independently of its hosting plan. Enable `pg_cron` and `pg_net` in the Supabase project. In Vault, create two secrets named `qitta_app_origin` and `qitta_cron_secret`. Set the first to the public HTTPS origin and the second to the host's `CRON_SECRET`. Run [schedule.sql](../supabase/operations/schedule.sql) in the SQL editor as the project operator.

| Job                   | UAE time                            | App route                |
| --------------------- | ----------------------------------- | ------------------------ |
| `qitta-notifications` | Every five minutes                  | `GET /api/notifications` |
| `qitta-nightly`       | 02:00 daily, scheduled at 22:00 UTC | `GET /api/cron`          |

Cron job history confirms submission. Check `net._http_response` for the HTTP response status and `email_outbox` for actual delivery. Avoid running a second scheduler for the same jobs. [Supabase Cron](https://supabase.com/docs/guides/cron) · [HTTP calls and Vault](https://supabase.com/docs/guides/functions/schedule-functions)

- Review `email_outbox.last_error`, `next_attempt_at`, and `attempts` if mail stalls. Resend failures back off between attempts.
- Inspect `maintenance_state` and `maintenance_failures` when a phase stops. Five-minute runs resume unfinished pages. A corrupt health record is paused and flagged.
- Review unfinished `account_deletions` and `storage_cleanup_jobs` for retries. Audit exports and agreement retention must follow the approved privacy notice.

## Video and images

The listing form accepts clips up to 20 seconds. On a supported browser, it plays iPhone MOV and records a muted, compressed MP4 from the video frames. This discards the source container metadata and audio. It keeps small MP4 files as MP4. The upload endpoint scrubs supported metadata and stores the result in the listing's media folder. The MP4 request limit is 16 MiB on Sites and 4 MiB on Vercel. The browser compresses MP4s above the host cap where its encoder supports conversion. [Vercel body limit](https://vercel.com/docs/errors/function_payload_too_large)

On a physical iPhone, try a 10 to 20 second portrait clip from Camera in both High Efficiency and Most Compatible modes. In Safari, select the MOV from Photos and keep the tab open while it converts. Submit the staging listing, open the resulting clip on an iPhone and Android or desktop Chrome, and verify orientation, duration, and that the uploaded file has no location metadata. Test a clip longer than 20 seconds and a device that cannot convert. For the fallback, export H.264 MP4 or use Camera → Formats → Most Compatible. [Apple camera formats](https://support.apple.com/en-bh/116944)

Cat photos are re-encoded to WebP or JPEG and scrubbed on the server. Vet documents stay private. The upload registry binds public listing media to the uploader and the cat. Opted-in WhatsApp numbers require a signed-in lookup, capped at 20 successful lookups per UTC hour and 60 per UTC day.

## Moderation and retention

Copy edits and renewals to verified live or reserved listings are staged. The previously approved text and health records stay public while valid. Review the proposal and the entire bonded pair. Possible contact details are masked in staged text and reservation wording is flagged for moderation. Handover needs verified current health records and both signatures for new agreements. Older PDFs remain available under their original terms and hash. A return retains the original signed PDF and the return date.

Applicants can export data or verify account deletion in Account & privacy. The service anonymizes deleted accounts while retaining the other party's agreement record. Declined and withdrawn applications are scheduled for purge after six months. The operator supplies the remaining retention and transfer disclosures. [UAE personal data protection law](https://www.uaelegislation.gov.ae/en/legislations/1972/download)
