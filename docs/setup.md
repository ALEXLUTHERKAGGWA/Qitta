# Setup

## Local development

Use Node.js 22.13 or newer and the pnpm version in `package.json`.

```sh
corepack enable
pnpm install
cp .env.example .env.local
pnpm dev:next
```

For a demo, start without Supabase values. For local Auth and Storage, run `supabase start` and `supabase db reset`, and configure the returned local project keys. The seed contains fictional listings and accounts without passwords. Create real test sign-ins separately. Apply the seed only to a development project.

Run `pnpm test`, `pnpm typecheck`, and `pnpm build:next` to check the standard Next.js build. The Sites checkout uses `pnpm dev` and `pnpm build` for its Worker build. It keeps Supabase as the backend.

## Database

| Database state | SQL to apply |
| --- | --- |
| Fresh Supabase project | Apply the baseline, review follow-ups and public sitemap migrations in `supabase/migrations/` in filename order, or run `supabase db push` with the fresh project linked. |
| Existing 0.5.1 database with review follow-ups | Apply `supabase/migrations/20261130085730_public_sitemap.sql` if it is outstanding. |
| Existing 0.5.0 database with the baseline | Apply `supabase/migrations/202611090001_review_followups.sql`, then the public sitemap migration. |
| Existing 0.4.2 database | Apply `supabase/upgrade/202611080002_upgrade_from_v042.sql`, then the review follow-ups and public sitemap migrations. |
| Earlier release | Apply the outstanding archived migrations in filename order to reach 0.4.2, then follow its upgrade path. |

The baseline contains the current schema, functions, permissions, RLS, Storage and Realtime configuration. Historical files in `supabase/upgrade/history/` are preserved for older installations. For an existing installation with CLI migration tracking, reconcile the CLI history in staging before resuming future CLI pushes. Use the upgrade SQL for that installation.

Create the operator account through Supabase Auth and promote the exact user UUID via the SQL editor.

```sql
UPDATE public.profiles SET role = 'admin' WHERE id = 'YOUR_OPERATOR_UUID';
```

Rescuers apply through the app and require admin approval. The approved rescuer owns the listing and its private vet documents. Adopter applications, messages, agreements, and check-ins are scoped to the parties and admins.

## Environment

| Variable                                                     | Purpose                                                                                |
| ------------------------------------------------------------ | -------------------------------------------------------------------------------------- |
| `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_ANON_KEY`  | Supabase project URL and public key                                                    |
| `SUPABASE_SERVICE_ROLE_KEY`                                  | Server-side mutations and private files                                                |
| `NEXT_PUBLIC_APP_URL`                                        | Canonical public HTTPS origin                                                          |
| `NEXT_PUBLIC_TURNSTILE_SITE_KEY`, `TURNSTILE_SECRET_KEY`     | Browser widget and server verification                                                 |
| `RESEND_API_KEY`, `EMAIL_FROM`                               | Transactional email and account-deletion codes                                         |
| `CRON_SECRET`                                                | Random secret of at least 32 characters shared with the scheduler                      |
| `ACCOUNT_DELETION_SECRET`                                    | Separate random secret of at least 32 characters for deletion-code hashes              |
| `QITTA_CONTROLLER_NAME`, `QITTA_PRIVACY_EMAIL`               | Operator's public legal identity and privacy contact                                   |
| `QITTA_CONTROLLER_ADDRESS_EN`, `QITTA_CONTROLLER_ADDRESS_AR` | Public controller address in both languages                                            |
| `QITTA_PROCESSING_NOTICE_EN`, `QITTA_PROCESSING_NOTICE_AR`   | Approved bilingual provider, processing-location, safeguard, and retention disclosures |
| `QITTA_LAUNCH_APPROVED`                                      | Set to `true` after the launch checks and operator approval                            |

Set credentials as server secrets. Only the project URL, public key, Turnstile site key, and published controller details appear in browser configuration. The app requires a complete controller disclosure, the launch flag, and the server email and deletion configuration for live adoption.

## Hosting and Auth

On Vercel, import the repository and use the Next.js settings in `vercel.json`. On Sites, use the tracked hosting configuration and the Worker build. Set the same server variables on the selected host.

In Supabase Auth, enable confirmed email accounts, configure Google, and set the production Site URL. Allow the exact site root and the password recovery URL ending in `/?auth=recovery`. Allow their localhost equivalents in development. The Google callback restores a cat link in the originating tab. Configure Turnstile both in Supabase Auth and the app and allow the public hostname. Registration is email-only for v1 (no SMS or phone OTP); adopters need a confirmed email before their first application, and may add an optional contact phone to their profile. See [Supabase Auth redirects](https://supabase.com/docs/guides/auth/redirect-urls) and the [launch runbook](operations.md).
