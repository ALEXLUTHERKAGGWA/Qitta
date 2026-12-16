# Qitta — Backend & Integrations Plan (Agent 3)

**Owner:** Agent 3, Backend & Integrations · **Reports to:** Agent 1, Product & UX Lead
**Date:** 2026-12-15 · **Status:** Design proposal — no Supabase project or repo access yet
**Scope:** Real backend behind qitta.ae (Next.js, EN/AR) and the mobile app, replacing the
demo identity in the Muse preview artifact (`qitta`). Demo sign-in is spoofable and must
never be pointed at production data.

---

## 0. Decisions I need from Alex / Agent 1 (blockers flagged 🔴)

| # | Decision / access | Why it blocks | My recommendation |
|---|---|---|---|
| 1 🔴 | Supabase organisation + project access (invite as developer, or Alex creates org and shares project refs) | Nothing can be built/tested against real RLS/Auth/Storage without it | Alex owns the org; team gets Developer role; Alex keeps Owner + billing |
| 2 🔴 | Code repo access (qitta.ae Next.js repo + future mobile repo) | Migrations, Edge Functions, and API types must live in version control | Monorepo or `qitta-web` + `qitta-mobile` + shared `supabase/` migrations folder in web repo |
| 3 🔴 | Legal entity + UAE trade licence for SMS sender ID | UAE alphanumeric sender IDs must be registered with **both** e& and du, tied to a verified business entity (see §9.1). No licence → no branded `QITTA` sender ID, OTP delivery at risk | Confirm whether Qitta has / will get a trade licence; if not, launch OTP via a provider's pre-registered route and accept generic sender, or delay phone OTP |
| 4 🔴 | SMS provider account (Twilio / Unifonic / Message Central / Vonage) | Supabase phone auth needs a configured provider; sender-ID registration lead time is days–weeks | Start registration immediately once entity is known — it is on the critical path (§9.1) |
| 5 | Who can publish a listing? | Determines moderation queue + RLS | **Verified rescuers only, and admin approves each listing in v1** (relax to auto-publish after N approved listings later) |
| 6 | Rescuer verification standard | Determines `rescuer_verifications` evidence fields | Individual: Emirates ID + phone + home-visit/video check. Organisation: trade licence / charity permit + named contact. Admin decides; no self-serve approval |
| 7 | Is phone verification required to *submit* an application, or only to message? | Milestone assumes verify-before-submit | Required before submit (anti-spam, rescuer trust); browsing/favourites need no phone |
| 8 | Sign-in methods for v1 | Auth config + app UI | Email+password and email magic link; Apple/Google in v1.1. Phone is a *verification step-up*, not the primary login (SIM recycling, OTP cost, account-recovery risk) |
| 9 | Domain email (e.g. `hello@qitta.ae`, `no-reply@qitta.ae`) + DNS access | Transactional email SPF/DKIM/DMARC | Resend or Postmark on `qitta.ae` subdomain `mail.qitta.ae` |
| 10 | Data residency / PDPL stance | Supabase region choice is hard to change later | Pick closest region to UAE at project creation (e.g. Mumbai `ap-south-1` or Frankfurt if EU-style compliance preferred); confirm privacy page wording matches. UAE PDPL: phone numbers are personal data — minimise, document lawful basis |
| 11 | Application expiry + reservation policy | State machine (§3.3) | Applications auto-expire after 14 days in `submitted/under_review` with reminders; cat becomes `reserved` only when a rescuer **approves** an application, never on submit |
| 12 | Messaging open point | Spam / safeguarding | One conversation per application, opens when application is submitted; no open DMs to rescuers from browsers in v1 |

Everything below assumes the recommendations above. Where a decision flips, the schema
survives; only policy/config changes.

---

## 1. Architecture at a glance

```
Mobile app (iOS/Android) ──┐
qitta.ae (Next.js) ────────┼─► Supabase (per environment: dev / staging / prod)
Admin web (Next.js route) ─┘     ├─ Auth (email/password, magic link, phone OTP step-up)
                                 ├─ Postgres + Row Level Security  ← authorisation lives here
                                 ├─ PostgREST (tables/views) + RPC (SECURITY DEFINER functions)
                                 ├─ Storage (public cat photos; private documents)
                                 ├─ Realtime (messages, application status) — RLS-filtered
                                 └─ Edge Functions (server-only logic, service-role key)
                                        ├─ SMS provider (OTP via Supabase Auth hook / provider)
                                        ├─ Email (Resend/Postmark)
                                        ├─ Push (FCM + APNs via FCM)
                                        └─ Image moderation / virus scan hooks (v1.1)
```

**Non-negotiable key rules**

1. Client apps ship only the **publishable (anon) key** + the user's JWT. That key is
   public by design; **RLS is the security boundary**, not key secrecy.
2. **Service-role key is server-only**: Edge Functions / Next.js server env / CI secrets.
   Never in mobile bundles, never in `NEXT_PUBLIC_*`, never in git. It bypasses RLS, so
   every use is wrapped in an Edge Function that re-checks the caller's identity/role.
3. Authorisation is enforced in Postgres (RLS + constraints + RPC checks), never only in
   UI. The client may hide a button; the database must still refuse the write.
4. All multi-step business rules (submit application, approve, publish) go through
   **RPC functions / Edge Functions**, not raw table inserts from the client.
5. Every table has RLS enabled. A table without a policy = deny-all, which is the safe
   default for new tables.

---

## 2. Identity, roles, permissions

### 2.1 Roles

| Role | How granted | Capabilities |
|---|---|---|
| `visitor` (anon) | No account | Read published cats, public rescuer profile, happy tails |
| `adopter` | Default on sign-up | Favourites, submit/withdraw own applications, message on own applications, report listings |
| `rescuer` | Admin approves `rescuer_verifications` | Everything adopter can, plus: create/edit own cat listings, review applications for own cats, upload vet records |
| `admin` | Set by Alex in DB (`admin_users`) + `app_metadata.role='admin'` | Verify rescuers, approve/reject listings, moderate reports, view all applications, manage happy tails, break-glass data access (audited) |

- A user is one `auth.users` row; adopter/rescuer are **capabilities**, not separate
  accounts (a rescuer may also adopt). `profiles.roles text[]` is a denormalised cache;
  the source of truth is `rescuer_profiles.status='verified'` and `admin_users`.
- Role claims go in **`app_metadata`** (server-set only). Never trust `user_metadata`
  for authorisation — users can edit it.
- Helper SQL functions used by every policy: `auth.uid()`, `public.is_admin()`,
  `public.is_verified_rescuer()`, `public.owns_cat(cat_id)`,
  `public.is_application_party(application_id)`. All `SECURITY DEFINER`, `search_path`
  pinned, execute granted to `authenticated`/`anon` as needed.

### 2.2 Sign-in, recovery, phone verification

1. **Sign up / sign in:** email+password (min 10 chars, breached-password check if
   enabled) or magic link. Email confirmation required before submitting an application.
2. **Recovery:** Supabase password-reset email (branded EN/AR templates, §9.2); reset
   link single-use, short expiry; changing email requires re-confirmation on both
   addresses; changing phone requires OTP on the **new** number.
3. **Phone OTP (UAE):**
   - Input normalised to E.164 (`+9715XXXXXXXX`); reject non-UAE numbers in v1 with a
     clear EN/AR error (`PHONE_NOT_UAE`) unless Product decides otherwise.
   - 6-digit code, 10-minute expiry, max 5 verify attempts, resend cooldown 60s,
     max 5 sends/hour/number and per-IP/per-account caps (Supabase Auth rate limits +
     Edge Function counter) — OTP pumping is a real cost/fraud vector (§9.1).
   - Implemented via Supabase Auth phone provider **or** a custom Send-SMS auth hook
     calling our chosen provider (preferred if we need a UAE-registered sender ID and
     Arabic templates under our control).
   - Success sets `profiles.phone_e164`, `phone_verified_at`. One verified phone per
     account; a phone already verified on another account → `PHONE_ALREADY_IN_USE`
     (support flow to release after identity check; prevents ban evasion).
   - Arabic OTP template must fit UCS-2 segment limits (70 chars/segment) — keep the
     Arabic template to one segment where possible; test on e& and du numbers (§9.4).
4. **Session:** Supabase JWT access token (1h) + refresh rotation. Mobile stores tokens
   in Keychain/Keystore (secure storage), never AsyncStorage/plain prefs. Sign-out
   revokes refresh token. Admin accounts: MFA (TOTP) required.
5. **Account deletion:** in-app request → 30-day grace → anonymise profile, delete
   storage objects, retain application/audit records in anonymised form where legally
   needed (PDPL + app-store requirements). Admin can expedite.

---

## 3. Data design

Conventions: `id uuid PK default gen_random_uuid()`, `created_at/updated_at timestamptz`
(`updated_at` via trigger), soft-delete via `deleted_at` where history matters, enums as
Postgres `enum` types (or `text + CHECK` where values will evolve — prefer CHECK for
status fields we may extend), all FKs `ON DELETE RESTRICT` unless noted, money/fees in
`integer` fils if ever needed (no payments in v1).

### 3.1 Tables

**`profiles`** — 1:1 with `auth.users`
`id uuid PK FK auth.users`, `display_name text`, `locale text CHECK (locale IN ('en','ar')) default 'en'`,
`phone_e164 text UNIQUE`, `phone_verified_at timestamptz`, `emirate text` (Dubai/Abu Dhabi/…),
`avatar_path text`, `status text CHECK IN ('active','suspended','deleted') default 'active'`,
`roles text[] default '{adopter}'` (cache only), timestamps.
*Private fields (phone, email) never exposed via public views.*

**`rescuer_profiles`**
`id uuid PK`, `user_id uuid UNIQUE FK profiles`, `kind text CHECK IN ('individual','organisation')`,
`display_name_en/ar text`, `bio_en/ar text`, `emirate text`, `logo_path text`,
`status text CHECK IN ('pending','verified','suspended','rejected') default 'pending'`,
`verified_at`, `verified_by uuid FK profiles`, timestamps.

**`rescuer_verifications`** (evidence; admin-only)
`id`, `rescuer_id FK`, `evidence_type text` (`emirates_id`,`trade_licence`,`charity_permit`,`video_check`,`reference`),
`document_path text` (private bucket), `notes text`, `reviewed_by`, `reviewed_at`,
`decision text CHECK IN ('pending','approved','rejected')`, timestamps.
*Emirates ID numbers are never stored in plaintext columns — document image in private
storage + last-4 only if Product insists.*

**`cats`**
`id`, `rescuer_id FK rescuer_profiles`, `slug text UNIQUE` (shareable URL, e.g. `milo-dubai-8f3k`),
`name_en text NOT NULL`, `name_ar text`, `description_en/ar text`,
`sex CHECK IN ('male','female','unknown')`, `age_months int CHECK >=0`, `age_approx bool`,
`breed_en/ar text`, `colour_en/ar text`, `size CHECK IN ('small','medium','large')`,
`emirate text`, `area text` (coarse only — never exact address),
`vaccinated bool`, `neutered bool`, `microchipped bool`, `good_with_children/cats/dogs text CHECK IN ('yes','no','unknown')`,
`special_needs_en/ar text`, `adoption_fee_aed int` (nullable; 0 = free; display only in v1),
`status text CHECK IN ('draft','pending_review','published','reserved','adopted','withdrawn','rejected') default 'draft'`,
`published_at`, `reserved_application_id uuid FK applications` (nullable),
`version int NOT NULL default 1` (optimistic concurrency), timestamps, `deleted_at`.
Indexes: `(status, published_at DESC)`, `(rescuer_id, status)`, GIN trigram on names for search.

**`cat_photos`**
`id`, `cat_id FK ON DELETE CASCADE`, `storage_path text`, `sort_order int`,
`is_cover bool`, `width/height int`, `moderation_status CHECK IN ('pending','approved','rejected')`,
timestamps. Constraint: exactly one cover per cat (partial unique index).
Min 1 approved photo required to publish (enforced in publish RPC, §5).

**`cat_documents`** (vet records — private by default)
`id`, `cat_id FK`, `uploaded_by FK profiles`, `doc_type CHECK IN ('vaccination','vet_report','microchip','neuter_certificate','other')`,
`storage_path text` (private bucket), `visibility CHECK IN ('rescuer_only','share_on_approval','shared') default 'rescuer_only'`,
`shared_with_application_id uuid FK applications` (nullable), timestamps.
Rules in §4.2.

**`applications`**
`id`, `cat_id FK cats`, `adopter_id FK profiles`, `rescuer_id FK rescuer_profiles`
(denormalised from cat at submit time — the reviewer even if cat later transfers),
`status CHECK IN ('submitted','under_review','meet_scheduled','approved','rejected','withdrawn','expired') default 'submitted'`,
`answers jsonb NOT NULL` (versioned questionnaire: `{"schema_version":1, ...}` — home type,
household, experience, other pets, indoor/outdoor, consent flags),
`message_to_rescuer text`, `idempotency_key text NOT NULL`,
`status_reason text` (rescuer rejection reason category, shown to adopter),
`submitted_at`, `decided_at`, `expires_at`, `version int default 1`, timestamps.
Constraints:
- `UNIQUE (adopter_id, idempotency_key)` — retry/double-tap returns the same row (§6).
- Partial unique index: one **active** application per adopter+cat:
  `UNIQUE (adopter_id, cat_id) WHERE status IN ('submitted','under_review','meet_scheduled')`.
- `CHECK (adopter_id <> rescuer's user_id)` enforced in RPC (no applying to own cat).

**`application_status_history`** (append-only audit)
`id`, `application_id FK`, `from_status`, `to_status`, `actor_id FK profiles`,
`reason text`, `created_at`. Written by RPC/trigger only; no client writes.

**`favourites`**
`user_id FK profiles`, `cat_id FK cats`, `created_at`, PK `(user_id, cat_id)`.
Idempotent by PK — double-tap favourite is a no-op upsert.

**`conversations`** — one per application
`id`, `application_id uuid UNIQUE FK`, `adopter_id`, `rescuer_user_id`, `last_message_at`,
`adopter_last_read_at`, `rescuer_last_read_at`, timestamps.

**`messages`**
`id`, `conversation_id FK`, `sender_id FK profiles`, `body text CHECK (char_length <= 4000)`,
`attachment_path text` (private bucket, nullable), `client_message_id text NOT NULL`,
`created_at`, `deleted_at`.
Constraint: `UNIQUE (conversation_id, sender_id, client_message_id)` — retry-safe sends.

**`notifications`** (in-app inbox + delivery log)
`id`, `user_id FK`, `type text` (`application_submitted`,`application_status_changed`,
`message_received`,`listing_approved`,`listing_rejected`,`cat_reserved`,`application_expiring`),
`payload jsonb` (ids + locale-resolved keys, not rendered text), `read_at`, `created_at`.
Plus **`notification_outbox`** for email/push: `id`, `notification_id FK`, `channel CHECK IN ('email','push','sms')`,
`status CHECK IN ('pending','sent','failed','skipped')`, `attempts int`, `last_error text`,
`dedupe_key text UNIQUE`, timestamps. Worker = Edge Function on cron / pg_cron + queue.

**`device_tokens`** (push)
`id`, `user_id FK`, `platform CHECK IN ('ios','android','web')`, `token text UNIQUE`,
`locale text`, `last_seen_at`, timestamps. Deleted on sign-out / provider `NotRegistered`.

**`reports`** (trust & safety)
`id`, `reporter_id FK profiles` (nullable for anon web report with email), `target_type CHECK IN ('cat','rescuer','message','user')`,
`target_id uuid`, `reason CHECK IN ('scam','animal_welfare','inappropriate','duplicate','other')`,
`details text`, `status CHECK IN ('open','reviewing','actioned','dismissed') default 'open'`,
`reviewed_by`, `reviewed_at`, timestamps.

**`happy_tails`**
`id`, `cat_id FK` (nullable if cat record removed), `adopter_id FK` (nullable),
`title_en/ar`, `story_en/ar`, `photo_path`, `status CHECK IN ('draft','pending_review','published','rejected')`,
`consent_confirmed bool NOT NULL default false`, `published_at`, timestamps.
Publish requires adopter consent flag + admin approval.

**`admin_users`** — `user_id PK FK profiles`, `granted_by`, `created_at`.
**`audit_log`** — `id`, `actor_id`, `action text`, `target_type`, `target_id`,
`metadata jsonb`, `created_at`. Written by RPCs/Edge Functions for admin + sensitive actions.
**`idempotency_keys`** — generic store for non-application mutations:
`key text`, `user_id`, `endpoint text`, `request_hash text`, `response jsonb`,
`created_at`, PK `(user_id, endpoint, key)`, TTL cleanup after 24h.
**`app_config`** — `key PK`, `value jsonb` (min app version, feature flags, questionnaire
version) readable by anon, writable by admin only. Lets us force-upgrade old apps (§10.4).

### 3.2 Public views (what visitors actually read)

- `public_cats` view: published/reserved cats only, public columns only (no rescuer
  user_id, no internal notes), joined cover photo + rescuer display name/emirate.
  Reserved cats stay visible with a "Reserved" badge; adopted cats leave listings
  (profile URL shows "adopted" state, good for shared links).
- `public_rescuers` view: verified rescuers, public fields only.
- Views run with `security_invoker = true` where possible, or are the *only* anon-readable
  surface with base tables locked down. Either way: anon never queries `cats` directly
  for anything beyond what the view exposes — test this explicitly (§11).

### 3.3 State machines

**Cat:** `draft → pending_review → published → reserved → adopted`;
`pending_review → rejected → draft` (edit & resubmit); `published → withdrawn`;
`reserved → published` (reservation falls through, application back to `under_review`
or `rejected` with reason). Only RPCs transition status; direct client `UPDATE status`
is denied by RLS/column privileges.

**Application:** `submitted → under_review → meet_scheduled → approved | rejected`;
`submitted|under_review|meet_scheduled → withdrawn` (adopter) / `expired` (system, 14d);
`approved` is terminal for the application and moves the cat to `reserved`;
handover confirmation (rescuer or admin) moves cat `reserved → adopted` and closes
other active applications for that cat as `rejected` with reason `cat_adopted`
(notified, §5.3). Invalid transitions return `INVALID_STATE_TRANSITION` — enforced in
RPC with `SELECT … FOR UPDATE`, not by trusting the client.

---

## 4. RLS policy matrix

Legend: ✅ allowed (scoped as noted) · ❌ denied · RPC = only via RPC/Edge Function (§5).
All policies are per-operation (`SELECT/INSERT/UPDATE/DELETE`); `service_role` bypasses
RLS and is therefore never exposed to clients (§1).

| Table | Visitor (anon) | Adopter | Rescuer (verified) | Admin |
|---|---|---|---|---|
| `profiles` | ❌ (public name via views only) | SELECT/UPDATE own row; cannot change `roles/status/phone_verified_at` (column-level grants + trigger) | Same as adopter | SELECT all; UPDATE status/roles |
| `rescuer_profiles` | SELECT via `public_rescuers` (verified only) | INSERT own (status forced `pending`); SELECT/UPDATE own (cannot set own `status='verified'`) | Same; UPDATE public fields | SELECT/UPDATE all incl. verify/suspend |
| `rescuer_verifications` | ❌ | INSERT/SELECT own evidence | Same | SELECT/UPDATE all (decision) |
| `cats` | SELECT via `public_cats` only | SELECT published/reserved | INSERT own (`rescuer_id` = own, status forced `draft`); UPDATE own draft/rejected/published fields — **not** `status`, `reserved_application_id`; DELETE own draft only (soft) | SELECT/UPDATE all; approve/reject via RPC |
| `cat_photos` | SELECT approved photos of published cats (public bucket URLs) | ❌ | INSERT/UPDATE/DELETE own cats' photos; cannot set `moderation_status='approved'` for self in v1 | All |
| `cat_documents` | ❌ | SELECT only if `visibility='shared'` **and** shared with own approved application (§4.2) | INSERT/SELECT/UPDATE/DELETE own cats' docs; set sharing | SELECT all (audited) |
| `applications` | ❌ | INSERT via RPC only; SELECT own; UPDATE via RPC only (withdraw) | SELECT where `rescuer_id` = own; status changes via RPC only | SELECT all; intervene via RPC |
| `application_status_history` | ❌ | SELECT own applications' history | SELECT own cats' applications' history | SELECT all. INSERT: nobody (RPC/trigger only) |
| `favourites` | ❌ | SELECT/INSERT/DELETE own | Same (as adopter) | ❌ (no need) |
| `conversations` | ❌ | SELECT own (party check) | SELECT own (party check) | SELECT all (moderation, audited) |
| `messages` | ❌ | SELECT/INSERT in own conversations; UPDATE own `deleted_at` only | Same | SELECT all (audited); DELETE for moderation |
| `notifications` | ❌ | SELECT own; UPDATE own `read_at` only | Same | SELECT all |
| `notification_outbox` | ❌ | ❌ | ❌ | SELECT (debug); writes by worker only |
| `device_tokens` | ❌ | SELECT/INSERT/DELETE own | Same | ❌ |
| `reports` | INSERT (web, rate-limited, captcha) | INSERT; SELECT own | INSERT; SELECT own | SELECT/UPDATE all |
| `happy_tails` | SELECT published | INSERT own story (status `pending_review`); SELECT own + published | Same | UPDATE all (approve/publish) |
| `admin_users`, `audit_log`, `idempotency_keys` | ❌ | ❌ | ❌ | SELECT (`audit_log`); writes server-only |
| `app_config` | SELECT | SELECT | SELECT | UPDATE |

### 4.1 Worked examples (the rules that must never leak)

- Adopter A querying `applications` gets only `adopter_id = auth.uid()` rows — including
  via Realtime, counts, and joins. Knowing another application's UUID returns 0 rows
  (not 403-with-details), so existence isn't leaked.
- Rescuer R sees applications only where `applications.rescuer_id = R.id`. A rescuer
  who is also an adopter sees their own submitted applications under the adopter policy
  and received ones under the rescuer policy — two separate, both-scoped paths.
- Suspended profile (`status='suspended'`): policies include
  `AND public.is_active_user()` on writes; reads of own data still allowed so they can
  appeal/export.

### 4.2 Private vet records — explicit rules

1. Default `rescuer_only`: only the owning rescuer and admin can read the row **and**
   get a signed storage URL. Adopters cannot enumerate document existence.
2. `share_on_approval`: when an application for that cat is approved, an RPC flips
   those docs to `shared` with `shared_with_application_id` = that application.
3. `shared`: readable only by that application's adopter (+ rescuer + admin). If the
   approval is reversed, RPC un-shares. Signed URLs expire in 15 minutes; no public
   bucket, no guessable paths (`{cat_id}/{uuid}.{ext}`).
4. Public listing shows only summary booleans (`vaccinated`, `neutered`,
   `microchipped`) — never document contents, vet clinic details, or microchip number.
   Microchip number is revealed to the adopter only post-adoption via shared doc.

---

## 5. API / RPC contract (what Mobile + Web must handle)

Transport: Supabase PostgREST for simple scoped reads/writes (favourites, profile,
listings), RPC (`POST /rest/v1/rpc/<fn>`) for every business rule, Edge Functions for
anything needing secrets (push/email dispatch is internal; no client-facing function
needs service-role except account deletion + signed-URL brokering if RLS storage
policies prove insufficient).

### 5.1 Conventions

- **Auth header:** `Authorization: Bearer <user JWT>`; anon key as `apikey` header.
  No JWT = visitor.
- **Locale:** client sends `Accept-Language: en|ar` (or `x-qitta-locale`); server
  returns both `*_en`/`*_ar` fields for content and a localised `message` for errors.
  UI strings are the client's job; **status values are always English enum codes** —
  Mobile maps codes → Arabic labels. Never parse display text.
- **Pagination:** cursor-based (`?cursor=<created_at,id>&limit=20`, max 50) on lists;
  response `{ "data": [...], "next_cursor": "...|null" }`. Offset pagination is banned
  on feeds (duplicates under inserts).
- **Timestamps:** ISO-8601 UTC. Client renders Asia/Dubai.
- **Versioning:** additive changes only within v1 (new fields, new enum values at the
  end — clients must ignore unknown fields and render unknown statuses generically).
  Breaking change = new RPC name (`submit_application_v2`) + `app_config.min_app_version`
  gate (§10.4). Mobile sends `x-app-version` + `x-platform` on every request.
- **Idempotency:** every mutating RPC accepts `idempotency_key` (client-generated UUID,
  one per user intent, reused on retry). See §6.

### 5.2 Error shape (single shape everywhere)

```json
{ "error": { "code": "CAT_NOT_AVAILABLE",
             "message_en": "This cat is no longer available.",
             "message_ar": "هذه القطة لم تعد متاحة.",
             "details": { "cat_status": "reserved" },
             "request_id": "req_01J…" } }
```

HTTP mapping: 400 validation · 401 unauthenticated · 403 forbidden/not-verified ·
404 not found (also used for RLS-hidden rows) · 409 conflict (duplicate/idempotency/
state) · 422 business rule · 429 rate limit (with `Retry-After`) · 500 unexpected
(generic message, `request_id` for support).

**Error codes Mobile must handle explicitly (v1):**
`UNAUTHENTICATED`, `EMAIL_NOT_CONFIRMED`, `PHONE_NOT_VERIFIED`, `PHONE_NOT_UAE`,
`PHONE_ALREADY_IN_USE`, `OTP_INVALID`, `OTP_EXPIRED`, `OTP_RATE_LIMITED`,
`RESCUER_NOT_VERIFIED`, `LISTING_NOT_ELIGIBLE` (details list missing fields),
`CAT_NOT_AVAILABLE`, `APPLICATION_ALREADY_EXISTS` (details: existing application id),
`APPLICATION_CLOSED`, `INVALID_STATE_TRANSITION`, `VERSION_CONFLICT` (stale edit),
`VALIDATION_ERROR` (details: per-field codes), `RATE_LIMITED`, `ACCOUNT_SUSPENDED`,
`APP_UPGRADE_REQUIRED`.

### 5.3 Milestone + v1 endpoints

Reads (PostgREST, RLS-scoped):
- `GET public_cats?slug=eq.<slug>` — shared-link profile (anon OK, EN+AR fields).
- `GET public_cats` with filters: `emirate, sex, age band, good_with_*, vaccinated…`
  + cursor pagination; full-text/trigram search RPC `search_cats(q, filters, cursor)`.
- `GET applications` (own / received, by role policy), `GET applications?id=eq.…`
  with embedded `cat`, `status_history`.
- `GET conversations`, `GET messages?conversation_id=…` + Realtime subscription
  (RLS-filtered) with polling fallback.
- `GET notifications`, `PATCH notifications` (mark read), favourites CRUD.

Mutations (RPC unless noted):
- `submit_application(cat_id, answers, message, idempotency_key)` → `201 {application}`
  or `200` same body on idempotent replay; errors per §5.2/§6. Side effects (same
  transaction): conversation created, history row, rescuer notification + outbox rows.
- `withdraw_application(application_id, idempotency_key)`
- `update_application_status(application_id, new_status, reason?, expected_version)`
  — rescuer/admin; approving sets cat `reserved` atomically (§6.2).
- `confirm_handover(application_id)` — cat → `adopted`, closes sibling applications.
- `create_cat_draft(...)` / `update_cat(cat_id, fields, expected_version)` /
  `submit_cat_for_review(cat_id)` (eligibility check §5.4) /
  `admin_review_cat(cat_id, decision, reason)` / `withdraw_cat(cat_id)`.
- `apply_as_rescuer(kind, fields)` + evidence upload; `admin_review_rescuer(...)`.
- `send_message(conversation_id, body, client_message_id)` (or direct insert under
  RLS + unique constraint; RPC preferred for rate limits + notification fan-out).
- `report(target_type, target_id, reason, details)`.
- `submit_happy_tail(...)`, `admin_review_happy_tail(...)`.
- `register_device_token(platform, token, locale)` / `unregister_device_token(token)`.
- Edge Function `delete-account`; Edge Function `request-phone-otp` /
  `verify-phone-otp` if using custom SMS hook (else Supabase Auth phone endpoints).

### 5.4 Listing eligibility (server-enforced before publication)

`submit_cat_for_review` refuses (`LISTING_NOT_ELIGIBLE` + missing list) unless:
rescuer `verified` and not suspended · name (EN or AR) + description ≥ 40 chars in at
least one language (both encouraged; admin can request translation) · ≥1 photo
(≤10, each ≤10 MB, image MIME verified server-side) · sex/age/emirate set ·
vaccinated/neutered/microchipped answered (true/false, not null) · no exact address,
phone, or external contact links in description (regex + admin review) ·
fee, if set, within sane bounds (0–5,000 AED) with Product-approved wording.
Admin approval then flips `pending_review → published` and stamps `published_at`.

---

## 6. Idempotency & concurrency

### 6.1 Exactly-one application (double-tap / retry / flaky network)

1. Mobile generates `idempotency_key` (UUID) when the application form is opened and
   **reuses it for every retry of that submission**; button disables on tap, but the
   server does not rely on that.
2. `submit_application` runs in one transaction: check `(adopter_id, idempotency_key)`
   → if found, return the existing application (`200`, `idempotent_replay: true`).
3. `UNIQUE (adopter_id, idempotency_key)` + partial unique active-application index
   (§3.1) make duplicates impossible even under racing requests; the loser of a race
   catches `unique_violation` and re-reads/returns the winner.
4. Same key + **different** payload (hash mismatch) → `409 IDEMPOTENCY_KEY_REUSED`.
5. A genuinely new application for the same cat after rejection/withdrawal uses a new
   key and is allowed (partial index only blocks *active* duplicates); Product may add
   a cooldown (e.g. 7 days after rejection) — server-side check, decision needed.
6. Same pattern for messages (`client_message_id`), favourites (PK upsert), reports
   (dedupe window), and all status transitions (`expected_version`).

### 6.2 Cat availability & races

- Submit checks cat status **inside the transaction** with `SELECT … FOR UPDATE` on
  the cat row: only `published` cats accept applications. If the cat became
  `reserved/adopted/withdrawn` while the adopter filled the form →
  `422 CAT_NOT_AVAILABLE` with current status; Mobile shows the Arabic/English
  "no longer available" state and keeps the draft answers locally.
- Two adopters applying simultaneously: both may succeed — applications are not
  reservations. The race that matters is **approval**: `update_application_status(approved)`
  locks the cat row, verifies cat is still `published` (or reserved by this same
  application), then atomically sets application `approved` + cat `reserved` +
  `reserved_application_id`. A second approval for the same cat fails with
  `CAT_NOT_AVAILABLE`. No window where two adopters both believe they reserved the cat.
- Rescuer editing a listing while applications arrive: `version` optimistic locking;
  stale save → `409 VERSION_CONFLICT`, client refetches. Material changes (fee, health
  flags) after applications exist are written to `audit_log` and shown to applicants
  via a "listing updated" notification (v1.1 if needed).
- Expiry job (pg_cron, hourly): applications past `expires_at` in
  `submitted/under_review` → `expired` + notifications; reserved cats with no handover
  in 14 days → flag to rescuer/admin (no auto-release in v1; human decides).

### 6.3 Rate limits & abuse

Per-account: ≤10 applications/day, ≤5 active applications total (Product to confirm),
≤60 messages/hour/conversation. Per-IP + per-account OTP caps (§2.2). Report-spam and
listing-spam throttles in RPCs. All limits return `429 RATE_LIMITED` + `Retry-After`;
Mobile must back off, not retry-loop.

---

## 7. Storage buckets & access

| Bucket | Public? | Contents | Write policy | Read policy |
|---|---|---|---|---|
| `cat-photos` | Public (CDN) | Listing photos, happy-tail photos, rescuer logos | Verified rescuer, own cat path prefix `{rescuer_id}/{cat_id}/…`; ≤10 MB, JPEG/PNG/WebP/HEIC→converted | Anyone (only approved photos of published cats are linked; unlinked objects are unguessable UUID paths) |
| `cat-documents` | **Private** | Vet records, microchip certs | Owning rescuer only | Signed URL (15 min) issued only if §4.2 rules pass |
| `verification-docs` | **Private** | Emirates ID, trade licence evidence | Applicant (own folder) | Admin only, signed URL, audited |
| `message-attachments` | **Private** | Message photos | Conversation party | Conversation parties, signed URL |
| `avatars` | Public | Profile avatars | Own folder | Anyone |

Upload flow: client requests signed upload URL (or uploads direct under storage RLS) →
server validates MIME by content sniffing (not extension), strips EXIF (GPS!) from
photos, generates thumbnails (Supabase image transforms or Edge Function), runs
moderation check (v1: admin eyes on listing review; v1.1: automated image moderation).
**EXIF stripping is mandatory** — rescuer home locations must not leak via photo GPS.
Orphan cleanup job weekly (objects with no DB row >7 days).

---

## 8. Notifications

- **In-app first:** every event writes `notifications` + `notification_outbox` rows in
  the same transaction as the business change (no "status changed but nobody told").
- **Worker:** Edge Function (cron every minute + on-demand invoke) drains outbox with
  retries/backoff, `dedupe_key` prevents double-sends, dead-letter after 5 attempts
  with alert.
- **Channels by event:** application submitted → rescuer push+email; status changed →
  adopter push+email; new message → push (batched: max 1 push/5 min/conversation);
  listing approved/rejected → rescuer push+email; expiring application → both, email.
  SMS reserved for OTP only in v1 (cost + TDRA promotional rules).
- **Localisation:** templates EN/AR, chosen by recipient `profiles.locale`; payload
  carries ids/codes, rendering happens at send time. Push payloads contain no personal
  data beyond first name + cat name (lock-screen privacy).
- **Preferences:** per-user toggles (push/email per category) in `profiles` JSONB;
  transactional application-status email cannot be fully disabled while an application
  is active (state this in privacy policy).
- **Deep links:** push/email link to `qitta.ae/cats/<slug>` / app universal links with
  application id; Arabic locale preserved (`/ar/…`).

---

## 9. External integrations, provider options & indicative costs

> Prices checked 2026-12-15 via public sources; treat as indicative and re-verify at
> signup. SMS pricing in particular varies by route/registration status.

### 9.1 SMS OTP (UAE) — the critical path

**Regulatory reality:** alphanumeric sender IDs in the UAE must be pre-registered with
**both** e& (Etisalat) and du under TDRA rules, tied to a verified business entity with
a UAE trade licence, NOC/authorisation letter, and sample templates (EN + AR).
Transactional IDs (OTP) carry no prefix (e.g. `QITTA`, ≤11 chars); promotional IDs
must carry the `AD-` prefix and are a separate registration — never send marketing
from the OTP sender ID. Reported lead times range from ~5–7 business days to 2–4 weeks
for full dual-carrier approval depending on provider/source; URLs in SMS may need
whitelisting (keep URLs out of OTP texts). Arabic SMS uses UCS-2 encoding:
70 chars/segment vs 160 for GSM-7 — template length directly multiplies cost.

| Option | Fit | Indicative cost |
|---|---|---|
| **Unifonic** (regional, Supabase-supported phone provider) | Strong UAE/GCC presence, handles sender-ID registration | ~AED 0.10/SMS reported; confirm quote |
| **Message Central / VerifyNow** (UAE-focused) | Sender-ID registration handled, AED billing | ~AED 0.05–0.06/SMS reported at volume; confirm |
| **Twilio** (Supabase-supported) | Best docs/tooling; UAE sender ID via their process | ~US$0.1176/SMS to UAE reported + Verify US$0.05/successful verification if using Verify; sender-ID fees reported ~US$225 once + ~US$115/mo (verify) |
| **Vonage** (Supabase-supported) | Solid global fallback | ~AED 0.18/SMS reported |
| **e& / du Business direct** | Cheapest per-SMS at scale, slowest onboarding | ~AED 0.08–0.12/SMS reported |

**Recommendation:** shortlist Unifonic + Message Central for UAE registration handling
and AED billing; keep Twilio as fallback. Whichever we pick, integrate behind the
Supabase Send-SMS auth hook so the provider is swappable without app changes.
**Blocker:** all branded routes need the legal entity/trade licence (§0 #3). Until
then, dev/staging uses provider test numbers / a fixed test OTP for whitelisted
numbers only — never a backdoor code in production.

**Anti-pumping:** OTP endpoints are a fraud magnet. Caps in §2.2, CAPTCHA (Turnstile/
hCaptcha) before first OTP send from web, velocity alerts on sends/hour, spend alerts
at provider, geo-restrict to +971 in v1.

### 9.2 Email

Resend or Postmark (transactional), sending from `mail.qitta.ae` with SPF/DKIM/DMARC,
branded EN/AR templates for: confirm email, password reset, magic link, application
submitted/status, listing decision. Supabase Auth emails routed through the same
provider (custom SMTP) so auth mail doesn't come from a generic Supabase address.
Indicative: free tiers cover launch volume; ~US$20/mo at ~50k emails (verify).
Needs DNS access for `qitta.ae` (§0 #9).

### 9.3 Push

Firebase Cloud Messaging for both Android + iOS (APNs via FCM). Free at our scale.
Needs Apple Developer account + APNs key, Firebase project under Alex's ownership.
Token lifecycle in §3.1 `device_tokens`; invalid tokens pruned on provider feedback.

### 9.4 Delivery testing (actual, not assumed)

Before launch, send real OTPs + emails + pushes to: e& number, du number, Virgin
Mobile UAE number; EN and AR templates; measure delivery time + segment count/cost;
test OTP autofill on iOS/Android; test email in Gmail/Outlook/iCloud with SPF/DKIM/
DMARC alignment; test push on physical iOS + Android devices in EN and AR locales.
Record results in the runbook (§10.5). Repeat after any provider/template change.

### 9.5 Platform cost sketch (launch scale)

Supabase Pro ~US$25/mo/org (includes US$10 compute credit; 100k MAU, 8 GB DB,
100 GB file storage, 7-day daily backups — additional projects ~US$10/mo each, so
dev+staging+prod ≈ US$45/mo; free tier usable for dev with pausing caveats).
SMS: at 1,000 OTPs/mo ≈ AED 50–180/mo depending on provider. Email/push ≈ US$0–20/mo.
Total launch infra roughly **US$70–120/mo** before sender-ID registration fees.

---

## 10. Operations

### 10.1 Environments

| Env | Supabase project | Data | Who |
|---|---|---|---|
| `dev` | Free/branch project | Seed data, fake cats/users, test OTP numbers | Team |
| `staging` | Own project (Pro) | Production-like, anonymised/seeded; real SMS only to team numbers | Team + Alex UAT |
| `prod` | Own project (Pro), spend cap on | Real users | Locked down; Alex + named admins |

Separate projects (not schemas) so keys, Auth, and Storage are truly isolated.
Region chosen once at creation (§0 #10). No production data copied to dev/staging
without anonymisation.

### 10.2 Migrations & deploys

- Supabase CLI migrations in git (`supabase/migrations/NNNN_description.sql`), one
  change per file, reviewed like code. **No dashboard-only schema edits** — if it
  isn't in a migration, it doesn't exist. RLS policies + RPCs are migrations too.
- CI: lint SQL, apply migrations to ephemeral DB, run policy tests (§11) on every PR.
- Deploy order: staging (migrations → Edge Functions → web) → smoke tests → prod.
  Migrations must be backward-compatible with the currently-live app (expand →
  migrate → contract; never drop/rename a column the live app reads in the same
  release).
- Seed script for dev/staging (rescuer, cats EN/AR, applications in each status).

### 10.3 Monitoring, logging, alerting

- Supabase logs + Postgres slow-query review weekly; Edge Function structured logs
  with `request_id` propagated from client errors (§5.2).
- Error tracking (Sentry) on web/mobile/Edge Functions; uptime check on
  `qitta.ae` + a synthetic RPC health check.
- Alerts: OTP send velocity/cost, outbox dead-letters, 5xx rate, DB disk >70%,
  backup failure, auth failure spikes. Dashboard: signups, OTP success rate,
  applications/day, listing queue age, message volume.
- Audit log (§3.1) reviewed for admin actions; PII never written to logs (phone
  numbers masked, message bodies never logged).

### 10.4 Backward compatibility (older app versions)

- Additive-only API changes (§5.1); unknown enum values/fields tolerated by clients.
- `app_config.min_app_version` per platform: below it, API returns
  `APP_UPGRADE_REQUIRED` for mutations (reads keep working where safe) and the app
  shows a force-upgrade screen. Keep at least the previous 2 app releases working.
- Questionnaire changes bump `answers.schema_version`; old applications remain
  readable; rescuer UI renders by version.

### 10.5 Backup, restore, secrets

- Supabase Pro daily backups (7-day retention); enable PITR add-on before public
  launch if budget allows. **Restore rehearsal quarterly** into a scratch project:
  restore, run smoke suite, time it, write down actual RTO. A backup never restored
  is a hope, not a backup.
- Storage objects: weekly export/sync of private buckets to separate object storage
  (backups cover DB; verify storage coverage in rehearsal).
- Secrets: Supabase Vault / Edge Function secrets / CI secret store; service-role key
  rotated on team-member departure or suspected leak; provider API keys scoped
  per-environment; `.env` files gitignored, `.env.example` committed with names only.
- Runbook outline (to be written at build time): deploy, rollback (app + migration
  caveats), restore-from-backup, rotate keys, disable signups/OTP (kill switches in
  `app_config`), provider outage fallbacks, incident comms template EN/AR.

---

## 11. First milestone — end-to-end trace & acceptance criteria

**Milestone:** adopter opens a shared cat profile in Arabic, signs in, verifies UAE
number, submits application; correct rescuer sees exactly one application and updates
status; adopter reopens and sees the updated status in Arabic.

Flow: `GET public_cats?slug=…` (anon, AR fields) → sign up/in (email) → OTP to +971
number (AR template) → `submit_application` with idempotency key → rescuer (verified,
owner of that cat) lists applications, sees one → `update_application_status(under_review)`
→ adopter refetches / Realtime event → status code `under_review` rendered in Arabic →
push/email received in Arabic.

### Acceptance criteria (pass/fail, automated where possible)

**Identity & access**
- [ ] Anon can read published cat by slug; cannot read `applications`, `profiles`,
      documents, or draft/pending cats (direct API calls, not just UI).
- [ ] Adopter A cannot read/modify adopter B's application, favourites, messages,
      notifications — by id, by list, or via Realtime.
- [ ] Rescuer R cannot see applications for another rescuer's cats; unverified
      rescuer cannot create a listing that reaches `pending_review`.
- [ ] Service-role key absent from mobile bundle, web client bundle, and git history
      (CI secret scan).
- [ ] OTP: correct code verifies; wrong/expired/reused code fails; 6th send in an
      hour is rate-limited; non-+971 number rejected with `PHONE_NOT_UAE`.

**Application integrity**
- [ ] Double-tap + forced retry with same idempotency key → exactly one application
      row, one conversation, one rescuer notification.
- [ ] Second active application for same cat by same adopter → `APPLICATION_ALREADY_EXISTS`.
- [ ] Cat reserved between form-open and submit → `CAT_NOT_AVAILABLE`, no row created.
- [ ] Two rescuers/admins approving two applications for one cat concurrently →
      exactly one approval succeeds; cat `reserved` once, to the winning application.
- [ ] Invalid transition (e.g. `rejected → approved`) → `INVALID_STATE_TRANSITION`.

**Milestone experience**
- [ ] Shared link opens Arabic profile without sign-in; sign-in preserves the cat
      context and returns adopter to the application form.
- [ ] Rescuer sees the application within 5s (Realtime or refresh) with answers intact.
- [ ] Status update by rescuer is visible to adopter on reopen, labelled in Arabic,
      with history entry; Arabic push + email delivered to real devices/numbers
      (e& and du tested, §9.4).
- [ ] Listing eligibility: incomplete listing cannot reach `pending_review`;
      error lists exactly what's missing, EN + AR.

**Operations**
- [ ] Migrations apply cleanly from empty DB; policy test suite passes in CI.
- [ ] Restore rehearsal completed on staging with timed RTO recorded.
- [ ] Kill switches work: signups off, OTP off, min-version gate — each verified.

---

## 12. Dependencies

**On Mobile:** idempotency-key discipline (§6.1), unknown-enum/field tolerance,
secure token storage, OTP autofill, Arabic RTL rendering of status codes, deep-link
handling, `x-app-version` header, offline retry queue that reuses keys (never mints a
new key on retry).

**On Product/UX (Agent 1):** questionnaire fields + schema version 1, status labels
EN/AR, rejection-reason categories, eligibility copy, email/push/OTP template copy
EN/AR (short enough for one UCS-2 segment), decisions §0 #5–#8, #11–#12, privacy/terms
wording matching actual data flows (Supabase region, SMS/email providers as processors).

**On Alex:** §0 #1–#4, #9–#10 — Supabase org, repo, legal entity/trade licence for
sender ID, SMS provider account, DNS/email, Apple/Google developer accounts for push.
Sender-ID registration is the longest lead item: **start it first, in parallel with
schema build**, or the milestone's real-OTP step will be the thing that slips.

**Build order (backend):** 1) projects + migrations skeleton + RLS helpers →
2) profiles/rescuers/cats + public views → 3) auth + phone OTP (test numbers) →
4) applications RPCs + idempotency/concurrency tests → 5) messages + notifications
outbox → 6) storage policies + EXIF strip → 7) admin RPCs + audit → 8) reports/happy
tails → 9) hardening: rate limits, alerts, backup rehearsal, delivery tests (§9.4).
